import argparse
import json
import os
import sys
import time

import numpy as np

import pose_resets

VOXEL = 0.02
TRUNCATION_VOXELS = 3
PIXEL_STRIDE = 2
MIN_DEPTH = 0.2
MAX_DEPTH = 5.0
FULL_WEIGHT_DEPTH = 1.0
MEDIUM_CONFIDENCE_WEIGHT = 0.5
SURFACE_BAND = 0.9
MIN_WEIGHT = 1.0
FRAMES_PER_MERGE = 40
CEILING_CLASS = 3
CEILING_ABOVE_FLOOR = 1.6


def column_major(values):
    return np.array(values, dtype=np.float64).reshape(4, 4).T


def depth_records(capture):
    records = []
    for folder_name in ("depth_frames", "frames"):
        folder = os.path.join(capture, folder_name)
        if not os.path.isdir(folder):
            continue
        for name in sorted(os.listdir(folder)):
            if not name.endswith(".json"):
                continue
            with open(os.path.join(folder, name), encoding="utf-8") as handle:
                meta = json.load(handle)
            if not meta.get("depth") or len(meta.get("camera_transform", [])) != 16 or len(meta.get("intrinsics_fx_fy_cx_cy", [])) != 4:
                continue
            path = os.path.join(folder, meta["depth"])
            if not os.path.exists(path):
                continue
            confidence = os.path.join(folder, meta["confidence"]) if meta.get("confidence") else None
            records.append({
                "index": meta.get("index") if isinstance(meta.get("index"), int) else None,
                "keyframe": folder_name == "frames",
                "timestamp": meta.get("timestamp"),
                "pose": column_major(meta["camera_transform"]),
                "intrinsics": meta["intrinsics_fx_fy_cx_cy"],
                "image_width": int(meta["image_width"]),
                "image_height": int(meta["image_height"]),
                "depth": path,
                "confidence": confidence if confidence and os.path.exists(confidence) else None,
                "width": int(meta["depth_width"]),
                "height": int(meta["depth_height"]),
            })
    seen = set()
    unique = []
    for record in records:
        key = record["timestamp"]
        if key is not None and key in seen:
            continue
        seen.add(key)
        unique.append(record)
    return unique


def frame_points(record, stride=PIXEL_STRIDE):
    width, height = record["width"], record["height"]
    depth = np.fromfile(record["depth"], dtype="<u2")
    if depth.size < width * height:
        return None
    depth = depth[: width * height].reshape(height, width)[::stride, ::stride].astype(np.float32) / 1000.0
    trust = np.ones_like(depth)
    if record["confidence"]:
        confidence = np.fromfile(record["confidence"], dtype=np.uint8)
        if confidence.size >= width * height:
            confidence = confidence[: width * height].reshape(height, width)[::stride, ::stride]
            trust = np.where(confidence >= 2, 1.0, MEDIUM_CONFIDENCE_WEIGHT).astype(np.float32)
            trust[confidence < 1] = 0
    fx, fy, cx, cy = record["intrinsics"]
    sx, sy = width / record["image_width"], height / record["image_height"]
    v, u = np.mgrid[0:height:stride, 0:width:stride]
    ok = (depth > MIN_DEPTH) & (depth < MAX_DEPTH) & (trust > 0)
    d = depth[ok]
    x = (u[ok] + 0.5 - cx * sx) * d / (fx * sx)
    y = -(v[ok] + 0.5 - cy * sy) * d / (fy * sy)
    local = np.stack([x, y, -d], axis=1).astype(np.float64)
    pose = record["pose"]
    world = local @ pose[:3, :3].T + pose[:3, 3]
    far = np.maximum(d, FULL_WEIGHT_DEPTH)
    weight = trust[ok] * FULL_WEIGHT_DEPTH ** 2 / (far * far)
    return world, weight, pose[:3, 3]


def behind_factor(step):
    return 1.0 if step >= 0 else (TRUNCATION_VOXELS + 1 + step) / (TRUNCATION_VOXELS + 1)


