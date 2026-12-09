import numpy as np

WALL_CLASS = 1
UP_NORMAL = 0.85
VERTEX_SAMPLE = 400000
SURFACE_BIN = 0.03
SURFACE_MIN_AREA = 0.05
SURFACE_RELATIVE = 0.25
FOOTPRINT_CELL = 0.05
FOOTPRINT_FILL = 0.72
FOOTPRINT_MIN_AREA = 0.15
FOOTPRINT_MAX_PARTS = 3
PARTITION_CELL = 0.05
PARTITION_NEAR_OUTLINE = 0.35
PARTITION_NEAR_BOX = 0.3
PARTITION_ALIGN_DEG = 12.0
STAIRS_ALIGN_DEG = 15.0
PARTITION_INLIER = 0.05
PARTITION_MIN_LENGTH = 1.0
PARTITION_RUN_GAP = 0.25
PARTITION_DENSITY = 0.35
PARTITION_ROUNDS = 8
PARTITION_TRIALS = 300
PARTITION_MIN_SPAN = 0.8
PARTITION_FLOOR_REACH = 0.8
STAIRS_BIN = 0.1
STAIRS_MIN_POINTS = 150
STAIRS_BELOW = 0.3
STAIRS_MAX_DROP = 3.2
STAIRS_MIN_DROP = 0.8
STAIRS_DEFAULT_DROP = 2.4
OPENING_CELL = 0.05
OPENING_MIN_WIDTH = 0.6
OPENING_MIN_HEIGHT = 0.8
OPENING_FILL = 0.8
OPENING_BEHIND_POINTS = 120
OPENING_MAX_WIDTH = 2.2
OPENING_BEHIND_MIN = 0.3
OPENING_BEHIND_MAX = 6.0
OPENING_WALL_BAND = 0.25


