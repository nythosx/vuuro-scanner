import argparse
import json
import math
import os
import struct
import sys
import time
import warnings

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ceiling_line
import mesh_cleanup
import pose_resets
import plane_fill
import sharpness
from scipy.sparse import coo_matrix, csr_matrix
from scipy.interpolate import LinearNDInterpolator, NearestNDInterpolator
from scipy.ndimage import maximum_filter, uniform_filter
from scipy.spatial import QhullError
from scipy.sparse.linalg import cg, lsqr

MIN_DISTANCE = 0.1
JUMP_M_PER_S = 5.0
JUMP_DEG_PER_S = 360.0
MATCH_MIN_SHARE = 0.5
MATCH_MIN_POINTS = 300
MATCH_MAX_DROP = 0.3
MATCH_SAMPLE = 150_000
MAX_DISTANCE = 6.0
MIN_FACING = 0.2
RELAXED_FACING = 0.05
CORNER_INSET = 0.25
HOLD_BLUR_PX = 6.0
BLUR_POWER = 4
EDGE_PENALTY = 8.0
EDGE_REACH_PX = 2
EDGE_JUMP_M = 0.1
EDGE_JUMP_SHARE = 0.03
DEPTH_FIT_M = 0.02
DEPTH_FIT_SHARE = 0.01
DEPTH_FIT_MAX = 64.0
FUSED_PIECE_MIN_AREA = 0.05
SOFT_FLOOR = 0.2
SOFT_POWER = 2
SCORE_VERSION = "fit-edge"
MAX_LABELS = 5
SEAM_COST = 0.4
BP_ROUNDS = 12
DAMPING = 0.5
FILL_RINGS = 12
LOOSE_CELL = 0.1
LOOSE_SHARE = 0.03
PAGE = 4096
PADDING = 4
MAX_PAGES = 16
PACKING_SHARE = 0.8
MAX_GAIN = 1.6
TEXTURE_LONG_SIDE = 4096
REFERENCE_WIDTH = 1920
HIDDEN_CLASSES = (3, 9)
CEILING_SHADE = 0.82
FLOOR_NY = 0.9
FLOOR_BAND = 0.06
SMALL_PIECE_FACES = 50
SEAM_WEIGHT = 1.0
SMOOTH_WEIGHT = 1.0
TARGET_WEIGHT = 0.2
FREE_SPACE_MIN = 3
FREE_SPACE_SHARE = 4.0
FREE_SPACE_SLACK_M = 0.1
FREE_SPACE_SLACK_SHARE = 0.03
OUTLIER_DISTANCE = 0.15
OUTLIER_PENALTY = 6.0
SEAM_BLEND_SCREEN = 0.05
SEAM_BLEND_LIMIT = 0.6
SEAM_BLUR_PX = 5
GAIN_GRID_PX = 4
GAIN_CEILING = 250.0
GAIN_GUARD_PX = 7


class Capture:
    def __init__(self, vertices, faces, classes, frames):
        self.vertices = vertices
        self.faces = faces
        self.classes = classes
        self.frames = frames


def column_major(values):
    return np.array(values, dtype=np.float64).reshape(4, 4).T


def load_mesh(folder):
    with open(os.path.join(folder, "anchors.json"), encoding="utf-8") as handle:
        index = json.load(handle)
    all_vertices, all_faces, all_classes = [], [], []
    offset = 0
    for entry in index.get("anchors", []):
        count = int(entry.get("vertex_count", 0))
        face_count = int(entry.get("face_count", 0))
        if count <= 0 or face_count <= 0 or len(entry.get("transform", [])) != 16:
            continue
        stem = os.path.join(folder, entry["file_stem"])
        local = np.fromfile(stem + ".vertices", dtype="<f4")
        faces = np.fromfile(stem + ".faces", dtype="<u4")
        if local.size != count * 3 or faces.size != face_count * 3:
            continue
        matrix = column_major(entry["transform"])
        points = local.reshape(-1, 3).astype(np.float64)
        world = points @ matrix[:3, :3].T + matrix[:3, 3]
        classes = np.zeros(face_count, dtype=np.uint8)
        if entry.get("classes_format") and os.path.exists(stem + ".classes"):
            loaded = np.fromfile(stem + ".classes", dtype=np.uint8)
            if loaded.size == face_count:
                classes = loaded
        all_vertices.append(world)
        all_faces.append(faces.reshape(-1, 3).astype(np.int64) + offset)
        all_classes.append(classes)
        offset += count
    if not all_vertices:
        raise ValueError("the capture has no mesh triangles")
    return np.concatenate(all_vertices), np.concatenate(all_faces), np.concatenate(all_classes)


def load_frames(folder):
    frames = []
    if not os.path.isdir(folder):
        return frames
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".json"):
            continue
        with open(os.path.join(folder, name), encoding="utf-8") as handle:
            meta = json.load(handle)
        transform = meta.get("camera_transform", [])
        intrinsics = meta.get("intrinsics_fx_fy_cx_cy", [])
        if len(transform) != 16 or len(intrinsics) != 4 or not meta.get("image"):
            continue
        image = os.path.join(folder, meta["image"])
        if not os.path.exists(image):
            continue
        pose = column_major(transform)
        frame = {
            "index": int(meta.get("index", len(frames))),
            "pose": pose,
            "view": np.linalg.inv(pose),
            "fx": float(intrinsics[0]),
            "fy": float(intrinsics[1]),
            "cx": float(intrinsics[2]),
            "cy": float(intrinsics[3]),
            "width": int(meta["image_width"]),
            "height": int(meta["image_height"]),
            "image": image,
            "blur": reference_blur(meta.get("blur_px_estimate"), int(meta["image_width"])),
            "high_res": bool(meta.get("high_res")),
            "m_s": float(meta.get("motion_m_per_s") or 0.0),
            "deg_s": float(meta.get("motion_deg_per_s") or 0.0),
            "depth": None,
        }
        depth_name = meta.get("depth")
        dw, dh = int(meta.get("depth_width") or 0), int(meta.get("depth_height") or 0)
        if depth_name and dw > 0 and dh > 0:
            path = os.path.join(folder, depth_name)
            if os.path.exists(path):
                depth = np.fromfile(path, dtype="<u2")
                if depth.size >= dw * dh:
                    frame["depth"] = depth[: dw * dh].reshape(dh, dw).astype(np.float32) / 1000.0
        frames.append(frame)
    frames.sort(key=lambda f: f["index"])
    return frames


def photo_names(frames):
    return [os.path.basename(frame["image"]) for frame in frames]


def cache_photos(stored):
    return [str(name) for name in stored["photos"]] if "photos" in stored.files else None


def tracking_jump(frame):
    return frame["m_s"] > JUMP_M_PER_S or frame["deg_s"] > JUMP_DEG_PER_S


def steady_frames(frames, expected=()):
    runs = [[]]
    for frame in frames:
        if tracking_jump(frame) and frame.get("index") not in expected and runs[-1]:
            runs.append([])
        runs[-1].append(frame)
    kept = max(runs, key=len)
    return kept, len(frames) - len(kept)


def mesh_match_shares(frames, vertices, faces, sample=MATCH_SAMPLE, minimum_points=MATCH_MIN_POINTS):
    if len(faces) == 0:
        return [None] * len(frames)
    centroids = vertices[faces].mean(axis=1)
    if len(centroids) > sample:
        centroids = centroids[np.random.default_rng(0).choice(len(centroids), sample, replace=False)]
    shares = []
    for frame in frames:
        if frame["depth"] is None:
            shares.append(None)
            continue
        u, v, along = project(centroids, frame)
        seen = inside(u, v, along, frame) & (along >= 0.3) & (along <= 5)
        measured = depth_at(frame, u, v)
        known = seen & (measured > 0)
        slack = 0.1 + 0.03 * along
        match = int((known & (np.abs(measured - along) <= slack)).sum())
        past = int((known & (measured - along > slack)).sum())
        shares.append(match / (match + past) if match + past >= minimum_points else None)
    return shares


def matching_frames(frames, vertices, faces, minimum=MATCH_MIN_SHARE, max_drop=MATCH_MAX_DROP):
    shares = mesh_match_shares(frames, vertices, faces)
    worst = sorted((index for index, share in enumerate(shares) if share is not None and share < minimum), key=lambda index: shares[index])
    dropped = set(worst[:int(len(frames) * max_drop)])
    return [frame for index, frame in enumerate(frames) if index not in dropped], len(dropped)


def reference_blur(blur, width):
    if not isinstance(blur, (int, float)) or not math.isfinite(blur):
        return None
    if width <= 0:
        return float(blur)
    return float(blur) * REFERENCE_WIDTH / width


def load_capture(path, mesh_folder=None):
    vertices, faces, classes = load_mesh(mesh_folder or os.path.join(path, "mesh"))
    return Capture(vertices, faces, classes, load_frames(os.path.join(path, "frames")))


def edge_neighbours(faces):
    count = len(faces)
    edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    owner = np.tile(np.arange(count), 3)
    edges.sort(axis=1)
    keys = edges[:, 0] * (int(faces.max()) + 1) + edges[:, 1]
    order = np.argsort(keys, kind="stable")
    keys, owner = keys[order], owner[order]
    same = np.nonzero(keys[1:] == keys[:-1])[0]
    a, b = owner[same], owner[same + 1]
    keep = a != b
    a, b = a[keep], b[keep]
    return np.concatenate([a, b]), np.concatenate([b, a])


