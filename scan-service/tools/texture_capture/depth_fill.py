import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree

import mesh_cleanup
import plane_fill

VOTE_CELL = 0.02
MIN_VIEWS = 4
MESH_GAP = 0.04
VOXEL = 0.01
TRUNC = 0.03
MIN_WEIGHT = 3
KEEP_GAP = 0.03
MIN_PIECE = 40
NEAR = 0.3
FAR = 3.0
EDGE_JUMP = 0.04
EDGE_SHARE = 0.02
CHUNK = 400_000
SHIFT = 1 << 19
SPAN = 1 << 20
WALL_INSET = 0.08
CEILING_INSET = 0.15
TOP_PERCENTILE = 99
AXES = ((0, 1, 2), (1, 2, 0), (2, 0, 1))


def encode(cells):
    shifted = cells.astype(np.int64) + SHIFT
    return (shifted[:, 0] * SPAN + shifted[:, 1]) * SPAN + shifted[:, 2]


def decode(keys):
    return np.stack([keys // (SPAN * SPAN), (keys // SPAN) % SPAN, keys % SPAN], axis=1) - SHIFT


def clean_depth(depth):
    padded = np.pad(depth, 1, mode="edge")
    height, width = depth.shape
    flying = np.zeros(depth.shape, dtype=bool)
    for (ay, ax), (by, bx) in (((1, 0), (1, 2)), ((0, 1), (2, 1))):
        first = padded[ay:ay + height, ax:ax + width]
        second = padded[by:by + height, bx:bx + width]
        gap = EDGE_JUMP + EDGE_SHARE * depth
        flying |= (np.minimum(first, second) + gap < depth) & (depth < np.maximum(first, second) - gap)
    out = depth.copy()
    out[flying] = 0
    out[depth < NEAR] = 0
    return out


def frame_points(frame, depth):
    dh, dw = depth.shape
    rows, cols = np.nonzero((depth > 0) & (depth <= FAR))
    z = depth[rows, cols]
    u = (cols + 0.5) * frame["width"] / dw
    v = (rows + 0.5) * frame["height"] / dh
    local = np.stack([(u - frame["cx"]) / frame["fx"] * z, -(v - frame["cy"]) / frame["fy"] * z, -z], axis=1)
    return local @ frame["pose"][:3, :3].T + frame["pose"][:3, 3]


def outline_distance(points, outline):
    best = np.full(len(points), np.inf)
    for k in range(len(outline)):
        a, b = outline[k], outline[(k + 1) % len(outline)]
        along = b - a
        share = np.clip((points - a) @ along / max(along @ along, 1e-12), 0, 1)
        best = np.minimum(best, np.linalg.norm(points - (a + share[:, None] * along), axis=1))
    return best


def room_space(points, boxes, mesh_points):
    floors = [b for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    if not floors or len(mesh_points) == 0:
        return np.ones(len(points), dtype=bool)
    level = mesh_cleanup.floor_level(boxes)
    top = float(np.percentile(mesh_points[:, 1], TOP_PERCENTILE)) - CEILING_INSET
    flat = points[:, [0, 2]]
    inside = np.zeros(len(points), dtype=bool)
    for floor in floors:
        outline = np.array(floor["corners"], dtype=np.float64)[:, [0, 2]]
        inside |= plane_fill.inside_polygon(flat, outline) & (outline_distance(flat, outline) > WALL_INSET)
    stairs = mesh_cleanup.in_stairs(points, boxes)
    height = points[:, 1] - level
    return ((inside & (height > 0.02)) | stairs) & (points[:, 1] < top)


def missing_cells(frames, depths, mesh_points, keep=None):
    per_frame = []
    for frame, depth in zip(frames, depths):
        if depth is None:
            continue
        points = frame_points(frame, depth)
        per_frame.append(np.unique(encode(np.floor(points / VOTE_CELL))))
    if not per_frame:
        return np.zeros((0, 3), dtype=np.int64)
    keys, views = np.unique(np.concatenate(per_frame), return_counts=True)
    cells = decode(keys[views >= MIN_VIEWS])
    if len(cells) == 0 or len(mesh_points) == 0:
        return cells
    centres = (cells + 0.5) * VOTE_CELL
    distance, _ = cKDTree(mesh_points).query(centres)
    wanted = distance > MESH_GAP
    if keep is not None:
        wanted &= keep(centres)
    return cells[wanted]


def band_voxels(cells):
    if len(cells) == 0:
        return np.zeros((0, 3), dtype=np.int64)
    ratio = int(round(VOTE_CELL / VOXEL))
    near = [(dx, dy, dz) for dx in (-1, 0, 1) for dy in (-1, 0, 1) for dz in (-1, 0, 1)]
    grown = np.unique(encode(np.concatenate([cells + np.array(o) for o in near])))
    grown = decode(grown)
    inner = np.array([(a, b, c) for a in range(ratio) for b in range(ratio) for c in range(ratio)])
    return np.unique(encode((grown[:, None, :] * ratio + inner[None]).reshape(-1, 3)))


def integrate(keys, frames, depths):
    total = np.zeros(len(keys), dtype=np.float32)
    weight = np.zeros(len(keys), dtype=np.float32)
    for start in range(0, len(keys), CHUNK):
        centres = (decode(keys[start:start + CHUNK]) + 0.5) * VOXEL
        part_total = np.zeros(len(centres), dtype=np.float32)
        part_weight = np.zeros(len(centres), dtype=np.float32)
        for frame, depth in zip(frames, depths):
            if depth is None:
                continue
            local = centres @ frame["view"][:3, :3].T + frame["view"][:3, 3]
            along = -local[:, 2]
            ahead = along > NEAR
            if not ahead.any():
                continue
            safe = np.where(ahead, along, 1.0)
            u = frame["fx"] * local[:, 0] / safe + frame["cx"]
            v = -frame["fy"] * local[:, 1] / safe + frame["cy"]
            dh, dw = depth.shape
            du = np.floor(u * dw / frame["width"]).astype(np.int64)
            dv = np.floor(v * dh / frame["height"]).astype(np.int64)
            seen = ahead & (du >= 0) & (dv >= 0) & (du < dw) & (dv < dh)
            measured = np.zeros(len(centres), dtype=np.float32)
            measured[seen] = depth[dv[seen], du[seen]]
            sdf = measured - along
            use = seen & (measured > 0) & (sdf >= -TRUNC)
            part_total[use] += np.clip(sdf[use] / TRUNC, -1.0, 1.0)
            part_weight[use] += 1.0
        total[start:start + CHUNK] = part_total
        weight[start:start + CHUNK] = part_weight
    return total / np.maximum(weight, 1.0), weight


def surface_nets(cells, values):
    if len(cells) == 0:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64)
    order = np.argsort(cells)
    cells, values = cells[order], values[order]

    def lookup(wanted):
        index = np.clip(np.searchsorted(cells, wanted), 0, len(cells) - 1)
        return index, cells[index] == wanted

    grid = decode(cells)
    corner_offsets = np.array([(a, b, c) for a in (0, 1) for b in (0, 1) for c in (0, 1)])
    corner_index = np.zeros((len(cells), 8), dtype=np.int64)
    corner_ok = np.ones(len(cells), dtype=bool)
    for n, offset in enumerate(corner_offsets):
        index, ok = lookup(encode(grid + offset))
        corner_index[:, n] = index
        corner_ok &= ok
    corner_values = values[corner_index]
    mixed = corner_ok & (corner_values.min(axis=1) < 0) & (corner_values.max(axis=1) >= 0)
    edges = [(i, j) for i in range(8) for j in range(i + 1, 8) if np.abs(corner_offsets[i] - corner_offsets[j]).sum() == 1]
    position_sum = np.zeros((len(cells), 3))
    position_count = np.zeros(len(cells))
    for i, j in edges:
        a, b = corner_values[:, i], corner_values[:, j]
        cross = mixed & ((a < 0) != (b < 0))
        t = np.where(cross, a / np.where(cross, a - b, 1.0), 0.0)
        point = corner_offsets[i] + t[:, None] * (corner_offsets[j] - corner_offsets[i])
        position_sum[cross] += point[cross]
        position_count[cross] += 1
    vertex_of = np.full(len(cells), -1, dtype=np.int64)
    vertex_of[mixed] = np.arange(mixed.sum())
    vertices = (grid[mixed] + position_sum[mixed] / position_count[mixed][:, None] + 0.5) * VOXEL
    faces = []
    for axis, b_axis, c_axis in AXES:
        step = np.zeros(3, dtype=np.int64)
        step[axis] = 1
        index, ok = lookup(encode(grid + step))
        far_value = values[index]
        crossing = ok & ((values < 0) != (far_value < 0))
        base = grid[crossing]
        inside_first = values[crossing] < 0
        ring = []
        good = np.ones(len(base), dtype=bool)
        for db, dc in ((0, 0), (-1, 0), (-1, -1), (0, -1)):
            offset = np.zeros(3, dtype=np.int64)
            offset[b_axis], offset[c_axis] = db, dc
            cell_index, cell_ok = lookup(encode(base + offset))
            vertex = np.where(cell_ok, vertex_of[cell_index], -1)
            good &= vertex >= 0
            ring.append(vertex)
        ring = np.stack(ring, axis=1)[good]
        outward = np.where(inside_first[good], 1.0, -1.0)
        if len(ring) == 0:
            continue
        quad = vertices[ring]
        normal = np.cross(quad[:, 2] - quad[:, 0], quad[:, 3] - quad[:, 1])
        flip = normal[:, axis] * outward < 0
        ring[flip] = ring[flip][:, ::-1]
        faces.append(ring[:, [0, 1, 2]])
        faces.append(ring[:, [0, 2, 3]])
    if not faces:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64)
    return vertices, np.concatenate(faces)


def keep_pieces(vertices, faces, minimum):
    if len(faces) == 0:
        return faces
    a = np.concatenate([faces[:, 0], faces[:, 1]])
    b = np.concatenate([faces[:, 1], faces[:, 2]])
    graph = csr_matrix((np.ones(len(a)), (a, b)), shape=(len(vertices), len(vertices)))
    _, label = connected_components(graph, directed=False)
    piece = label[faces[:, 0]]
    sizes = np.bincount(piece)
    return faces[sizes[piece] >= minimum]


def depth_fill(frames, mesh_points, boxes=()):
    depths = [clean_depth(frame["depth"]) if frame.get("depth") is not None else None for frame in frames]
    keep = (lambda points: room_space(points, boxes, mesh_points)) if boxes else None
    cells = missing_cells(frames, depths, mesh_points, keep)
    report = {"depth_cells_missing_from_mesh": int(len(cells))}
    keys = band_voxels(cells)
    if len(keys) == 0:
        report["depth_faces_added"] = 0
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), report
    values, weight = integrate(keys, frames, depths)
    known = weight >= MIN_WEIGHT
    vertices, faces = surface_nets(keys[known], values[known])
    if len(faces):
        centroids = vertices[faces].mean(axis=1)
        distance, _ = cKDTree(mesh_points).query(centroids) if len(mesh_points) else (np.full(len(faces), np.inf), None)
        faces = faces[distance > KEEP_GAP]
        faces = keep_pieces(vertices, faces, MIN_PIECE)
        used = np.unique(faces)
        remap = np.full(len(vertices), -1, dtype=np.int64)
        remap[used] = np.arange(len(used))
        vertices, faces = vertices[used], remap[faces]
    report["depth_faces_added"] = int(len(faces))
    return vertices, faces, report