class MeshData:
    def __init__(self, vertices, faces, classes):
        self.vertices = np.asarray(vertices, dtype=np.float64)
        self.faces = np.asarray(faces)
        self.classes = np.asarray(classes)
        triangles = self.vertices[self.faces]
        normals = np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0])
        length = np.linalg.norm(normals, axis=1)
        valid = length > 1e-12
        normals[valid] /= length[valid, None]
        centroids = triangles.mean(axis=1)
        areas = length / 2
        up = valid & (normals[:, 1] > UP_NORMAL)
        self.up_centroids = centroids[up]
        self.up_areas = areas[up]
        wall_faces = self.faces[self.classes == WALL_CLASS]
        self.wall_vertices = self.vertices[np.unique(wall_faces.reshape(-1))] if len(wall_faces) else np.zeros((0, 3))
        step = max(1, len(self.vertices) // VERTEX_SAMPLE)
        self.sample = self.vertices[::step]


def oriented_local(points, centre, right, front):
    rel = points - centre
    return rel @ right, rel @ front


def surface_levels(heights, areas, low, high):
    if len(heights) == 0:
        return []
    keep = (heights >= low) & (heights <= high)
    if not keep.any():
        return []
    bins = np.arange(low, high + SURFACE_BIN, SURFACE_BIN)
    weight, edges = np.histogram(heights[keep], bins=bins, weights=areas[keep])
    smooth = np.convolve(weight, np.ones(3), mode="same")
    peak = float(smooth.max())
    if peak < SURFACE_MIN_AREA:
        return []
    levels = []
    for i in range(len(smooth)):
        left = smooth[i - 1] if i > 0 else 0.0
        right = smooth[i + 1] if i + 1 < len(smooth) else 0.0
        if smooth[i] >= SURFACE_RELATIVE * peak and smooth[i] >= SURFACE_MIN_AREA and smooth[i] >= left and smooth[i] > right:
            levels.append((float((edges[i] + edges[i + 1]) / 2), float(smooth[i])))
    return levels


def box_surfaces(mesh, centre, right, front, width, depth, margin=0.04):
    if len(mesh.up_centroids) == 0:
        return np.zeros(0), np.zeros(0)
    x, z = oriented_local(mesh.up_centroids, centre, right, front)
    inside = (np.abs(x) <= width / 2 + margin) & (np.abs(z) <= depth / 2 + margin)
    return mesh.up_centroids[inside, 1], mesh.up_areas[inside]


def measure_box(mesh, centre, right, front, width, height, depth, bottom, category):
    result = {}
    if mesh is None:
        return result
    heights, areas = box_surfaces(mesh, centre, right, front, width, depth)
    relative = heights - bottom
    levels = surface_levels(relative, areas, 0.1, height * 1.25)
    if category == "table" and levels:
        top = max(h for h, w in levels if w >= SURFACE_RELATIVE * max(w2 for _, w2 in levels))
        if 0.5 * height <= top <= 1.2 * height:
            result["top"] = top
    if category in ("sofa", "chair", "bed"):
        high = 0.85 if category == "bed" else 0.65
        seats = [(h, w) for h, w in surface_levels(relative, areas, 0.28, high)]
        if seats:
            result["seat"] = max(seats, key=lambda item: item[1])[0]
    if category in ("sofa", "chair", "storage", "bed", "refrigerator", "stove", "oven", "dishwasher", "washerDryer"):
        x, z = oriented_local(mesh.sample, centre, right, front)
        inside = (np.abs(x) <= width / 2 + 0.04) & (np.abs(z) <= depth / 2 + 0.04)
        top_points = mesh.sample[inside, 1] - bottom
        top_points = top_points[(top_points > 0.05) & (top_points < height * 1.3)]
        if len(top_points) >= 200:
            top = float(np.percentile(top_points, 97))
            if 0.7 * height <= top <= 1.15 * height:
                result["top"] = top
    return result


def largest_rectangle(grid):
    rows, cols = grid.shape
    heights = np.zeros(cols, dtype=int)
    best = (0, 0, 0, 0, 0)
    for r in range(rows):
        heights = np.where(grid[r], heights + 1, 0)
        stack = []
        for c in range(cols + 1):
            current = heights[c] if c < cols else 0
            start = c
            while stack and stack[-1][1] >= current:
                s, h = stack.pop()
                area = h * (c - s)
                if area > best[0]:
                    best = (area, r - h + 1, s, r + 1, c)
                start = s
            stack.append((start, current))
    return best


def footprint_rectangles(mesh, centre, right, front, width, height, depth, bottom):
    if mesh is None:
        return None
    x, z = oriented_local(mesh.sample, centre, right, front)
    rel_y = mesh.sample[:, 1] - bottom
    inside = (np.abs(x) <= width / 2 + 0.03) & (np.abs(z) <= depth / 2 + 0.03) & (rel_y > 0.15) & (rel_y < height + 0.05)
    if inside.sum() < 300:
        return None
    cols = max(2, int(np.ceil(width / FOOTPRINT_CELL)))
    rows = max(2, int(np.ceil(depth / FOOTPRINT_CELL)))
    cx = np.clip(((x[inside] + width / 2) / FOOTPRINT_CELL).astype(int), 0, cols - 1)
    cz = np.clip(((z[inside] + depth / 2) / FOOTPRINT_CELL).astype(int), 0, rows - 1)
    grid = np.zeros((rows, cols), dtype=bool)
    grid[cz, cx] = True
    padded = np.pad(grid, 2)
    closed = padded.copy()
    for _ in range(2):
        grown = closed.copy()
        grown[1:] |= closed[:-1]
        grown[:-1] |= closed[1:]
        grown[:, 1:] |= closed[:, :-1]
        grown[:, :-1] |= closed[:, 1:]
        closed = grown
    for _ in range(2):
        shrunk = closed.copy()
        shrunk[1:] &= closed[:-1]
        shrunk[:-1] &= closed[1:]
        shrunk[:, 1:] &= closed[:, :-1]
        shrunk[:, :-1] &= closed[:, 1:]
        closed = shrunk
    grid = closed[2:-2, 2:-2]
    if grid.sum() == 0 or grid.sum() / grid.size >= FOOTPRINT_FILL:
        return None
    rectangles = []
    work = grid.copy()
    for _ in range(FOOTPRINT_MAX_PARTS):
        area, r0, c0, r1, c1 = largest_rectangle(work)
        if area * FOOTPRINT_CELL * FOOTPRINT_CELL < FOOTPRINT_MIN_AREA:
            break
        rectangles.append((-width / 2 + c0 * FOOTPRINT_CELL, -width / 2 + c1 * FOOTPRINT_CELL, -depth / 2 + r0 * FOOTPRINT_CELL, -depth / 2 + r1 * FOOTPRINT_CELL))
        work[r0:r1, c0:c1] = False
    return rectangles if len(rectangles) >= 2 else None


def point_segment_distance(points, a, b):
    ab = b - a
    length2 = float(ab @ ab)
    if length2 < 1e-12:
        return np.linalg.norm(points - a, axis=1)
    t = np.clip(((points - a) @ ab) / length2, 0.0, 1.0)
    return np.linalg.norm(points - (a + t[:, None] * ab), axis=1)


def distance_to_outline(points, outline):
    best = np.full(len(points), np.inf)
    for k in range(len(outline)):
        best = np.minimum(best, point_segment_distance(points, outline[k], outline[(k + 1) % len(outline)]))
    return best


def snap_direction(direction, outline, tolerance_deg):
    best = None
    for k in range(len(outline)):
        edge = outline[(k + 1) % len(outline)] - outline[k]
        length = float(np.linalg.norm(edge))
        if length < 0.5:
            continue
        edge = edge / length
        for candidate in (edge, np.array([-edge[1], edge[0]])):
            cosine = float(np.clip(abs(direction @ candidate), 0.0, 1.0))
            angle = float(np.degrees(np.arccos(cosine)))
            if best is None or angle < best[0]:
                best = (angle, candidate if direction @ candidate >= 0 else -candidate)
    if best is None or best[0] > tolerance_deg:
        return None
    return best[1]


def inside_boxes(points, boxes, margin):
    mask = np.zeros(len(points), dtype=bool)
    for centre, right, front, up, width, height, depth in boxes:
        rel = points - centre
        mask |= (np.abs(rel @ right) <= width / 2 + margin) & (np.abs(rel @ up) <= height / 2 + margin) & (np.abs(rel @ front) <= depth / 2 + margin)
    return mask


def find_partitions(mesh, outline, level, height, boxes, seed=3):
    if mesh is None or len(mesh.wall_vertices) == 0:
        return []
    wall = mesh.wall_vertices
    band = (wall[:, 1] > level + 0.3) & (wall[:, 1] < level + min(height, 2.2) - 0.2)
    points3 = wall[band]
    if len(points3) < 100:
        return []
    keep = distance_to_outline(points3[:, [0, 2]], outline) > PARTITION_NEAR_OUTLINE
    keep &= ~inside_boxes(points3, boxes, PARTITION_NEAR_BOX)
    points3 = points3[keep]
    if len(points3) < 100:
        return []
    cells = np.unique(np.round(points3[:, [0, 2]] / PARTITION_CELL).astype(np.int64), axis=0)
    pool = cells * PARTITION_CELL
    rng = np.random.default_rng(seed)
    segments = []
    for _ in range(PARTITION_ROUNDS):
        if len(pool) < 40:
            break
        best = None
        for _ in range(PARTITION_TRIALS):
            i, j = rng.integers(0, len(pool), size=2)
            d = pool[j] - pool[i]
            length = np.linalg.norm(d)
            if length < 0.5:
                continue
            d = d / length
            normal = np.array([-d[1], d[0]])
            inliers = np.abs((pool - pool[i]) @ normal) < PARTITION_INLIER
            count = int(inliers.sum())
            if best is None or count > best[0]:
                best = (count, inliers)
        if best is None or best[0] < 20:
            break
        inliers = best[1]
        chosen = pool[inliers]
        centre = chosen.mean(axis=0)
        u, s, vt = np.linalg.svd(chosen - centre, full_matrices=False)
        direction = vt[0]
        t = (chosen - centre) @ direction
        order = np.argsort(t)
        t_sorted = t[order]
        breaks = np.nonzero(np.diff(t_sorted) > PARTITION_RUN_GAP)[0]
        starts = np.concatenate([[0], breaks + 1])
        stops = np.concatenate([breaks + 1, [len(t_sorted)]])
        run = max(range(len(starts)), key=lambda k: t_sorted[stops[k] - 1] - t_sorted[starts[k]])
        t0, t1 = t_sorted[starts[run]], t_sorted[stops[run] - 1]
        length = float(t1 - t0)
        count = int(stops[run] - starts[run])
        pool = pool[~inliers]
        if length < PARTITION_MIN_LENGTH or count < length / PARTITION_CELL * PARTITION_DENSITY:
            continue
        a = centre + direction * t0
        b = centre + direction * t1
        snapped = snap_direction(direction, outline, PARTITION_ALIGN_DEG)
        if snapped is None:
            continue
        middle = (a + b) / 2
        a = middle - snapped * length / 2
        b = middle + snapped * length / 2
        near = point_segment_distance(points3[:, [0, 2]], a, b) < 0.08
        if near.sum() < 30:
            continue
        span = float(np.percentile(points3[near, 1], 95) - np.percentile(points3[near, 1], 5))
        if span < PARTITION_MIN_SPAN:
            continue
        if float(np.percentile(points3[near, 1], 5)) > level + PARTITION_FLOOR_REACH:
            continue
        segments.append((a, b))
    return segments


def minimum_rectangle(points):
    hull = convex_hull(points)
    best = None
    for k in range(len(hull)):
        edge = hull[(k + 1) % len(hull)] - hull[k]
        length = np.linalg.norm(edge)
        if length < 1e-9:
            continue
        ux = edge / length
        uz = np.array([-ux[1], ux[0]])
        a = hull @ ux
        b = hull @ uz
        area = (a.max() - a.min()) * (b.max() - b.min())
        if best is None or area < best[0]:
            best = (area, ux, uz, (a.min() + a.max()) / 2, (b.min() + b.max()) / 2, a.max() - a.min(), b.max() - b.min())
    _, ux, uz, ca, cb, wa, wb = best
    centre = ux * ca + uz * cb
    return centre, ux, uz, float(wa), float(wb)


def convex_hull(points):
    pts = sorted(set(map(tuple, np.round(points, 6))))
    if len(pts) <= 2:
        return np.array(pts, dtype=np.float64)

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    lower, upper = [], []
    for p in pts:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], p) <= 0:
            lower.pop()
        lower.append(p)
    for p in reversed(pts):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], p) <= 0:
            upper.pop()
        upper.append(p)
    return np.array(lower[:-1] + upper[:-1], dtype=np.float64)