def loose_keep(vertices, faces, cell=LOOSE_CELL, share=LOOSE_SHARE):
    centroids = vertices[faces].mean(axis=1)
    keys = np.floor(centroids / cell).astype(np.int64)
    unique, inverse = np.unique(keys, axis=0, return_inverse=True)
    inverse = inverse.reshape(-1)
    lookup = {tuple(k): i for i, k in enumerate(unique)}
    parent = np.arange(len(unique))

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    offsets = [(dx, dy, dz) for dx in (-1, 0, 1) for dy in (-1, 0, 1) for dz in (-1, 0, 1) if (dx, dy, dz) > (0, 0, 0)]
    for i, k in enumerate(unique):
        for dx, dy, dz in offsets:
            j = lookup.get((k[0] + dx, k[1] + dy, k[2] + dz))
            if j is not None:
                ra, rb = root(i), root(j)
                if ra != rb:
                    parent[rb] = ra
    roots = np.array([root(i) for i in range(len(unique))])
    face_roots = roots[inverse]
    sizes = np.bincount(face_roots, minlength=len(unique))
    minimum = max(1, math.ceil(sizes.max() * share))
    return sizes[face_roots] >= minimum


def project(points, frame):
    local = points @ frame["view"][:3, :3].T + frame["view"][:3, 3]
    along = -local[:, 2]
    safe = np.where(along > 1e-6, along, 1e-6)
    u = frame["fx"] * local[:, 0] / safe + frame["cx"]
    v = -frame["fy"] * local[:, 1] / safe + frame["cy"]
    return u, v, along


def depth_at(frame, u, v):
    depth = frame["depth"]
    if depth is None:
        return np.zeros_like(u)
    dh, dw = depth.shape
    du = np.clip((u * dw / frame["width"]).astype(np.int64), 0, dw - 1)
    dv = np.clip((v * dh / frame["height"]).astype(np.int64), 0, dh - 1)
    return depth[dv, du]


def inside(u, v, along, frame):
    return (along >= MIN_DISTANCE) & (along <= MAX_DISTANCE) & (u >= 0) & (v >= 0) & (u < frame["width"]) & (v < frame["height"])


def tolerance(along, relaxed):
    return np.where(relaxed, 0.2 + 0.06 * along, 0.08 + 0.03 * along)


def score_faces(corners, normals, frame, relaxed=False):
    centroid = corners.mean(axis=1)
    cu, cv, calong = project(centroid, frame)
    ok = inside(cu, cv, calong, frame)
    for k in range(3):
        u, v, along = project(corners[:, k], frame)
        ok &= (along >= MIN_DISTANCE) if relaxed else inside(u, v, along, frame)
    position = frame["pose"][:3, 3]
    to_camera = position - centroid
    distance = np.linalg.norm(to_camera, axis=1)
    facing = np.abs((normals * to_camera).sum(axis=1)) / np.maximum(distance, 1e-9)
    ok &= facing >= (RELAXED_FACING if relaxed else MIN_FACING)
    measured = depth_at(frame, cu, cv)
    known = measured > 0
    agrees = np.abs(measured - calong) <= tolerance(calong, relaxed)
    ok &= np.where(known, agrees, not relaxed)
    misfit = np.where(known, np.abs(measured - calong), 0.0)
    for k in range(3):
        point = corners[:, k] + (centroid - corners[:, k]) * CORNER_INSET
        u, v, along = project(point, frame)
        m = depth_at(frame, u, v)
        hidden = inside(u, v, along, frame) & (m > 0) & (along - m > tolerance(along, relaxed))
        ok &= ~hidden
        misfit = np.maximum(misfit, np.where(inside(u, v, along, frame) & (m > 0), np.abs(m - along), 0.0))
    half_w, half_h = frame["width"] / 2, frame["height"] / 2
    off = np.maximum(np.abs(cu - half_w) / half_w, np.abs(cv - half_h) / half_h)
    penalty = blur_penalty(frame["blur"]) * sharpness.penalty(frame.get("sharp")) * soft_penalty(frame.get("sharp")) * edge_penalty(frame, cu, cv, calong) * depth_fit_penalty(misfit, calong)
    density = frame["fx"] * frame["fy"] * facing * facing / np.maximum(distance * distance, 1e-9)
    score = np.where(ok & (density > 0), 1e6 * (1 + off) * penalty / np.maximum(density, 1e-12), np.inf)
    return score


def depth_fit_penalty(misfit, along):
    if DEPTH_FIT_MAX <= 1:
        return np.ones_like(misfit)
    scale = DEPTH_FIT_M + DEPTH_FIT_SHARE * along
    return np.minimum(DEPTH_FIT_MAX, 1 + (misfit / scale) ** 2)


def edge_penalty(frame, u, v, along):
    depth = frame["depth"]
    if depth is None or EDGE_PENALTY == 1:
        return np.ones_like(u)
    dh, dw = depth.shape
    sx = EDGE_REACH_PX * frame["width"] / dw
    sy = EDGE_REACH_PX * frame["height"] / dh
    samples = np.stack([depth_at(frame, u + du, v + dv) for du, dv in ((0, 0), (sx, 0), (-sx, 0), (0, sy), (0, -sy))])
    known = samples > 0
    high = np.where(known, samples, -np.inf).max(axis=0)
    low = np.where(known, samples, np.inf).min(axis=0)
    jump = np.where(known.sum(axis=0) >= 2, high - low, 0)
    return np.where(jump > EDGE_JUMP_M + EDGE_JUMP_SHARE * along, EDGE_PENALTY, 1.0)


def blur_penalty(blur):
    if not isinstance(blur, (int, float)) or not math.isfinite(blur):
        return 1.0
    ratio = max(0.0, float(blur)) / HOLD_BLUR_PX
    return (1.0 + ratio * ratio) ** BLUR_POWER


def soft_penalty(share):
    if share is None or not math.isfinite(share):
        return 1.0
    return 1.0 / min(1.0, max(SOFT_FLOOR, float(share))) ** SOFT_POWER


def face_uvs(corners, frame):
    uvs = np.zeros((len(corners), 6))
    for k in range(3):
        u, v, _ = project(corners[:, k], frame)
        uvs[:, 2 * k] = np.clip(u / frame["width"], 0, 1)
        uvs[:, 2 * k + 1] = np.clip(v / frame["height"], 0, 1)
    return uvs


def collect_candidates(corners, normals, frames, active, log):
    count = len(corners)
    slots = np.full((count, MAX_LABELS), -1, dtype=np.int64)
    costs = np.full((count, MAX_LABELS), np.inf)
    for index, frame in enumerate(frames):
        score = np.full(count, np.inf)
        score[active] = score_faces(corners[active], normals[active], frame)
        worst = np.argmax(costs, axis=1)
        rows = np.arange(count)
        better = score < costs[rows, worst]
        slots[rows[better], worst[better]] = index
        costs[rows[better], worst[better]] = score[better]
        if (index + 1) % 25 == 0:
            log(f"  scored {index + 1} of {len(frames)} photos")
    return slots, costs


def free_space_votes(corners, frames, log):
    centroids = corners.mean(axis=1)
    support = np.zeros(len(corners), dtype=np.int32)
    through = np.zeros(len(corners), dtype=np.int32)
    for index, frame in enumerate(frames):
        if frame["depth"] is None:
            continue
        u, v, along = project(centroids, frame)
        seen = inside(u, v, along, frame) & (along >= 0.3) & (along <= 5)
        measured = depth_at(frame, u, v)
        known = seen & (measured > 0)
        slack = FREE_SPACE_SLACK_M + FREE_SPACE_SLACK_SHARE * along
        support += (known & (np.abs(measured - along) <= slack)).astype(np.int32)
        through += (known & (measured - along > slack)).astype(np.int32)
        if (index + 1) % 50 == 0:
            log(f"  free space checked in {index + 1} of {len(frames)} photos")
    return support, through


def seen_past_counts(points, frames, chunk=200_000):
    counts = np.zeros((len(points), 2), dtype=np.int32)
    for frame in frames:
        if frame["depth"] is None:
            continue
        for start in range(0, len(points), chunk):
            part = points[start:start + chunk]
            u, v, along = project(part, frame)
            seen = inside(u, v, along, frame) & (along >= 0.3) & (along <= 5)
            measured = depth_at(frame, u, v)
            slack = 0.1 + 0.03 * along
            counts[start:start + chunk, 0] += (seen & (measured > 0) & (measured - along > slack)).astype(np.int32)
            counts[start:start + chunk, 1] += (seen & (measured > 0) & (np.abs(measured - along) <= slack)).astype(np.int32)
    return counts


def candidate_colours(slots, costs, corners, frames, thumbs):
    centroids = corners.mean(axis=1)
    samples = np.full(slots.shape + (3,), np.nan, dtype=np.float32)
    for k in range(slots.shape[1]):
        column = slots[:, k]
        valid = np.isfinite(costs[:, k])
        for slot in np.unique(column[valid]):
            mask = valid & (column == slot)
            samples[mask, k] = sample_colour(thumbs[int(slot)], frames[int(slot)], centroids[mask])
    return samples