class Volume:
    def __init__(self, voxel):
        self.voxel = voxel
        self.keys = np.zeros(0, dtype=np.int64)
        self.value = np.zeros(0)
        self.weight = np.zeros(0)
        self.pending = []
        self.span = 1 << 20

    def key(self, cells):
        offset = cells + self.span // 2
        return (offset[:, 0] * self.span + offset[:, 1]) * self.span + offset[:, 2]

    def cells(self, keys):
        z = keys % self.span
        rest = keys // self.span
        y = rest % self.span
        x = rest // self.span
        return np.stack([x, y, z], axis=1) - self.span // 2

    def add(self, points, weights, origin):
        rays = points - origin
        rays /= np.maximum(np.linalg.norm(rays, axis=1), 1e-9)[:, None]
        truncation = TRUNCATION_VOXELS * self.voxel
        for step in range(-TRUNCATION_VOXELS, TRUNCATION_VOXELS + 1):
            offset = step * self.voxel
            cells = np.floor((points - rays * offset) / self.voxel).astype(np.int64)
            added = weights * behind_factor(step)
            self.pending.append((self.key(cells), added * (offset / truncation), added))

    def merge(self):
        if not self.pending:
            return
        keys = np.concatenate([self.keys] + [p[0] for p in self.pending])
        weighted = np.concatenate([self.value * self.weight] + [p[1] for p in self.pending])
        weight = np.concatenate([self.weight] + [p[2] for p in self.pending])
        self.pending = []
        unique, inverse = np.unique(keys, return_inverse=True)
        total = np.bincount(inverse, weights=weight, minlength=len(unique))
        summed = np.bincount(inverse, weights=weighted, minlength=len(unique))
        self.keys = unique
        self.weight = total
        self.value = summed / np.maximum(total, 1e-12)


def lookup(sorted_keys, wanted):
    if len(sorted_keys) == 0:
        return np.full(np.shape(wanted), -1, dtype=np.int64)
    position = np.searchsorted(sorted_keys, wanted)
    position = np.clip(position, 0, len(sorted_keys) - 1)
    found = sorted_keys[position] == wanted
    return np.where(found, position, -1)


def extract(volume):
    usable = (volume.weight >= MIN_WEIGHT) & (np.abs(volume.value) < SURFACE_BAND)
    keys = volume.keys[usable]
    values = volume.value[usable]
    cells = volume.cells(keys)
    corners = np.array([[c >> 2, (c >> 1) & 1, c & 1] for c in range(8)])
    corner_index = np.stack([lookup(keys, volume.key(cells + corner)) for corner in corners], axis=1)
    complete = (corner_index >= 0).all(axis=1)
    corner_values = np.where(complete[:, None], values[np.maximum(corner_index, 0)], 0)
    negatives = (corner_values < 0).sum(axis=1)
    surface = complete & (negatives > 0) & (negatives < 8)
    cell_rows = np.nonzero(surface)[0]
    v = corner_values[cell_rows]
    edges = [(a, a | bit) for a in range(8) for bit in (4, 2, 1) if a & bit == 0]
    total = np.zeros((len(cell_rows), 3))
    crossings = np.zeros(len(cell_rows))
    for a, b in edges:
        va, vb = v[:, a], v[:, b]
        cross = (va < 0) != (vb < 0)
        fraction = np.where(cross, va / np.where(cross, va - vb, 1), 0)
        point = corners[a] + (corners[b] - corners[a]) * fraction[:, None]
        total += np.where(cross[:, None], point, 0)
        crossings += cross
    local = total / np.maximum(crossings, 1)[:, None]
    positions = (cells[cell_rows] + 0.5 + local) * volume.voxel
    gradient = np.stack([
        v[:, 4:8].sum(axis=1) - v[:, 0:4].sum(axis=1),
        v[:, [2, 3, 6, 7]].sum(axis=1) - v[:, [0, 1, 4, 5]].sum(axis=1),
        v[:, [1, 3, 5, 7]].sum(axis=1) - v[:, [0, 2, 4, 6]].sum(axis=1),
    ], axis=1)
    normals = gradient / np.maximum(np.linalg.norm(gradient, axis=1), 1e-9)[:, None]
    cell_keys = keys[cell_rows]
    faces = []
    for axis in range(3):
        step = np.zeros(3, dtype=np.int64)
        step[axis] = 1
        neighbour = lookup(keys, volume.key(cells + step))
        has = neighbour >= 0
        a_values = values
        b_values = np.where(has, values[np.maximum(neighbour, 0)], 0)
        crossing = has & ((a_values < 0) != (b_values < 0))
        rows = np.nonzero(crossing)[0]
        base = cells[rows]
        quad = []
        for d0, d1 in ((0, 0), (-1, 0), (-1, -1), (0, -1)):
            offset = np.zeros(3, dtype=np.int64)
            others = [i for i in range(3) if i != axis]
            offset[others[0]] = d0
            offset[others[1]] = d1
            quad.append(lookup(cell_keys, volume.key(base + offset)))
        quad = np.stack(quad, axis=1)
        good = (quad >= 0).all(axis=1)
        quad = quad[good]
        flip = a_values[rows][good] < 0
        quad[flip] = quad[flip][:, ::-1]
        faces.append(np.concatenate([quad[:, [0, 1, 2]], quad[:, [0, 2, 3]]]))
    faces = np.concatenate(faces) if faces else np.zeros((0, 3), dtype=np.int64)
    p = positions[faces]
    geometric = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
    average = normals[faces].sum(axis=1)
    wrong = (geometric * average).sum(axis=1) < 0
    faces[wrong] = faces[wrong][:, ::-1]
    return positions, normals, faces