def stairwell(mesh, outline, level, seed, cell=0.05, reach=3.0):
    from scipy import ndimage
    from PIL import Image, ImageDraw

    if mesh is None:
        return None
    pts = mesh.sample
    low = (pts[:, 1] < level - 0.5) & (pts[:, 1] > level - STAIRS_MAX_DROP - 0.6)
    if int(low.sum()) < STAIRS_MIN_POINTS:
        return None
    origin = outline.min(axis=0) - 0.1
    top = outline.max(axis=0) + 0.1
    cols = int(np.ceil((top[0] - origin[0]) / cell))
    rows = int(np.ceil((top[1] - origin[1]) / cell))

    def cells(xz):
        ix = np.clip(((xz[:, 0] - origin[0]) / cell).astype(int), 0, cols - 1)
        iz = np.clip(((xz[:, 1] - origin[1]) / cell).astype(int), 0, rows - 1)
        return iz, ix

    below = np.zeros((rows, cols), dtype=bool)
    iz, ix = cells(pts[low][:, [0, 2]])
    below[iz, ix] = True
    below = ndimage.binary_closing(below, iterations=2)
    level_faces = mesh.up_centroids[np.abs(mesh.up_centroids[:, 1] - level) < 0.12]
    floor = np.zeros((rows, cols), dtype=bool)
    if len(level_faces):
        iz, ix = cells(level_faces[:, [0, 2]])
        floor[iz, ix] = True
    floor = ndimage.binary_dilation(floor, iterations=3)
    image = Image.new("L", (cols, rows), 0)
    ImageDraw.Draw(image).polygon([tuple((p - origin) / cell) for p in outline], fill=255)
    room = np.asarray(image) > 0
    room = ndimage.binary_erosion(room, iterations=2)
    candidate = below & ~floor & room
    candidate = ndimage.binary_opening(candidate, iterations=3)
    labels, count = ndimage.label(candidate)
    best = None
    for index in range(1, count + 1):
        zs, xs = np.nonzero(labels == index)
        area = len(xs) * cell * cell
        if area < 0.5:
            continue
        centre = np.array([xs.mean() * cell + origin[0], zs.mean() * cell + origin[1]])
        distance = float(np.linalg.norm(centre - seed))
        if distance > reach:
            continue
        if best is None or distance < best[0]:
            best = (distance, xs, zs)
    if best is None:
        return None
    _, xs, zs = best
    points = np.stack([xs * cell + origin[0] + cell / 2, zs * cell + origin[1] + cell / 2], axis=1)
    centre, ux, uz, wa, wb = minimum_rectangle(points)
    snapped = snap_direction(ux, outline, STAIRS_ALIGN_DEG)
    if snapped is not None:
        ux = snapped
        uz = np.array([-ux[1], ux[0]])
        along = points @ ux
        across_ = points @ uz
        wa = float(along.max() - along.min())
        wb = float(across_.max() - across_.min())
        centre = ux * float(along.max() + along.min()) / 2 + uz * float(across_.max() + across_.min()) / 2
    if wa >= wb:
        axis, across, length, width = ux, uz, wa, wb
    else:
        axis, across, length, width = uz, ux, wb, wa
    return centre, axis, across, float(length), float(width)