def outlier_costs(costs, samples, distance=OUTLIER_DISTANCE, penalty=OUTLIER_PENALTY):
    logs = np.log(np.clip(samples, 0.03, 1))
    present = np.isfinite(samples).all(axis=2)
    enough = present.sum(axis=1) >= 3
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        median = np.nanmedian(np.where(present[:, :, None], logs, np.nan), axis=1)
    off = np.abs(logs - median[:, None, :]).max(axis=2)
    outlier = enough[:, None] & present & (off > distance)
    adjusted = np.where(outlier, costs * penalty, costs)
    return adjusted, int(outlier.any(axis=1).sum())


def solve_labels(slots, costs, src, dst, seam=SEAM_COST, rounds=BP_ROUNDS, chunk=400_000, weights=None):
    count = len(slots)
    has = np.isfinite(costs)
    lowest = np.where(has, costs, np.inf).min(axis=1)
    usable = np.isfinite(lowest)
    data = np.where(has, np.log(np.maximum(costs / np.where(usable, lowest, 1)[:, None], 1)), np.inf)
    keep = usable[src] & usable[dst]
    src, dst = src[keep], dst[keep]
    seams = seam * (weights[keep] if weights is not None else np.ones(len(src)))
    edges = len(src)
    if edges == 0:
        best = np.argmin(np.where(has, costs, np.inf), axis=1)
        return np.where(usable, slots[np.arange(count), best], -1)
    key = src * count + dst
    back_key = dst * count + src
    order = np.argsort(key)
    position = np.searchsorted(key[order], back_key)
    position = np.clip(position, 0, edges - 1)
    reverse = np.where(key[order][position] == back_key, order[position], -1)
    messages = np.zeros((edges, MAX_LABELS))
    finite_data = np.where(np.isfinite(data), data, 1e9)
    for _ in range(rounds):
        incoming = finite_data.copy()
        np.add.at(incoming, dst, messages)
        updated = np.empty_like(messages)
        for start in range(0, edges, chunk):
            end = min(start + chunk, edges)
            s, t = src[start:end], dst[start:end]
            back = reverse[start:end]
            own = incoming[s] - np.where(back[:, None] >= 0, messages[np.maximum(back, 0)], 0)
            own = np.where(has[s], own, np.inf)
            low = own.min(axis=1, keepdims=True)
            match = (slots[s][:, :, None] == slots[t][:, None, :]) & has[s][:, :, None]
            same = np.where(match, own[:, :, None], np.inf).min(axis=1)
            out = np.minimum(same, low + seams[start:end, None])
            out = np.where(has[t], out, 0)
            floor = np.where(has[t], out, np.inf).min(axis=1, keepdims=True)
            out = np.where(has[t], out - floor, 0)
            updated[start:end] = out
        messages = DAMPING * messages + (1 - DAMPING) * updated
    incoming = finite_data.copy()
    np.add.at(incoming, dst, messages)
    incoming = np.where(has, incoming, np.inf)
    pick = np.argmin(incoming, axis=1)
    return np.where(usable, slots[np.arange(count), pick], -1)


def fill_from_neighbours(labels, corners, normals, frames, src, dst, rings=FILL_RINGS):
    filled = 0
    for _ in range(rings):
        open_faces = labels < 0
        candidates = open_faces[src] & (labels[dst] >= 0)
        if not candidates.any():
            break
        faces_open = src[candidates]
        offers = labels[dst[candidates]]
        order = np.unique(faces_open, return_index=True)[1]
        faces_open, offers = faces_open[order], offers[order]
        found = 0
        for slot in np.unique(offers):
            pick = faces_open[offers == slot]
            score = score_faces(corners[pick], normals[pick], frames[slot], relaxed=True)
            ok = np.isfinite(score)
            labels[pick[ok]] = slot
            found += int(ok.sum())
        filled += found
        if found == 0:
            break
    return filled


def luminance_thumb(path, size=160):
    image = Image.open(path).convert("RGB")
    image.thumbnail((size, size))
    return np.asarray(image, dtype=np.float32) / 255.0


def sample_colour(thumb, frame, points):
    u, v, _ = project(points, frame)
    h, w = thumb.shape[:2]
    x = np.clip((u * w / frame["width"]).astype(np.int64), 0, w - 1)
    y = np.clip((v * h / frame["height"]).astype(np.int64), 0, h - 1)
    return thumb[y, x]


