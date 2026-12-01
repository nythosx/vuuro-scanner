import numpy as np
from scipy import ndimage

import mesh_cleanup

PROXY_CLASS = 99
SEE_THROUGH_CLASS = 98
PROXY_CLASSES = (PROXY_CLASS, SEE_THROUGH_CLASS)
TRANSPARENT = ("television",)
SOLID = ("storage", "television", "refrigerator", "oven", "stove", "dishwasher", "washerDryer")
TABLES = ("table",)
MARGIN = 0.03
TIGHTEN = 0.06
MIN_FACES = 20
MIN_POINTS = 40
CELL = 0.04
HEIGHT_BIN = 0.05
LEG_BINS = 4
LEG_FILL = 0.5
LEG_PAD = 0.03
TOP_ZONE = 0.1
LEG_MIN_CELLS = 1
SLAB = 0.04
TOP_WINDOW = 0.15
TOP_ABOVE = 0.1
TOP_MIN_AREA = 0.05
CLUTTER = 0.8
FLOOR_GUARD = 0.04
LEG_TOP_GAP = 0.07
LEG_FLOOR_GAP = 0.04
MIN_THICKNESS = 0.02
FLAT_UP = 0.85
SEAM_WEIGHT = 12.0
COPLANAR = 0.99


def box_frame(box):
    matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
    return matrix[:3, 3], matrix[:3, 0], matrix[:3, 1], matrix[:3, 2], np.array([float(x) for x in box["dimensions"]]) / 2


def to_local(points, frame):
    centre, ax, ay, az, _ = frame
    rel = points - centre
    return np.stack([rel @ ax, rel @ ay, rel @ az], axis=1)


def cuboid(frame, lo, hi, level):
    centre, ax, ay, az, _ = frame
    corners = []
    for sx in (0, 1):
        for sy in (0, 1):
            for sz in (0, 1):
                local = np.array([hi[0] if sx else lo[0], hi[1] if sy else lo[1], hi[2] if sz else lo[2]])
                corners.append(centre + ax * local[0] + ay * local[1] + az * local[2])
    corners = np.array(corners)
    middle = corners.mean(axis=0)
    quads = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    bottom_world = float(corners[:, 1].min())
    faces = []
    for quad in quads:
        points = corners[list(quad)]
        if points[:, 1].max() <= bottom_world + 1e-6 and level is not None and bottom_world <= level + FLOOR_GUARD:
            continue
        for tri in ((quad[0], quad[1], quad[2]), (quad[0], quad[2], quad[3])):
            p = corners[list(tri)]
            normal = np.cross(p[1] - p[0], p[2] - p[0])
            if np.dot(normal, p.mean(axis=0) - middle) < 0:
                tri = (tri[0], tri[2], tri[1])
            faces.append(tri)
    return corners, np.array(faces, dtype=np.int64)


def face_data(vertices, faces):
    corners = vertices[faces]
    centroids = corners.mean(axis=1)
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    area = np.linalg.norm(cross, axis=1) / 2
    normals = cross / np.maximum(2 * area, 1e-12)[:, None]
    return centroids, normals, area


def table_top(local_centroids, normals, area, half_y):
    up = (normals[:, 1] > FLAT_UP) & (local_centroids[:, 1] > half_y - TOP_WINDOW) & (local_centroids[:, 1] < half_y + TOP_ABOVE)
    if not up.any():
        return None
    heights = local_centroids[up, 1]
    weights = area[up]
    bins = np.arange(half_y - TOP_WINDOW, half_y + TOP_ABOVE + 0.01, 0.01)
    counts, _ = np.histogram(heights, bins=bins, weights=weights)
    best = int(np.argmax(counts))
    if counts[best] < TOP_MIN_AREA:
        return None
    near = np.abs(heights - (bins[best] + 0.005)) < 0.02
    order = np.argsort(heights[near])
    cumulative = np.cumsum(weights[near][order])
    return float(heights[near][order][np.searchsorted(cumulative, cumulative[-1] / 2)])


def legs(points_local, frame_floor, top, x0, x1, z0, z1):
    low = frame_floor + LEG_FLOOR_GAP
    high = top - SLAB - LEG_TOP_GAP
    if high - low < HEIGHT_BIN * LEG_BINS:
        return []
    nx = max(1, int(np.ceil((x1 - x0) / CELL)))
    nz = max(1, int(np.ceil((z1 - z0) / CELL)))
    nb = max(1, int(np.ceil((high - low) / HEIGHT_BIN)))
    pick = (points_local[:, 1] >= low) & (points_local[:, 1] < high) & (points_local[:, 0] >= x0) & (points_local[:, 0] < x1) & (points_local[:, 2] >= z0) & (points_local[:, 2] < z1)
    if not pick.any():
        return []
    p = points_local[pick]
    ix = np.clip(((p[:, 0] - x0) / CELL).astype(int), 0, nx - 1)
    iz = np.clip(((p[:, 2] - z0) / CELL).astype(int), 0, nz - 1)
    ib = np.clip(((p[:, 1] - low) / HEIGHT_BIN).astype(int), 0, nb - 1)
    occupied = np.zeros((nx, nz, nb), dtype=bool)
    occupied[ix, iz, ib] = True
    filled = occupied.sum(axis=2)
    reaches = occupied[:, :, :2].any(axis=2) & occupied[:, :, -2:].any(axis=2)
    support = (filled >= LEG_BINS) & reaches & (filled >= LEG_FILL * nb)
    labels, count = ndimage.label(support, structure=np.ones((3, 3)))
    found = []
    for index in range(1, count + 1):
        cells = np.argwhere(labels == index)
        if len(cells) < LEG_MIN_CELLS:
            continue
        lo_x = x0 + cells[:, 0].min() * CELL
        hi_x = x0 + (cells[:, 0].max() + 1) * CELL
        lo_z = z0 + cells[:, 1].min() * CELL
        hi_z = z0 + (cells[:, 1].max() + 1) * CELL
        found.append((lo_x, hi_x, lo_z, hi_z))
    return found