def stairs_profile(mesh, centre, axis, across, length, width, level):
    rel = mesh.up_centroids[:, [0, 2]] - centre
    s = rel @ axis
    w = rel @ across
    inside = (np.abs(s) <= length / 2 + 0.05) & (np.abs(w) <= width / 2 + 0.05) & (mesh.up_centroids[:, 1] < level - 0.15) & (mesh.up_centroids[:, 1] > level - STAIRS_MAX_DROP - 0.6)
    s = s[inside]
    y = mesh.up_centroids[inside, 1] - level
    bins = np.arange(-length / 2, length / 2 + STAIRS_BIN, STAIRS_BIN)
    centres, surface = [], []
    for k in range(len(bins) - 1):
        sel = (s >= bins[k]) & (s < bins[k + 1])
        if int(sel.sum()) >= 3:
            centres.append((bins[k] + bins[k + 1]) / 2)
            surface.append(float(np.median(y[sel])))
    result = {"direction": 1, "drop": STAIRS_DEFAULT_DROP, "fitted": False}
    if len(centres) < 4:
        return result
    slope, intercept = np.polyfit(np.array(centres), np.array(surface), 1)
    if abs(slope) < 0.2:
        return result
    far = intercept + slope * (length / 2 if slope < 0 else -length / 2)
    result["direction"] = 1 if slope < 0 else -1
    result["drop"] = float(np.clip(-far, STAIRS_MIN_DROP, STAIRS_MAX_DROP))
    result["fitted"] = True
    return result