def photo_gains(slots, costs, centroids, frames, thumbs, used):
    pairs_a, pairs_b, ratios = [], [], []
    has = np.isfinite(costs)
    for first in range(MAX_LABELS):
        for second in range(first + 1, MAX_LABELS):
            both = has[:, first] & has[:, second]
            rows = np.nonzero(both)[0]
            if rows.size == 0:
                continue
            if rows.size > 20000:
                rows = rows[:: rows.size // 20000 + 1]
            a, b = slots[rows, first], slots[rows, second]
            for sa in np.unique(a):
                mask = a == sa
                ca = sample_colour(thumbs[sa], frames[sa], centroids[rows[mask]])
                for sb in np.unique(b[mask]):
                    m2 = b[mask] == sb
                    cb = sample_colour(thumbs[sb], frames[sb], centroids[rows[mask][m2]])
                    good = (ca[m2].max(axis=1) < 0.96) & (cb.max(axis=1) < 0.96) & (ca[m2].min(axis=1) > 0.03) & (cb.min(axis=1) > 0.03)
                    if good.sum() < 20:
                        continue
                    pairs_a.append(sa)
                    pairs_b.append(sb)
                    ratios.append(np.log(np.median(cb[good], axis=0) / np.median(ca[m2][good], axis=0)))
    count = len(frames)
    gains = np.ones((count, 3))
    if not ratios:
        return gains
    rows, cols, values, rhs = [], [], [], [[], [], []]
    for e, (a, b, r) in enumerate(zip(pairs_a, pairs_b, ratios)):
        rows += [e, e]
        cols += [a, b]
        values += [1.0, -1.0]
        for c in range(3):
            rhs[c].append(r[c])
    e = len(ratios)
    for i in used:
        rows.append(e)
        cols.append(i)
        values.append(0.1)
        for c in range(3):
            rhs[c].append(0.0)
        e += 1
    matrix = coo_matrix((values, (rows, cols)), shape=(e, count)).tocsr()
    limit = math.log(MAX_GAIN)
    for c in range(3):
        solution = lsqr(matrix, np.array(rhs[c]))[0]
        gains[:, c] = np.exp(np.clip(solution, -limit, limit))
    return gains


def seam_tints(faces, labels, vertices, frames, thumbs, gains, src, dst):
    labelled = np.nonzero(labels >= 0)[0]
    corner_vertex = faces[labelled].reshape(-1)
    corner_label = np.repeat(labels[labelled], 3)
    keys = corner_vertex * (len(frames) + 1) + corner_label
    unique, node_of = np.unique(keys, return_inverse=True)
    node_vertex = unique // (len(frames) + 1)
    node_label = unique % (len(frames) + 1)
    nodes = len(unique)
    colours = np.zeros((nodes, 3))
    for slot in np.unique(node_label):
        mask = node_label == slot
        colours[mask] = sample_colour(thumbs[slot], frames[slot], vertices[node_vertex[mask]]) * gains[slot]
    logs = np.log(np.clip(colours, 0.03, None))
    order = np.argsort(node_vertex, kind="stable")
    sv = node_vertex[order]
    rows, cols, values, rhs = [], [], [], [[], [], []]
    e = 0
    starts = np.nonzero(np.r_[True, sv[1:] != sv[:-1]])[0]
    ends = np.r_[starts[1:], len(sv)]
    for s0, s1 in zip(starts, ends):
        if s1 - s0 < 2:
            continue
        group = order[s0:s1]
        for i in range(len(group) - 1):
            a, b = group[i], group[i + 1]
            rows += [e, e]
            cols += [a, b]
            values += [1.0, -1.0]
            for c in range(3):
                rhs[c].append(logs[b, c] - logs[a, c])
            e += 1
    if e == 0:
        return np.zeros((len(labelled) * 3, 3)), labelled
    corner_nodes = node_of.reshape(-1, 3)
    for k in range(3):
        a, b = corner_nodes[:, k], corner_nodes[:, (k + 1) % 3]
        rows += list(np.repeat(np.arange(e, e + len(a)), 2))
        cols += list(np.stack([a, b], axis=1).reshape(-1))
        values += [0.5, -0.5] * len(a)
        for c in range(3):
            rhs[c] += [0.0] * len(a)
        e += len(a)
    rows += list(range(e, e + nodes))
    cols += list(range(nodes))
    values += [0.05] * nodes
    for c in range(3):
        rhs[c] += [0.0] * nodes
    e += nodes
    matrix = coo_matrix((values, (rows, cols)), shape=(e, nodes)).tocsr()
    offsets = np.zeros((nodes, 3))
    limit = math.log(MAX_GAIN)
    for c in range(3):
        offsets[:, c] = np.clip(lsqr(matrix, np.array(rhs[c]), iter_lim=500)[0], -limit, limit)
    return offsets[node_of], labelled


def view_tints(faces, labels, slots, costs, corners, frames, thumbs):
    labelled = np.nonzero(labels >= 0)[0]
    centroids = corners[labelled].mean(axis=1)
    count = len(labelled)
    samples = np.full((count, MAX_LABELS, 3), np.nan, dtype=np.float32)
    for k in range(MAX_LABELS):
        column = slots[labelled, k]
        valid = np.isfinite(costs[labelled, k])
        for slot in np.unique(column[valid]):
            mask = valid & (column == slot)
            samples[mask, k] = sample_colour(thumbs[int(slot)], frames[int(slot)], centroids[mask])
    clipped = (samples.max(axis=2) > 0.96) | (samples.min(axis=2) < 0.03)
    samples[clipped] = np.nan
    chosen = np.zeros((count, 3), dtype=np.float32)
    for slot in np.unique(labels[labelled]):
        mask = labels[labelled] == slot
        chosen[mask] = sample_colour(thumbs[int(slot)], frames[int(slot)], centroids[mask])
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        target = np.nanmedian(samples, axis=1)
    unknown = ~np.isfinite(target).all(axis=1) | (chosen.max(axis=1) > 0.96) | (chosen.min(axis=1) < 0.03)
    limit = math.log(MAX_GAIN)
    ratio = np.where(unknown[:, None], 0.0, np.log(np.clip(target, 0.03, 1)) - np.log(np.clip(chosen, 0.03, 1)))
    ratio = np.clip(ratio, -limit, limit)
    corner_vertex = faces[labelled].reshape(-1)
    corner_label = np.repeat(labels[labelled], 3)
    keys = corner_vertex * (len(frames) + 1) + corner_label
    unique, node_of = np.unique(keys, return_inverse=True)
    node_of = node_of.reshape(-1)
    nodes = len(unique)
    weight = np.repeat((~unknown).astype(np.float64), 3)
    total = np.zeros((nodes, 3))
    np.add.at(total, node_of, np.repeat(ratio, 3, axis=0) * weight[:, None])
    seen = np.bincount(node_of, weights=weight, minlength=nodes)
    value = total / np.maximum(seen, 1e-9)[:, None]
    known = seen > 0
    corner_nodes = node_of.reshape(-1, 3)
    a = np.concatenate([corner_nodes[:, 0], corner_nodes[:, 1], corner_nodes[:, 2]])
    b = np.concatenate([corner_nodes[:, 1], corner_nodes[:, 2], corner_nodes[:, 0]])
    adjacency = csr_matrix((np.ones(2 * len(a)), (np.concatenate([a, b]), np.concatenate([b, a]))), shape=(nodes, nodes))
    node_vertex = unique // (len(frames) + 1)
    node_label = unique % (len(frames) + 1)
    own = np.zeros((nodes, 3), dtype=np.float64)
    for slot in np.unique(node_label):
        mask = node_label == slot
        own[mask] = sample_colour(thumbs[int(slot)], frames[int(slot)], vertices_of(corners, faces, labelled, node_vertex[mask]))
    own_bad = (own.max(axis=1) > 0.96) | (own.min(axis=1) < 0.03)
    own_log = np.log(np.clip(own, 0.03, 1))
    order = np.argsort(node_vertex, kind="stable")
    sorted_vertex = node_vertex[order]
    first = np.r_[True, sorted_vertex[1:] != sorted_vertex[:-1]]
    group_start = np.maximum.accumulate(np.where(first, np.arange(len(order)), 0))
    pair_a = order[group_start[~first]]
    pair_b = order[~first]
    keep = ~(own_bad[pair_a] | own_bad[pair_b])
    pair_a, pair_b = pair_a[keep], pair_b[keep]
    smooth = SMOOTH_WEIGHT * adjacency
    seam = csr_matrix((np.full(2 * len(pair_a), SEAM_WEIGHT), (np.r_[pair_a, pair_b], np.r_[pair_b, pair_a])), shape=(nodes, nodes))
    joined = smooth + seam
    data = np.where(known, TARGET_WEIGHT, TARGET_WEIGHT * 0.1)
    system = csr_matrix((np.asarray(joined.sum(axis=1)).reshape(-1) + data, (np.arange(nodes), np.arange(nodes))), shape=(nodes, nodes)) - joined
    result = np.zeros((nodes, 3))
    for c in range(3):
        rhs = data * np.where(known, value[:, c], 0.0)
        difference = own_log[pair_b, c] - own_log[pair_a, c]
        np.add.at(rhs, pair_a, SEAM_WEIGHT * difference)
        np.add.at(rhs, pair_b, -SEAM_WEIGHT * difference)
        result[:, c], _ = cg(system, rhs, x0=value[:, c], maxiter=400)
    result = np.clip(result, -limit, limit)
    soft = {}
    for slot in np.unique(node_label):
        soft[int(slot)] = uniform_filter(thumbs[int(slot)], size=(SEAM_BLUR_PX, SEAM_BLUR_PX, 1), mode="nearest")
    level = np.zeros((nodes, 3), dtype=np.float64)
    for slot in np.unique(node_label):
        mask = node_label == slot
        level[mask] = sample_colour(soft[int(slot)], frames[int(slot)], vertices_of(corners, faces, labelled, node_vertex[mask]))
    level_bad = (level.max(axis=1) > 0.96) | (level.min(axis=1) < 0.03)
    level = np.log(np.clip(level, 0.03, 1)) + result
    blend = seam_blend(level, node_vertex, adjacency, ~level_bad)
    return np.clip(result + blend, -limit, limit)[node_of], labelled


def seam_blend(level, node_vertex, adjacency, good, screen=SEAM_BLEND_SCREEN, cap=SEAM_BLEND_LIMIT):
    nodes = len(level)
    blend = np.zeros((nodes, 3))
    if nodes == 0:
        return blend
    order = np.argsort(node_vertex, kind="stable")
    sorted_vertex = node_vertex[order]
    starts = np.r_[0, np.nonzero(sorted_vertex[1:] != sorted_vertex[:-1])[0] + 1]
    counts = np.diff(np.r_[starts, nodes])
    shared_vertex = np.repeat(counts > 1, counts)
    seam = np.zeros(nodes, dtype=bool)
    seam[order[shared_vertex]] = True
    seam &= good
    if not seam.any():
        return blend
    group = np.repeat(np.arange(len(starts)), counts)
    group_of = np.empty(nodes, dtype=np.int64)
    group_of[order] = group
    total = np.zeros((len(starts), 3))
    np.add.at(total, group_of[seam], level[seam])
    many = np.bincount(group_of[seam], minlength=len(starts))
    lonely = seam & (many[group_of] < 2)
    seam &= ~lonely
    if not seam.any():
        return blend
    target = total[group_of[seam]] / many[group_of[seam]][:, None]
    fixed = np.clip(target - level[seam], -cap, cap)
    free = ~seam
    if free.any():
        degree = np.asarray(adjacency.sum(axis=1)).reshape(-1)
        inner = adjacency[free][:, free]
        system = csr_matrix((degree[free] + screen, (np.arange(free.sum()), np.arange(free.sum()))), shape=(free.sum(), free.sum())) - inner
        pull = adjacency[free][:, seam]
        for c in range(3):
            blend[free, c], _ = cg(system, pull @ fixed[:, c], maxiter=400)
    blend[seam] = fixed
    return blend


def vertices_of(corners, faces, labelled, wanted):
    flat_vertex = faces[labelled].reshape(-1)
    flat_point = corners[labelled].reshape(-1, 3)
    order = np.argsort(flat_vertex, kind="stable")
    position = np.searchsorted(flat_vertex[order], wanted)
    return flat_point[order[position]]


def small_piece_keep(count, src, dst, minimum=SMALL_PIECE_FACES):
    parent = np.arange(count)
    changed = True
    while changed:
        low = np.minimum(parent[src], parent[dst])
        before = parent.copy()
        np.minimum.at(parent, src, low)
        np.minimum.at(parent, dst, low)
        parent = parent[parent]
        changed = not np.array_equal(before, parent)
    sizes = np.bincount(parent, minlength=count)
    return sizes[parent] >= minimum


def floor_levels(boxes):
    levels = []
    for box in boxes or []:
        corners = box.get("corners") or []
        if box.get("kind") == "floor" and len(corners) >= 3:
            levels.append(float(np.median(np.asarray(corners, dtype=np.float64)[:, 1])))
    return np.array(sorted(set(round(level, 3) for level in levels)))


def floor_level_of(centroids, normals, levels, band=FLOOR_BAND):
    level_of = np.full(len(centroids), -1)
    if len(levels) == 0:
        return level_of
    gap = np.abs(centroids[:, 1][:, None] - levels[None, :])
    nearest = gap.argmin(axis=1)
    flat = (normals[:, 1] > FLOOR_NY) & (gap[np.arange(len(centroids)), nearest] < band)
    level_of[flat] = nearest[flat]
    return level_of


def plain_floor_colours(level_of, seen, colours):
    medians = {}
    for level in np.unique(level_of[level_of >= 0]):
        mask = (level_of == level) & seen
        if mask.any():
            medians[int(level)] = np.median(colours[mask], axis=0)
    return medians


def neighbour_colours(centroids, known, colours, cell=0.25, rings=4):
    result = np.zeros((len(centroids), 3))
    result[known] = colours[known]
    missing = np.nonzero(~known)[0]
    if missing.size == 0 or not known.any():
        result[missing] = 0.6
        return result
    keys = np.floor(centroids / cell).astype(np.int64)
    unique, inverse = np.unique(keys[known], axis=0, return_inverse=True)
    inverse = inverse.reshape(-1)
    sums = np.zeros((len(unique), 3))
    np.add.at(sums, inverse, colours[known])
    means = sums / np.bincount(inverse, minlength=len(unique))[:, None]
    lookup = {tuple(k): i for i, k in enumerate(unique)}
    fallback = np.median(colours[known], axis=0)
    wanted, back = np.unique(keys[missing], axis=0, return_inverse=True)
    found = np.tile(fallback, (len(wanted), 1))
    for w, key in enumerate(wanted):
        for ring in range(rings + 1):
            hits = [lookup[(key[0] + dx, key[1] + dy, key[2] + dz)]
                    for dx in range(-ring, ring + 1) for dy in range(-ring, ring + 1) for dz in range(-ring, ring + 1)
                    if max(abs(dx), abs(dy), abs(dz)) == ring and (key[0] + dx, key[1] + dy, key[2] + dz) in lookup]
            if hits:
                found[w] = means[hits].mean(axis=0)
                break
    result[missing] = found[back.reshape(-1)]
    return result


def texel_report(labels, uvs, corners, classes, frames):
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    area = 0.5 * np.linalg.norm(cross, axis=1)
    report = {}
    for name, wanted in (("floor", plane_fill.FLOOR_CLASS), ("wall", mesh_cleanup.WALL_CLASS), ("ceiling", mesh_cleanup.CEILING_CLASS)):
        members = classes == wanted
        if not members.any():
            continue
        report[f"{name}_faces"] = int(members.sum())
        seen = np.nonzero(members & (labels >= 0) & (area > 1e-8))[0]
        report[f"{name}_faces_in_photo"] = int(seen.size)
        if seen.size == 0:
            continue
        width = np.array([frames[int(labels[i])]["width"] for i in seen], dtype=float)
        height = np.array([frames[int(labels[i])]["height"] for i in seen], dtype=float)
        u = uvs[seen][:, 0::2] * width[:, None]
        v = uvs[seen][:, 1::2] * height[:, None]
        pixels = 0.5 * np.abs((u[:, 1] - u[:, 0]) * (v[:, 2] - v[:, 0]) - (u[:, 2] - u[:, 0]) * (v[:, 1] - v[:, 0]))
        per_cm = np.sqrt(pixels / area[seen]) / 100.0
        order = np.argsort(per_cm)
        weights = np.cumsum(area[seen][order])
        report[f"{name}_px_per_cm_median"] = round(float(per_cm[order][np.searchsorted(weights, weights[-1] / 2)]), 2)
        blurry = np.array([isinstance(frames[int(labels[i])]["blur"], (int, float)) and frames[int(labels[i])]["blur"] > HOLD_BLUR_PX for i in seen])
        report[f"{name}_area_share_from_blurry_photos"] = round(float(area[seen][blurry].sum() / area[seen].sum()), 3)
    return report


def charts(labels, src, dst):
    count = len(labels)
    parent = np.arange(count)
    same = (labels[src] >= 0) & (labels[src] == labels[dst])
    a, b = src[same], dst[same]
    changed = True
    while changed:
        ra, rb = parent[a], parent[b]
        low = np.minimum(ra, rb)
        before = parent.copy()
        np.minimum.at(parent, ra, low)
        np.minimum.at(parent, rb, low)
        parent = parent[parent]
        changed = not np.array_equal(before, parent)
    return parent


def plan_atlas(rects, pages):
    area = sum(w * h for _, _, _, w, h in rects)
    capacity = pages * PAGE * PAGE * PACKING_SHARE
    scale = min(1.0, math.sqrt(capacity / max(area, 1)))
    while scale >= 0.1:
        placed = pack(rects, scale, pages)
        if placed is not None:
            return placed, scale
        scale *= 0.9
    raise ValueError("the photo parts do not fit in the texture pages")


def pack(rects, scale, pages):
    order = sorted(range(len(rects)), key=lambda i: (-rects[i][4], i))
    placements = [None] * len(rects)
    heights = [0]
    page = x = y = shelf = 0
    for i in order:
        _, _, _, w0, h0 = rects[i]
        fit = min(scale, PAGE / w0, PAGE / h0)
        w, h = max(1, math.ceil(w0 * fit)), max(1, math.ceil(h0 * fit))
        if x + w > PAGE:
            x, y, shelf = 0, y + shelf, 0
        if y + h > PAGE:
            page += 1
            if page >= pages:
                return None
            heights.append(0)
            x = y = shelf = 0
        placements[i] = (page, x, y, w, h)
        x += w
        shelf = max(shelf, h)
        heights[page] = max(heights[page], y + h)
    return placements, [min(PAGE, (h + 3) // 4 * 4) for h in heights]


def build_atlas(labels, uvs, chart_of, frames, gains, face_offsets, log):
    labelled = np.nonzero(labels >= 0)[0]
    sizes = {}
    for slot in np.unique(labels[labelled]):
        frame = frames[slot]
        shrink = min(1.0, TEXTURE_LONG_SIDE / max(frame["width"], frame["height"]))
        sizes[slot] = (round(frame["width"] * shrink), round(frame["height"] * shrink))
    roots = chart_of[labelled]
    unique_roots, inverse = np.unique(roots, return_inverse=True)
    face_uv = uvs[labelled]
    inverse = inverse.reshape(-1)
    order = np.argsort(inverse, kind="stable")
    bounds = np.searchsorted(inverse[order], np.arange(len(unique_roots) + 1))
    group = [order[bounds[i]:bounds[i + 1]] for i in range(len(unique_roots))]
    rects = []
    for i, root in enumerate(unique_roots):
        members = face_uv[group[i]]
        slot = int(labels[root])
        w, h = sizes[slot]
        u0, u1 = members[:, 0::2].min(), members[:, 0::2].max()
        v0, v1 = members[:, 1::2].min(), members[:, 1::2].max()
        x0 = max(0, math.floor(u0 * w - PADDING))
        y0 = max(0, math.floor(v0 * h - PADDING))
        x1 = min(w, math.ceil(u1 * w + PADDING))
        y1 = min(h, math.ceil(v1 * h + PADDING))
        rects.append((slot, x0, y0, max(1, x1 - x0), max(1, y1 - y0)))
    (placements, heights), scale = plan_atlas(rects, MAX_PAGES)
    log(f"  {len(rects)} photo parts on {len(heights)} pages at {scale * 100:.0f}% size")
    pages = [Image.new("RGB", (PAGE, h), (128, 128, 128)) for h in heights]
    baked = np.zeros((len(labelled), 3, 3))
    by_slot = {}
    for i, rect in enumerate(rects):
        by_slot.setdefault(rect[0], []).append(i)
    for slot, members in by_slot.items():
        w, h = sizes[slot]
        image = Image.open(frames[slot]["image"]).convert("RGB")
        if image.size != (w, h):
            image = image.resize((w, h), Image.LANCZOS)
        pixels = np.asarray(image, dtype=np.float32) * gains[slot]
        for i in members:
            _, x0, y0, rw, rh = rects[i]
            page, px, py, pw, ph = placements[i]
            crop = pixels[y0:y0 + rh, x0:x0 + rw]
            points = face_uv[group[i]].reshape(-1, 2) * (w, h) - (x0, y0)
            offsets = face_offsets[labelled[group[i]]].reshape(-1, 3)
            gain = gain_map(points, offsets, rw, rh)
            room = np.log(GAIN_CEILING / np.maximum(maximum_filter(crop, size=(GAIN_GUARD_PX, GAIN_GUARD_PX, 1)), 1))
            gain = np.minimum(gain, room)
            cols = np.clip(np.round(points[:, 0]).astype(int), 0, rw - 1)
            rows = np.clip(np.round(points[:, 1]).astype(int), 0, rh - 1)
            baked[group[i]] = gain[rows, cols].reshape(-1, 3, 3)
            piece = Image.fromarray(np.clip(crop * np.exp(gain), 0, 255).astype(np.uint8))
            if (pw, ph) != (rw, rh):
                piece = piece.resize((pw, ph), Image.LANCZOS)
            pages[page].paste(piece, (px, py))
    new_uvs = np.zeros_like(face_uv)
    face_page = np.zeros(len(labelled), dtype=np.int64)
    for i in range(len(unique_roots)):
        members = group[i]
        slot, x0, y0, rw, rh = rects[i]
        page, px, py, pw, ph = placements[i]
        w, h = sizes[slot]
        coords = face_uv[members]
        coords[:, 0::2] = (px + (coords[:, 0::2] * w - x0) * pw / rw) / PAGE
        coords[:, 1::2] = (py + (coords[:, 1::2] * h - y0) * ph / rh) / heights[page]
        new_uvs[members] = coords
        face_page[members] = page
    return pages, new_uvs, face_page, scale, len(rects), baked


def gain_map(points, offsets, width, height, step=GAIN_GRID_PX):
    keys, first = np.unique(np.round(points * 8).astype(np.int64), axis=0, return_index=True)
    points, offsets = points[first], offsets[first]
    if np.allclose(offsets, offsets[0]):
        return np.broadcast_to(offsets[0], (height, width, 3)).astype(np.float32)
    gx = np.arange(0, width + step, step, dtype=np.float64)
    gy = np.arange(0, height + step, step, dtype=np.float64)
    grid = np.stack(np.meshgrid(gx, gy), axis=-1).reshape(-1, 2)
    try:
        values = LinearNDInterpolator(points, offsets)(grid)
    except (QhullError, ValueError):
        values = np.full((len(grid), 3), np.nan)
    missing = ~np.isfinite(values).all(axis=1)
    if missing.any():
        values[missing] = NearestNDInterpolator(points, offsets)(grid[missing])
    coarse = values.reshape(len(gy), len(gx), 3).astype(np.float32)
    channels = [np.asarray(Image.fromarray(coarse[:, :, c], mode="F").resize((len(gx) * step, len(gy) * step), Image.BILINEAR)) for c in range(3)]
    return np.stack(channels, axis=-1)[:height, :width]


def write_glb(path, vertices, faces, groups, pages, quality=90, extras=None):
    import io
    bin_data = bytearray()
    buffer_views, accessors, meshes_primitives, materials, images, textures = [], [], [], [], [], []

    def add_view(data, target=None):
        while len(bin_data) % 4:
            bin_data.append(0)
        view = {"buffer": 0, "byteOffset": len(bin_data), "byteLength": len(data)}
        if target:
            view["target"] = target
        bin_data.extend(data)
        buffer_views.append(view)
        return len(buffer_views) - 1

    for page in pages:
        stream = io.BytesIO()
        page.save(stream, format="JPEG", quality=quality)
        images.append({"bufferView": add_view(stream.getvalue()), "mimeType": "image/jpeg"})
        textures.append({"source": len(images) - 1})
    for group in groups:
        positions = vertices[faces[group["faces"]]].reshape(-1, 3).astype(np.float32)
        parts = [positions.view(np.uint8).reshape(len(positions), -1)]
        uv = colours = None
        if group["uvs"] is not None:
            uv = np.round(np.clip(group["uvs"].reshape(-1, 2), 0, 1) * 65535).astype("<u2")
            parts.append(uv.view(np.uint8).reshape(len(uv), -1))
        if group["colours"] is not None:
            rgb = np.round(np.clip(group["colours"].reshape(-1, 3), 0, 1) * 65535).astype("<u2")
            colours = np.concatenate([rgb, np.full((len(rgb), 1), 65535, dtype="<u2")], axis=1)
            parts.append(colours.view(np.uint8).reshape(len(colours), -1))
        rows = np.ascontiguousarray(np.concatenate(parts, axis=1))
        _, first, inverse = np.unique(rows.view(np.dtype((np.void, rows.shape[1]))).reshape(-1), return_index=True, return_inverse=True)
        inverse = inverse.reshape(-1)
        positions = positions[first]
        accessor = {"bufferView": add_view(positions.tobytes(), 34962), "componentType": 5126, "count": len(positions), "type": "VEC3", "min": positions.min(axis=0).tolist(), "max": positions.max(axis=0).tolist()}
        accessors.append(accessor)
        attributes = {"POSITION": len(accessors) - 1}
        if uv is not None:
            accessors.append({"bufferView": add_view(uv[first].tobytes(), 34962), "componentType": 5123, "normalized": True, "count": len(first), "type": "VEC2"})
            attributes["TEXCOORD_0"] = len(accessors) - 1
        if colours is not None:
            accessors.append({"bufferView": add_view(colours[first].tobytes(), 34962), "componentType": 5123, "normalized": True, "count": len(first), "type": "VEC4"})
            attributes["COLOR_0"] = len(accessors) - 1
        small = len(first) < 65536
        index_data = inverse.astype("<u2" if small else "<u4")
        accessors.append({"bufferView": add_view(index_data.tobytes(), 34963), "componentType": 5123 if small else 5125, "count": len(index_data), "type": "SCALAR"})
        indices = len(accessors) - 1
        pbr = {"metallicFactor": 0, "roughnessFactor": 1}
        if group["page"] >= 0:
            pbr["baseColorTexture"] = {"index": group["page"]}
        else:
            pbr["baseColorFactor"] = [1, 1, 1, 1] if group["colours"] is not None else [0.6, 0.6, 0.6, 1]
        material = {"pbrMetallicRoughness": pbr, "name": f"page-{group['page']}", "extensions": {"KHR_materials_unlit": {}}}
        if group.get("class") is not None:
            material["extras"] = {"class": int(group["class"])}
        materials.append(material)
        meshes_primitives.append({"attributes": attributes, "indices": indices, "material": len(materials) - 1})
    while len(bin_data) % 4:
        bin_data.append(0)
    gltf = {
        "asset": {"version": "2.0", "generator": "vuuro texture_capture"},
        "extensionsUsed": ["KHR_materials_unlit"],
        "scene": 0,
        "scenes": [{"nodes": [0], "extras": extras} if extras else {"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": meshes_primitives}],
        "materials": materials,
        "textures": textures,
        "images": images,
        "samplers": [{"magFilter": 9729, "minFilter": 9987}],
        "accessors": accessors,
        "bufferViews": buffer_views,
        "buffers": [{"byteLength": len(bin_data)}],
    }
    for texture in textures:
        texture["sampler"] = 0
    text = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    while len(text) % 4:
        text += b" "
    total = 12 + 8 + len(text) + 8 + len(bin_data)
    with open(path, "wb") as out:
        out.write(struct.pack("<III", 0x46546C67, 2, total))
        out.write(struct.pack("<II", len(text), 0x4E4F534A))
        out.write(text)
        out.write(struct.pack("<II", len(bin_data), 0x004E4942))
        out.write(bin_data)


def texture_capture(capture_path, out_path, max_frames=0, log=print, cache=None, colour="views", free_space=False, mesh_folder=None, fill_planes=False, clean=False, structure_planes=False, seam_cost=SEAM_COST, skip_blurry=False, depth_holes=False, drop_unmatched=False, fused=False):
    started = time.time()
    report = {}
    piece_minimum = FUSED_PIECE_MIN_AREA if fused else mesh_cleanup.PIECE_MIN_AREA
    capture = load_capture(capture_path, mesh_folder)
    frames = capture.frames
    if not frames:
        raise ValueError("the capture has no frame photos")
    resets = pose_resets.from_folder(capture_path)
    if resets:
        frames, cut = pose_resets.keyframes_after(frames, resets)
        report["photos_before_pose_reset_left_out"] = cut
        if cut:
            log(f"{cut} photos left out: the phone reset its position, so photos from before the reset do not line up with the mesh")
        if not frames:
            raise ValueError("every frame photo was taken before the phone reset its position")
    frames, jumped = steady_frames(frames, pose_resets.restart_keyframes(resets))
    report["photos_after_tracking_jump_left_out"] = jumped
    if jumped:
        log(f"{jumped} photos left out: the phone position jumped, so they do not line up with the mesh")
    if drop_unmatched:
        frames, unmatched = matching_frames(frames, capture.vertices, capture.faces)
        report["photos_not_matching_mesh_left_out"] = unmatched
        if unmatched:
            log(f"{unmatched} photos left out: their depth does not match the mesh from where the phone says it was")
    sharpness.annotate(frames)
    if max_frames and len(frames) > max_frames:
        frames = sharpness.pick(frames, max_frames)
    measured = [f["sharp"] for f in frames if f.get("sharp") is not None]
    report["photos_with_measured_sharpness"] = len(measured)
    report["photos_below_half_sharp"] = int(sum(1 for share in measured if share < 0.5))
    report["high_res_photos"] = int(sum(1 for f in frames if f.get("high_res")))
    if skip_blurry:
        frames, dropped = sharpness.drop_blurry(frames)
        report["blurry_photos_left_out"] = dropped
    vertices, faces, all_classes = capture.vertices, capture.faces, capture.classes
    all_behind = np.zeros(len(faces), dtype=bool)
    boxes = plane_fill.load_boxes(capture_path) if fill_planes or clean else []
    if boxes:
        boxes, aligned = plane_fill.align_boxes(boxes, vertices, faces)
        report.update(aligned)
    if clean:
        under = mesh_cleanup.below_floor_keep(vertices, faces, boxes)
        report["below_floor_faces_left_out"] = int((~under).sum())
        faces, all_classes, all_behind = faces[under], all_classes[under], all_behind[under]
        vertices, snapped = mesh_cleanup.snap_flat(vertices, faces, boxes)
        report["flat_points_snapped"] = int(snapped.sum())
        import stair_rebuild
        stairs = stair_rebuild.rebuild(vertices, faces, all_classes, boxes)
        report["stairs_rebuilt"] = stairs["report"]
        faces, all_classes, all_behind = faces[stairs["keep"]], all_classes[stairs["keep"]], all_behind[stairs["keep"]]
        faces = np.concatenate([faces, stairs["faces"].astype(faces.dtype) + len(vertices)])
        vertices = np.concatenate([vertices, stairs["vertices"]])
        all_classes = np.concatenate([all_classes, np.zeros(len(stairs["faces"]), dtype=all_classes.dtype)])
        all_behind = np.concatenate([all_behind, np.zeros(len(stairs["faces"]), dtype=bool)])
    if depth_holes:
        import depth_fill
        hole_vertices, hole_faces, hole_report = depth_fill.depth_fill(frames, vertices[np.unique(faces)], boxes)
        report.update(hole_report)
        faces = np.concatenate([faces, hole_faces.astype(faces.dtype) + len(vertices)])
        vertices = np.concatenate([vertices, hole_vertices])
        all_classes = np.concatenate([all_classes, np.zeros(len(hole_faces), dtype=all_classes.dtype)])
        all_behind = np.concatenate([all_behind, np.zeros(len(hole_faces), dtype=bool)])
    if fill_planes:
        fill_vertices, fill_faces, fill_classes, fill_report, fill_behind = plane_fill.plane_fill(vertices[np.unique(faces)], boxes, backing=clean, seen_past=(lambda points: seen_past_counts(points, frames)) if clean else None)
        report.update(fill_report)
        if structure_planes and clean:
            covered, reached = mesh_cleanup.covered_wall_faces(vertices, faces, all_classes, fill_vertices, fill_faces, fill_classes, fill_behind)
            faces, all_classes, all_behind = faces[~covered], all_classes[~covered], all_behind[~covered]
            fill_behind = fill_behind & ~reached
            report["wall_mesh_faces_replaced_by_planes"] = int(covered.sum())
            report["wall_plane_faces_shown"] = int(reached.sum())
        faces = np.concatenate([faces, fill_faces + len(vertices)])
        vertices = np.concatenate([vertices, fill_vertices])
        all_classes = np.concatenate([all_classes, fill_classes])
        all_behind = np.concatenate([all_behind, fill_behind])
    keep = loose_keep(vertices, faces)
    report["loose_faces_left_out"] = int((~keep).sum())
    faces, classes, behind = faces[keep], all_classes[keep], all_behind[keep]
    if clean:
        vertices, faces, classes, report["holes_filled"] = mesh_cleanup.fill_holes(vertices, faces, classes)
        behind = np.concatenate([behind, np.zeros(len(faces) - len(behind), dtype=bool)])
    corners = vertices[faces]
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    area = np.linalg.norm(cross, axis=1)
    normals = cross / np.maximum(area, 1e-12)[:, None]
    active = area > 1e-12
    src, dst = edge_neighbours(faces)
    attached = small_piece_keep(len(faces), src, dst)
    report["small_piece_faces_left_out"] = int((~attached).sum())
    faces, classes, corners, normals, active, behind = faces[attached], classes[attached], corners[attached], normals[attached], active[attached], behind[attached]
    log(f"{len(faces)} triangles, {len(frames)} photos")
    src, dst = edge_neighbours(faces)
    if cache and os.path.exists(cache):
        stored = np.load(cache)
        slots, costs = stored["slots"], stored["costs"]
        if len(slots) == len(attached):
            slots, costs = slots[attached], costs[attached]
        if len(slots) != len(faces) or cache_photos(stored) != photo_names(frames):
            slots, costs = collect_candidates(corners, normals, frames, active, log)
    else:
        slots, costs = collect_candidates(corners, normals, frames, active, log)
    if cache:
        np.savez(cache, slots=slots, costs=costs, photos=np.array(photo_names(frames)))
    votes = cache + ".votes.npz" if cache else None
    if not free_space:
        pass
    elif votes and os.path.exists(votes) and len(np.load(votes)["support"]) == len(faces) and cache_photos(np.load(votes)) == photo_names(frames):
        stored = np.load(votes)
        support, through = stored["support"], stored["through"]
    else:
        support, through = free_space_votes(corners, frames, log)
        if votes:
            np.savez(votes, support=support, through=through, photos=np.array(photo_names(frames)))
    level = np.abs(normals[:, 1]) > FLOOR_NY
    solid = ~((through >= FREE_SPACE_MIN) & (through > FREE_SPACE_SHARE * support) & ~level) if free_space else np.ones(len(faces), dtype=bool)
    faces, classes, corners, normals, active, slots, costs, behind = faces[solid], classes[solid], corners[solid], normals[solid], active[solid], slots[solid], costs[solid], behind[solid]
    src, dst = edge_neighbours(faces)
    attached = small_piece_keep(len(faces), src, dst)
    report["free_space_faces_left_out"] = int((~solid).sum())
    report["small_piece_faces_left_out"] += int((~attached).sum())
    faces, classes, corners, normals, active, slots, costs, behind = faces[attached], classes[attached], corners[attached], normals[attached], active[attached], slots[attached], costs[attached], behind[attached]
    src, dst = edge_neighbours(faces)
    held = np.zeros(len(faces), dtype=bool)
    if clean:
        outward = mesh_cleanup.outward_wall_faces(vertices, faces, classes, boxes)
        report["outward_wall_faces_left_out"] = int(outward.sum())
        facing_in = ~outward
        faces, classes, corners, normals, active, slots, costs, behind = faces[facing_in], classes[facing_in], corners[facing_in], normals[facing_in], active[facing_in], slots[facing_in], costs[facing_in], behind[facing_in]
        src, dst = edge_neighbours(faces)
        shown_faces = ~mesh_cleanup.hidden_faces(vertices, faces, classes, src, dst, mesh_cleanup.floor_level(boxes))
        report["hidden_faces_left_out"] = int((~shown_faces).sum())
        cut_ceiling = ~shown_faces & (classes == mesh_cleanup.CEILING_CLASS)
        ceiling_faces = faces[cut_ceiling]
        held_parts = [(faces[cut_ceiling], classes[cut_ceiling], slots[cut_ceiling], costs[cut_ceiling], behind[cut_ceiling])]
        at_cut = np.zeros(len(vertices), dtype=bool)
        at_cut[np.unique(faces[~shown_faces])] = True
        at_cut[len(capture.vertices):] = False
        faces, classes, corners, normals, active, slots, costs, behind = faces[shown_faces], classes[shown_faces], corners[shown_faces], normals[shown_faces], active[shown_faces], slots[shown_faces], costs[shown_faces], behind[shown_faces]
        src, dst = edge_neighbours(faces)
        attached = small_piece_keep(len(faces), src, dst)
        report["small_piece_faces_left_out"] += int((~attached).sum())
        faces, classes, corners, normals, active, slots, costs, behind = faces[attached], classes[attached], corners[attached], normals[attached], active[attached], slots[attached], costs[attached], behind[attached]
        src, dst = edge_neighbours(faces)
        high = ceiling_line.above_ceiling_faces(vertices, faces, ceiling_faces)
        held_parts.append((faces[high], classes[high], slots[high], costs[high], behind[high]))
        report["ceiling_high_faces_left_out"] = int(high.sum())
        faces, classes, corners, normals, active, slots, costs, behind = faces[~high], classes[~high], corners[~high], normals[~high], active[~high], slots[~high], costs[~high], behind[~high]
        src, dst = edge_neighbours(faces)
        pieces = mesh_cleanup.piece_area_keep(vertices, faces, src, dst, piece_minimum)
        spurs = np.ones(len(faces), dtype=bool) if fused else mesh_cleanup.spur_keep(len(faces), src, dst)
        loose = pieces & spurs
        cut_off = mesh_cleanup.cut_off_pieces(faces, ~loose, src, dst, np.unique(ceiling_faces))
        held_parts.append((faces[cut_off], classes[cut_off], slots[cut_off], costs[cut_off], behind[cut_off]))
        report["cut_off_faces_kept_for_toggle"] = int(cut_off.sum())
        report["fragment_faces_left_out"] = int((~pieces & ~cut_off).sum())
        report["spur_faces_left_out"] = int((pieces & ~spurs & ~cut_off).sum())
        faces, classes, corners, normals, active, slots, costs, behind = faces[loose], classes[loose], corners[loose], normals[loose], active[loose], slots[loose], costs[loose], behind[loose]
        src, dst = edge_neighbours(faces)
        pieces = mesh_cleanup.piece_area_keep(vertices, faces, src, dst, piece_minimum)
        faces, classes, corners, normals, active, slots, costs, behind = faces[pieces], classes[pieces], corners[pieces], normals[pieces], active[pieces], slots[pieces], costs[pieces], behind[pieces]
        src, dst = edge_neighbours(faces)
        level = mesh_cleanup.floor_level(boxes)
        low_level = level if level is not None else float(vertices[faces][:, :, 1].min())
        protect = vertices[faces].mean(axis=1)[:, 1] < low_level + mesh_cleanup.FRINGE_MIN_HEIGHT
        opened = mesh_cleanup.opening_by_distance(vertices[faces].mean(axis=1), src, dst, protect=protect)
        ribbon = ~opened
        held_parts.append((faces[ribbon], classes[ribbon], slots[ribbon], costs[ribbon], behind[ribbon]))
        report["cut_ribbon_faces_left_out"] = int(ribbon.sum())
        faces, classes, corners, normals, active, slots, costs, behind = faces[~ribbon], classes[~ribbon], corners[~ribbon], normals[~ribbon], active[~ribbon], slots[~ribbon], costs[~ribbon], behind[~ribbon]
        src, dst = edge_neighbours(faces)
        pieces = mesh_cleanup.piece_area_keep(vertices, faces, src, dst, piece_minimum)
        faces, classes, corners, normals, active, slots, costs, behind = faces[pieces], classes[pieces], corners[pieces], normals[pieces], active[pieces], slots[pieces], costs[pieces], behind[pieces]
        src, dst = edge_neighbours(faces)
        vertices, ceiling_report = ceiling_line.trim(vertices, faces, ceiling_faces)
        report.update(ceiling_report)
        vertices, report["edge_points_smoothed"] = mesh_cleanup.smooth_edges(vertices, faces, movable=at_cut)
        level = mesh_cleanup.floor_level(boxes)
        high_enough = vertices[:, 1] > (level + mesh_cleanup.CUT_MIN_HEIGHT if level is not None else -np.inf)
        vertices, cut_report = mesh_cleanup.smooth_cut(vertices, faces, high_enough)
        report.update(cut_report)
        shown_count = len(faces)
        faces = np.concatenate([faces] + [part[0] for part in held_parts])
        classes = np.concatenate([classes] + [part[1] for part in held_parts])
        slots = np.concatenate([slots] + [part[2] for part in held_parts])
        costs = np.concatenate([costs] + [part[3] for part in held_parts])
        behind = np.concatenate([behind] + [part[4] for part in held_parts])
        held = np.arange(len(faces)) >= shown_count
        report["ceiling_faces_kept_for_toggle"] = int(len(held_parts[0][0]))
        report["cut_faces_kept_for_toggle"] = int(sum(len(part[0]) for part in held_parts[1:]))
        src, dst = edge_neighbours(faces)
        corners = vertices[faces]
        cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
        normals = cross / np.maximum(np.linalg.norm(cross, axis=1), 1e-12)[:, None]
    report["seconds_scoring"] = round(time.time() - started, 1)
    thumbs = {int(i): luminance_thumb(frames[i]["image"], 256) for i in np.unique(slots[slots >= 0])}
    log("  photos loaded for colour")
    samples = candidate_colours(slots, costs, corners, frames, thumbs)
    costs, report["faces_with_outlier_photo"] = outlier_costs(costs, samples)
    weights = None
    if clean:
        on_plane = np.zeros(len(vertices), dtype=bool)
        on_plane[:len(snapped)] = snapped
        weights = mesh_cleanup.seam_weights(faces, on_plane, src, dst, mesh_cleanup.in_furniture(corners.mean(axis=1), boxes))
    labels = solve_labels(slots, costs, src, dst, seam=seam_cost, weights=weights)
    report["faces_in_photo"] = int((labels[~held] >= 0).sum())
    report["faces_from_high_res_photos"] = int(sum(int((labels == slot).sum()) for slot, f in enumerate(frames) if f.get("high_res")))
    report["faces_filled"] = fill_from_neighbours(labels, corners, normals, frames, src, dst)
    report["faces_behind_mesh_in_photo"] = int((behind & (labels >= 0)).sum())
    used = np.unique(labels[labels >= 0])
    if colour == "views":
        gains = np.ones((len(frames), 3))
        offsets, labelled = view_tints(faces, labels, slots, costs, corners, frames, thumbs)
    else:
        centroids = corners.mean(axis=1)
        gains = photo_gains(slots, costs, centroids, frames, thumbs, used)
        offsets, labelled = seam_tints(faces, labels, vertices, frames, thumbs, gains, src, dst)
    face_offsets = np.zeros((len(faces), 3, 3))
    face_offsets[labelled] = offsets.reshape(-1, 3, 3)
    uvs = np.zeros((len(faces), 6))
    for slot in used:
        mask = labels == slot
        uvs[mask] = face_uvs(corners[mask], frames[slot])
    report.update(texel_report(labels, uvs, corners, classes, frames))
    chart_of = charts(labels, src, dst)
    pages, atlas_uvs, face_page, scale, parts, baked = build_atlas(labels, uvs, chart_of, frames, gains, face_offsets, log)
    tints = np.exp(np.minimum(face_offsets[labelled] - baked, 0)).reshape(-1, 3)
    tint_of = np.ones((len(faces), 3, 3))
    tint_of[labelled] = tints.reshape(-1, 3, 3)
    shown = np.zeros((len(faces), 3))
    face_centroids = corners.mean(axis=1)
    for slot in used:
        mask = labels == slot
        shown[mask] = sample_colour(thumbs[int(slot)], frames[int(slot)], face_centroids[mask]) * gains[slot]
    shown[labelled] *= np.exp(face_offsets[labelled].mean(axis=1))
    plain = neighbour_colours(face_centroids, labels >= 0, np.clip(shown, 0, 1))
    report["faces_coloured_from_neighbours"] = int((labels[~held] < 0).sum())
    report["held_faces_in_photo"] = int((labels[held] >= 0).sum())
    report["held_faces_without_photo"] = int((labels[held] < 0).sum())
    groups = []
    page_of = np.full(len(faces), -1)
    page_of[labelled] = face_page
    uv_of = np.zeros((len(faces), 6))
    uv_of[labelled] = atlas_uvs
    hidden = np.zeros(len(faces), dtype=bool) if clean else np.isin(classes, HIDDEN_CLASSES)
    floor_level = floor_level_of(face_centroids, normals, floor_levels(boxes))
    floor_medians = plain_floor_colours(floor_level, labels >= 0, np.clip(shown, 0, 1))
    for page in range(-1, len(pages)):
        members = np.nonzero((page_of == page) & ~hidden & ~held)[0]
        if members.size == 0:
            continue
        if page >= 0:
            colours = tint_of[members]
        elif clean:
            known = labels >= 0
            colours = mesh_cleanup.corner_colours(corners[members], normals[members], face_centroids[known], normals[known], np.clip(shown[known], 0, 1)) ** 2.2
        else:
            colours = np.repeat(plain[members][:, None, :] ** 2.2, 3, axis=1)
        if page < 0 and floor_medians:
            for level, median in floor_medians.items():
                on_floor = floor_level[members] == level
                colours[on_floor] = np.clip(median, 0, 1) ** 2.2
            report["floor_faces_in_floor_colour"] = int(np.isin(floor_level[members], list(floor_medians)).sum())
        groups.append({"page": page, "faces": members, "uvs": uv_of[members] if page >= 0 else None, "colours": colours})
    photo_triangles = int((~held).sum())
    if held.any():
        known = labels >= 0
        for page in range(len(pages)):
            members = np.nonzero((page_of == page) & held)[0]
            if members.size:
                groups.append({"page": page, "faces": members, "uvs": uv_of[members], "colours": tint_of[members], "class": mesh_cleanup.CEILING_CLASS})
        plain_held = (page_of == -1) & held
        ceiling_plain = np.nonzero(plain_held & (classes == mesh_cleanup.CEILING_CLASS))[0]
        side_plain = np.nonzero(plain_held & (classes != mesh_cleanup.CEILING_CLASS))[0]
        if side_plain.size:
            side_colours = mesh_cleanup.corner_colours(corners[side_plain], normals[side_plain], face_centroids[known], normals[known], np.clip(shown[known], 0, 1)) ** 2.2
            groups.append({"page": -1, "faces": side_plain, "uvs": None, "colours": side_colours, "class": mesh_cleanup.CEILING_CLASS})
        if ceiling_plain.size:
            ceiling_colours = mesh_cleanup.corner_colours(corners[ceiling_plain], normals[ceiling_plain], face_centroids[known], normals[known], np.clip(shown[known], 0, 1)) ** 2.2 if known.any() else np.full((ceiling_plain.size, 3, 3), CEILING_SHADE ** 2.2)
            groups.append({"page": -1, "faces": ceiling_plain, "uvs": None, "colours": ceiling_colours, "class": mesh_cleanup.CEILING_CLASS})
    marks = plane_fill.room_marks(boxes if boxes else plane_fill.load_boxes(capture_path))
    scene_extras = {"rooms": marks} if marks else {}
    ceiling_seen = (labels >= 0) & held & (classes == mesh_cleanup.CEILING_CLASS)
    if ceiling_seen.any():
        scene_extras["ceiling_colour"] = [round(float(v), 3) for v in np.clip(np.median(shown[ceiling_seen], axis=0), 0, 1)]
    write_glb(out_path, vertices, faces, groups, pages, extras=scene_extras or None)
    report.update({
        "triangles": photo_triangles,
        "photos_checked": len(frames),
        "photos_in_texture": int(len(used)),
        "photo_parts": parts,
        "texture_pages": len(pages),
        "atlas_scale": round(scale, 3),
        "seconds": round(time.time() - started, 1),
        "glb_bytes": os.path.getsize(out_path),
    })
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build a Photo model GLB from a LiDAR capture folder (the unzipped export capture files).")
    parser.add_argument("capture", help="capture folder with mesh/ and frames/")
    parser.add_argument("out", help="output .glb path")
    parser.add_argument("--cache", help="file that keeps the photo scores between runs")
    parser.add_argument("--colour", choices=["views", "seams"], default="views", help="views evens each spot to the median of the photos that see it")
    parser.add_argument("--mesh", help="mesh folder with anchors.json to texture instead of the capture mesh/ folder")
    parser.add_argument("--fill-planes", action="store_true", help="fill holes in the floor and walls from the RoomPlan floor outline")
    parser.add_argument("--free-space", action="store_true", help="leave out triangles that the depth sees through in many photos")
    parser.add_argument("--clean", action="store_true", help="leave out what is under the floor, close small holes, cut the ceiling off cleanly and blend the colour where no photo sees")
    parser.add_argument("--skip-blurry", action="store_true", help="leave out photos that are both very blurry by the phone estimate and soft in the picture, up to 40 percent of the photos")
    parser.add_argument("--max-frames", type=int, default=0, help="use at most this many photos, spread over the capture")
    args = parser.parse_args(argv)
    try:
        report = texture_capture(args.capture, args.out, args.max_frames, cache=args.cache, colour=args.colour, free_space=args.free_space, mesh_folder=args.mesh, fill_planes=args.fill_planes, clean=args.clean, skip_blurry=args.skip_blurry)
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