def regularise(vertices, faces, classes, behind, boxes, solid=()):
    level = mesh_cleanup.floor_level(boxes)
    report = {"proxy_objects": [], "proxy_faces_removed": 0, "proxy_faces_added": 0}
    objects = []
    for box in boxes:
        if box.get("kind") == "object" and len(box.get("transform", [])) == 16 and len(box.get("dimensions", [])) == 3:
            objects.append((str(box.get("category", "")), box_frame(box)))
    wanted = [(c, f) for c, f in objects if c in solid or c in TABLES]
    if not wanted or len(faces) == 0:
        return vertices, faces, classes, behind, report
    centroids, normals, area = face_data(vertices, faces)
    protected = (normals[:, 1] > FLAT_UP) & (level is not None) & (np.abs(centroids[:, 1] - (level if level is not None else 0.0)) < FLOOR_GUARD)
    keep = np.ones(len(faces), dtype=bool)
    new_vertices, new_faces, new_classes = [], [], []
    next_index = len(vertices)
    for category, frame in wanted:
        half = frame[4]
        local = to_local(centroids, frame)
        horizontal = (np.abs(local[:, 0]) <= half[0] + MARGIN) & (np.abs(local[:, 2]) <= half[2] + MARGIN)
        if category in TABLES:
            vertical = (local[:, 1] >= -half[1] - MARGIN) & (local[:, 1] <= half[1] + CLUTTER)
        else:
            vertical = np.abs(local[:, 1]) <= half[1] + MARGIN
        region = horizontal & vertical & keep & ~protected
        for other_category, other in objects:
            if other is frame or other_category in SOLID or other_category in TABLES:
                continue
            inside_other = np.all(np.abs(to_local(centroids, other)) <= other[4] + MARGIN, axis=1)
            region &= ~inside_other
        if int(region.sum()) < MIN_FACES:
            continue
        used = np.unique(faces[region])
        points = to_local(vertices[used], frame)
        if len(points) < MIN_POINTS:
            continue
        pieces = []
        removal = region
        if category in SOLID:
            lo = np.clip(np.percentile(points, 3, axis=0), -half, -half + TIGHTEN)
            hi = np.clip(np.percentile(points, 97, axis=0), half - TIGHTEN, half)
            for axis in range(3):
                if hi[axis] - lo[axis] < MIN_THICKNESS:
                    middle = (hi[axis] + lo[axis]) / 2
                    lo[axis], hi[axis] = middle - MIN_THICKNESS / 2, middle + MIN_THICKNESS / 2
            pieces.append((lo, hi))
        else:
            top = table_top(local, normals, area, half[1])
            if top is None:
                top = float(half[1])
            on_top = points[np.abs(points[:, 1] - top) < 0.05]
            if len(on_top) >= MIN_POINTS:
                x0, x1 = float(np.clip(np.percentile(on_top[:, 0], 2), -half[0] - MARGIN, half[0])), float(np.clip(np.percentile(on_top[:, 0], 98), -half[0], half[0] + MARGIN))
                z0, z1 = float(np.clip(np.percentile(on_top[:, 2], 2), -half[2] - MARGIN, half[2])), float(np.clip(np.percentile(on_top[:, 2], 98), -half[2], half[2] + MARGIN))
            else:
                x0, x1, z0, z1 = -half[0], half[0], -half[2], half[2]
            pieces.append((np.array([x0, top - SLAB, z0]), np.array([x1, top, z1])))
            floor_local = (level - frame[0][1]) if level is not None else -half[1]
            outside = np.ones(len(used), dtype=bool)
            for other_category, other in objects:
                if other is frame:
                    continue
                outside &= ~np.all(np.abs(to_local(vertices[used], other)) <= other[4] + MARGIN, axis=1)
            found = legs(points[outside], floor_local, top, x0, x1, z0, z1)
            below = region & (local[:, 1] < top - TOP_ZONE)
            keep_below = below.copy()
            for lx0, lx1, lz0, lz1 in found:
                pieces.append((np.array([lx0, floor_local, lz0]), np.array([lx1, top - SLAB, lz1])))
                keep_below &= ~((local[:, 0] >= lx0 - LEG_PAD) & (local[:, 0] <= lx1 + LEG_PAD) & (local[:, 2] >= lz0 - LEG_PAD) & (local[:, 2] <= lz1 + LEG_PAD))
            removal = region & ~keep_below
        for lo, hi in pieces:
            corners, tris = cuboid(frame, lo, hi, level)
            new_vertices.append(corners)
            new_faces.append(tris + next_index)
            new_classes.append(np.full(len(tris), SEE_THROUGH_CLASS if category in TRANSPARENT else PROXY_CLASS, dtype=classes.dtype))
            next_index += len(corners)
        keep &= ~removal
        report["proxy_objects"].append({"category": category, "parts": len(pieces), "faces_replaced": int(removal.sum())})
    if not new_faces:
        return vertices, faces, classes, behind, report
    added = np.concatenate(new_faces)
    report["proxy_faces_removed"] = int((~keep).sum())
    report["proxy_faces_added"] = int(len(added))
    vertices = np.concatenate([vertices, np.concatenate(new_vertices)])
    faces = np.concatenate([faces[keep], added])
    classes = np.concatenate([classes[keep], np.concatenate(new_classes)])
    behind = np.concatenate([behind[keep], np.zeros(len(added), dtype=bool)])
    return vertices, faces, classes, behind, report