def find_missed_openings(mesh, outline_frames, level, height, known, boxes):
    if mesh is None:
        return []
    found = []
    pts = mesh.sample
    for k, frame in enumerate(outline_frames):
        if frame is None:
            continue
        a, _, direction, inward, length = frame
        if length < 1.0:
            continue
        cols = int(np.ceil(length / OPENING_CELL))
        rows = int(np.ceil(height / OPENING_CELL))
        rel = pts[:, [0, 2]] - a
        along = rel @ direction
        depth = rel @ inward
        close = (np.abs(depth) < OPENING_WALL_BAND) & (along >= 0) & (along <= length) & (pts[:, 1] > level) & (pts[:, 1] < level + height)
        occupied = np.zeros((rows, cols), dtype=bool)
        cu = np.clip((along[close] / OPENING_CELL).astype(int), 0, cols - 1)
        cv = np.clip(((pts[close, 1] - level) / OPENING_CELL).astype(int), 0, rows - 1)
        occupied[cv, cu] = True
        grown = occupied.copy()
        for _ in range(2):
            step = grown.copy()
            step[1:] |= grown[:-1]
            step[:-1] |= grown[1:]
            step[:, 1:] |= grown[:, :-1]
            step[:, :-1] |= grown[:, 1:]
            grown = step
        empty = ~grown
        for u0, u1 in known.get(k, []):
            empty[:, int(u0 / OPENING_CELL):int(np.ceil(u1 / OPENING_CELL))] = False
        for centre, right, front, up, w, h, d in boxes:
            corners = np.array([centre + right * sx * w / 2 + front * sz * d / 2 for sx in (-1, 1) for sz in (-1, 1)])
            corner_rel = corners[:, [0, 2]] - a
            corner_depth = corner_rel @ inward
            if corner_depth.min() > 1.0 or corner_depth.max() < -0.2:
                continue
            corner_along = corner_rel @ direction
            c_lo = int(max(0, np.floor((corner_along.min() - 0.1) / OPENING_CELL)))
            c_hi = int(min(cols, np.ceil((corner_along.max() + 0.1) / OPENING_CELL)))
            r_hi = int(min(rows, np.ceil((centre[1] + h / 2 - level + 0.1) / OPENING_CELL)))
            if c_hi > c_lo and r_hi > 0:
                empty[:r_hi, c_lo:c_hi] = False
        behind = (depth < -OPENING_BEHIND_MIN) & (depth > -OPENING_BEHIND_MAX) & (along >= 0) & (along <= length)
        behind_u = along[behind]
        behind_v = pts[behind, 1] - level
        found.extend(components(empty, k, length, behind_u, behind_v))
    return found


def components(empty, edge, length, behind_u, behind_v):
    from scipy import ndimage

    labels, count = ndimage.label(empty)
    results = []
    for index in range(1, count + 1):
        rows_idx, cols_idx = np.nonzero(labels == index)
        r0, r1 = rows_idx.min(), rows_idx.max() + 1
        c0, c1 = cols_idx.min(), cols_idx.max() + 1
        width = (c1 - c0) * OPENING_CELL
        height = (r1 - r0) * OPENING_CELL
        if width < OPENING_MIN_WIDTH or width > OPENING_MAX_WIDTH or height < OPENING_MIN_HEIGHT:
            continue
        if len(rows_idx) / float((r1 - r0) * (c1 - c0)) < OPENING_FILL:
            continue
        u0, u1 = c0 * OPENING_CELL, c1 * OPENING_CELL
        v0, v1 = r0 * OPENING_CELL, r1 * OPENING_CELL
        seen = int(((behind_u >= u0) & (behind_u <= u1) & (behind_v >= v0) & (behind_v <= v1)).sum())
        if seen < OPENING_BEHIND_POINTS:
            continue
        results.append({"edge": edge, "u0": float(u0), "u1": float(u1), "bottom": float(v0), "top": float(v1), "seen": seen})
    return results