def classify(positions, faces):
    p = positions[faces]
    normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
    normal /= np.maximum(np.linalg.norm(normal, axis=1), 1e-12)[:, None]
    centre_y = p[:, :, 1].mean(axis=1)
    up = normal[:, 1] > 0.8
    floor = np.percentile(centre_y[up], 5) if up.any() else centre_y.min()
    classes = np.zeros(len(faces), dtype=np.uint8)
    classes[(normal[:, 1] < -0.7) & (centre_y > floor + CEILING_ABOVE_FLOOR)] = CEILING_CLASS
    return classes


def write_mesh(folder, positions, normals, faces, classes, report):
    os.makedirs(folder, exist_ok=True)
    positions.astype("<f4").tofile(os.path.join(folder, "anchor_0000.vertices"))
    normals.astype("<f4").tofile(os.path.join(folder, "anchor_0000.normals"))
    faces.astype("<u4").tofile(os.path.join(folder, "anchor_0000.faces"))
    classes.astype(np.uint8).tofile(os.path.join(folder, "anchor_0000.classes"))
    index = {
        "source": "server_tsdf",
        "anchors": [{
            "file_stem": "anchor_0000",
            "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            "vertex_count": int(len(positions)),
            "face_count": int(len(faces)),
            "vertices_format": "float32_le_xyz",
            "normals_format": "float32_le_xyz",
            "faces_format": "uint32_le_triangles",
            "classes_format": "uint8_per_face_armeshclassification",
        }],
        "report": report,
    }
    with open(os.path.join(folder, "anchors.json"), "w", encoding="utf-8") as handle:
        json.dump(index, handle, indent=2)


def build(capture, out_folder, voxel=VOXEL, stride=PIXEL_STRIDE, log=print):
    started = time.time()
    records = depth_records(capture)
    found = len(records)
    resets = pose_resets.from_folder(capture)
    if resets:
        keyframe_times = [(r["index"], r["timestamp"]) for r in records if r["keyframe"] and isinstance(r["index"], int) and isinstance(r["timestamp"], (int, float))]
        records, dropped = pose_resets.depth_after(records, resets, keyframe_times)
        if dropped:
            log(f"{dropped} depth frames left out: they were taken before the phone reset its position")
    if not records:
        raise ValueError("the capture has no depth frames")
    volume = Volume(voxel)
    for number, record in enumerate(records):
        loaded = frame_points(record, stride)
        if loaded is not None:
            volume.add(*loaded)
        if (number + 1) % FRAMES_PER_MERGE == 0:
            volume.merge()
            log(f"  fused {number + 1} of {len(records)} depth frames, {len(volume.keys):,} voxels")
    volume.merge()
    if len(volume.keys) == 0:
        raise ValueError("the depth frames did not reach any surface")
    positions, normals, faces = extract(volume)
    if len(faces) == 0:
        raise ValueError("the depth frames did not form any surface")
    classes = classify(positions, faces)
    report = {
        "depth_frames": len(records),
        "depth_only_frames": int(sum(1 for r in records if not r["keyframe"])),
        "depth_frames_left_out": found - len(records),
        "voxel_m": voxel,
        "voxels": int(len(volume.keys)),
        "triangles": int(len(faces)),
        "ceiling_triangles": int((classes == CEILING_CLASS).sum()),
        "seconds": round(time.time() - started, 1),
    }
    write_mesh(out_folder, positions, normals, faces, classes, report)
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build a mesh from the LiDAR depth frames of a capture folder.")
    parser.add_argument("capture", help="capture folder with depth_frames/ and frames/")
    parser.add_argument("out", help="folder to write anchors.json and the mesh files into")
    parser.add_argument("--voxel", type=float, default=VOXEL)
    parser.add_argument("--stride", type=int, default=PIXEL_STRIDE)
    args = parser.parse_args(argv)
    try:
        report = build(args.capture, args.out, args.voxel, args.stride)
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
