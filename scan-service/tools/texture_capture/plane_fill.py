import json
import os

import numpy as np

import ceiling_line

CELL = 0.05
GAP = 0.06
PLANE_REACH = 0.15
WALL_MIN_VERTICES = 200
WALL_MIN_HEIGHT = 1.8
WALL_MAX_HEIGHT = 4.0
COLUMN_SHARE = 0.3
OPENING_REACH = 0.25
STAIRS_MARGIN = 0.15
BELOW_FLOOR = 0.3
FLOOR_CLASS = 2
OVERLAP_CELLS = 2
BEHIND = 0.005
BACKING = 0.02
END_REACH_CELLS = 12
COLUMN_GAP_CELLS = 6
TOP_SPREAD_CELLS = 3
TOP_MIN = 0.5
UPPER_REACH = 0.25
UPPER_MIN = 1.0
UPPER_POINTS = 10
UPPER_PERCENTILE = 25
UPPER_JUMP = 1.0
RUN_GAP_CELLS = 12
SEEN_PAST_MIN = 2
TOP_CLOSE_CELLS = 8
SOLID_OBJECTS = ("storage", "refrigerator", "oven", "stove", "dishwasher", "washerDryer")
WALL_SKIP = 0.15
OBJECT_CLASS = 0
TOP_OBJECTS = ("table",) + SOLID_OBJECTS
TOP_REACH = 0.08
TOP_GROW_ROUNDS = 10
TOP_BELOW = 0.003
WALL_CLASS = 1
FLOOR_REACH = 1.0
FLOOR_SEEN_MIN = 2
FLOOR_BLOCK_LOW = 0.15
FLOOR_BLOCK_HIGH = 2.0
FLOOR_UNDER_WALL_CELLS = 2
CEILING_CLASS = 3
CEILING_GAP = 0.12


def load_boxes(capture):
    path = os.path.join(capture, "roomplan_boxes.json")
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as handle:
        boxes = json.load(handle)
    return boxes if isinstance(boxes, list) else []


ALIGN_COARSE_SAMPLES = 400
ALIGN_START = 0.08
ALIGN_DONE = 0.06
ALIGN_GAIN = 0.6
ALIGN_ROUNDS = 15
ALIGN_GATE_START = 0.3
ALIGN_GATE_END = 0.06
ALIGN_STEP = 0.2
ALIGN_CELL = 0.05
ALIGN_CLIP = 0.3
ALIGN_TURN_STEP = 2.0
ALIGN_REACH = 2.0
ALIGN_SHIFT_STEP = 0.1
ALIGN_FLOOR_BIN = 0.02
ALIGN_FLOOR_SHARE = 0.3
ALIGN_FLOOR_BAND = 0.04
ALIGN_MIN_POINTS = 30
ALIGN_UP_MIN = 0.9
ALIGN_UPRIGHT_MAX = 0.3
ALIGN_FLIP_SLACK = 1.3
ALIGN_FLIP_OBJECTS = 1.3
ALIGN_OBJECT_MARGIN = 0.05


def box_matrix(box):
    values = box.get("transform") if isinstance(box, dict) else None
    if not isinstance(values, list) or len(values) != 16:
        return None
    return np.array(values, dtype=np.float64).reshape(4, 4).T


def wall_samples(boxes, step=ALIGN_STEP):
    points = []
    for box in boxes:
        matrix = box_matrix(box)
        dims = box.get("dimensions") or []
        if box.get("kind") != "wall" or matrix is None or len(dims) < 2:
            continue
        width, height = float(dims[0]), float(dims[1])
        xs = np.arange(-0.4, 0.4 + 1e-9, step / max(width, step))
        ys = np.arange(-0.4, 0.4 + 1e-9, step / max(height, step))
        grid = np.array([[x * width, y * height, 0.0] for x in xs for y in ys])
        points.append(grid @ matrix[:3, :3].T + matrix[:3, 3])
    return np.concatenate(points) if points else np.zeros((0, 3))


def moved_boxes(boxes, motion):
    result = []
    for box in boxes:
        if not isinstance(box, dict):
            result.append(box)
            continue
        moved = dict(box)
        matrix = box_matrix(box)
        if matrix is not None:
            moved["transform"] = (motion @ matrix).T.reshape(-1).tolist()
        corners = box.get("corners")
        if isinstance(corners, list) and corners:
            points = np.array(corners, dtype=np.float64)
            moved["corners"] = (points @ motion[:3, :3].T + motion[:3, 3]).tolist()
        result.append(moved)
    return result


def turn_matrix(angle):
    c, s = np.cos(angle), np.sin(angle)
    return np.array([[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]])


def lowest_floor(centroids, normals, areas, outline):
    up = normals[:, 1] > ALIGN_UP_MIN
    inside = up & inside_polygon(centroids[:, [0, 2]], outline)
    if inside.sum() < ALIGN_MIN_POINTS:
        return None
    heights = centroids[inside, 1]
    weights = areas[inside]
    edges = np.arange(heights.min(), heights.max() + 2 * ALIGN_FLOOR_BIN, ALIGN_FLOOR_BIN)
    counts, edges = np.histogram(heights, bins=edges, weights=weights)
    first = int(np.nonzero(counts >= counts.max() * ALIGN_FLOOR_SHARE)[0][0])
    centre = (edges[first] + edges[first + 1]) / 2
    near = np.abs(heights - centre) <= ALIGN_FLOOR_BAND
    return float(np.average(heights[near], weights=weights[near]))


def coarse_turn(samples, wall_points):
    samples = samples[::max(1, len(samples) // ALIGN_COARSE_SAMPLES)]
    from scipy.ndimage import distance_transform_edt
    low = wall_points[:, [0, 2]].min(axis=0) - ALIGN_REACH
    high = wall_points[:, [0, 2]].max(axis=0) + ALIGN_REACH
    size = np.ceil((high - low) / ALIGN_CELL).astype(int) + 1
    cells = np.floor((wall_points[:, [0, 2]] - low) / ALIGN_CELL).astype(int)
    empty = np.ones(size, dtype=bool)
    empty[cells[:, 0], cells[:, 1]] = False
    distance = np.minimum(distance_transform_edt(empty) * ALIGN_CELL, ALIGN_CLIP)
    centre = samples.mean(axis=0)
    shifts = np.arange(-ALIGN_REACH, ALIGN_REACH + 1e-9, ALIGN_SHIFT_STEP)
    grid = np.stack(np.meshgrid(shifts, shifts, indexing="ij"), axis=-1).reshape(-1, 2) + (wall_points[:, [0, 2]].mean(axis=0) - centre[[0, 2]])
    best = (np.inf, 0.0, np.zeros(2))
    for degrees in np.arange(0.0, 360.0, ALIGN_TURN_STEP):
        angle = np.radians(degrees)
        flat = ((samples - centre) @ turn_matrix(angle).T + centre)[:, [0, 2]]
        spots = np.floor((flat[None, :, :] + grid[:, None, :] - low) / ALIGN_CELL).astype(int)
        spots[..., 0] = np.clip(spots[..., 0], 0, size[0] - 1)
        spots[..., 1] = np.clip(spots[..., 1], 0, size[1] - 1)
        score = distance[spots[..., 0], spots[..., 1]].mean(axis=1)
        pick = int(score.argmin())
        if score[pick] < best[0]:
            best = (float(score[pick]), angle, grid[pick])
    return best[1], np.array([best[2][0], 0.0, best[2][1]]), centre


def refine_turn(samples, tree, wall_points, wall_normals, centre, turn, shift):
    for gate in np.linspace(ALIGN_GATE_START, ALIGN_GATE_END, ALIGN_ROUNDS):
        moved = (samples - centre) @ turn_matrix(turn).T + centre + shift
        distance, nearest = tree.query(moved)
        normal = wall_normals[nearest]
        residual = ((moved - wall_points[nearest]) * normal).sum(axis=1)
        keep = (distance < gate) & (np.abs(residual) < gate)
        if keep.sum() < ALIGN_MIN_POINTS:
            break
        offset = moved[keep] - centre
        lever = offset[:, 2] * normal[keep, 0] - offset[:, 0] * normal[keep, 2]
        system = np.stack([lever, normal[keep, 0], normal[keep, 2]], axis=1)
        step = np.linalg.lstsq(system, -residual[keep], rcond=None)[0]
        turn += step[0]
        shift = shift @ turn_matrix(step[0]).T + np.array([step[1], 0.0, step[2]])
    motion = np.eye(4)
    motion[:3, :3] = turn_matrix(turn)
    motion[:3, 3] = centre - motion[:3, :3] @ centre + shift
    return motion


def object_fit(boxes, vertices):
    total = 0
    for box in boxes:
        matrix = box_matrix(box)
        dims = box.get("dimensions") or []
        if box.get("kind") != "object" or matrix is None or len(dims) != 3:
            continue
        local = (vertices - matrix[:3, 3]) @ matrix[:3, :3]
        total += int((np.abs(local) <= np.asarray(dims, dtype=np.float64) / 2 + ALIGN_OBJECT_MARGIN).all(axis=1).sum())
    return total


def align_boxes(boxes, vertices, faces):
    from scipy.spatial import cKDTree
    report = {"boxes_aligned": False}
    samples = wall_samples(boxes)
    if len(samples) < ALIGN_MIN_POINTS or len(faces) == 0:
        return boxes, report
    corners = vertices[faces]
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    areas = np.linalg.norm(cross, axis=1) / 2
    normals = cross / np.maximum(2 * areas, 1e-12)[:, None]
    centroids = corners.mean(axis=1)
    upright = (np.abs(normals[:, 1]) < ALIGN_UPRIGHT_MAX) & (areas > 0)
    if upright.sum() < ALIGN_MIN_POINTS:
        return boxes, report
    wall_points, wall_normals = centroids[upright], normals[upright]
    tree = cKDTree(wall_points)
    before = float(np.median(tree.query(samples)[0]))
    report["wall_misfit_before_m"] = round(before, 3)
    if before < ALIGN_START:
        return boxes, report
    turn, shift, centre = coarse_turn(samples, wall_points)
    options = []
    for flip in (0.0, np.pi):
        motion = refine_turn(samples, tree, wall_points, wall_normals, centre, turn + flip, shift)
        misfit = float(np.median(tree.query(samples @ motion[:3, :3].T + motion[:3, 3])[0]))
        options.append((misfit, object_fit(moved_boxes(boxes, motion), vertices), motion))
    best = min(options, key=lambda option: option[0])
    for option in options:
        if option is not best and option[0] <= best[0] * ALIGN_FLIP_SLACK and option[1] > best[1] * ALIGN_FLIP_OBJECTS:
            best = option
    after, _, motion = best
    turn = float(np.arctan2(motion[0, 2], motion[0, 0]))
    report["wall_misfit_after_m"] = round(after, 3)
    if after > ALIGN_DONE or after > before * ALIGN_GAIN:
        return boxes, report
    aligned = moved_boxes(boxes, motion)
    floors = [b for b in aligned if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    lift = 0.0
    if floors:
        points = np.array(min(floors, key=lambda b: float(np.median(np.array(b["corners"], dtype=np.float64)[:, 1])))["corners"], dtype=np.float64)
        level = lowest_floor(centroids, normals, areas, points[:, [0, 2]])
        if level is not None:
            lift = level - float(np.median(points[:, 1]))
            motion[1, 3] += lift
            aligned = moved_boxes(boxes, motion)
    report.update({
        "boxes_aligned": True,
        "boxes_turned_deg": round(float(np.degrees(turn)) % 360, 1),
        "boxes_moved_m": [round(float(v), 3) for v in motion[:3, 3]],
    })
    return aligned, report


ROOM_MARK_MIN_AREA = 0.25


def floor_label_point(x, z):
    cross = x * np.roll(z, -1) - np.roll(x, -1) * z
    twice = float(np.sum(cross))
    if abs(twice) < 1e-9:
        return float(x.mean()), float(z.mean())
    cx = float(np.sum((x + np.roll(x, -1)) * cross)) / (3 * twice)
    cz = float(np.sum((z + np.roll(z, -1)) * cross)) / (3 * twice)
    polygon = np.stack([x, z], axis=1)
    if inside_polygon(np.array([[cx, cz]]), polygon)[0]:
        return cx, cz
    crossings = []
    for i in range(len(x)):
        x1, z1, x2, z2 = x[i], z[i], x[(i + 1) % len(x)], z[(i + 1) % len(x)]
        if (z1 > cz) != (z2 > cz):
            crossings.append(float(x1 + (cz - z1) * (x2 - x1) / (z2 - z1)))
    crossings.sort()
    spans = [(crossings[i], crossings[i + 1]) for i in range(0, len(crossings) - 1, 2)]
    if not spans:
        return float(x.mean()), float(z.mean())
    start, end = max(spans, key=lambda span: span[1] - span[0])
    return (start + end) / 2, cz


def room_marks(boxes):
    marks = []
    for box in boxes:
        corners = box.get("corners") if isinstance(box, dict) else None
        if not isinstance(box, dict) or box.get("kind") != "floor" or not isinstance(corners, list) or len(corners) < 3:
            continue
        try:
            points = np.array(corners, dtype=np.float64)
        except (TypeError, ValueError):
            continue
        if points.ndim != 2 or points.shape[1] != 3 or not np.all(np.isfinite(points)):
            continue
        x, z = points[:, 0], points[:, 2]
        area = abs(float(np.sum(x * np.roll(z, -1) - np.roll(x, -1) * z))) / 2
        if area < ROOM_MARK_MIN_AREA:
            continue
        lower, upper = points.min(axis=0), points.max(axis=0)
        cx, cz = floor_label_point(x, z)
        marks.append({
            "center": [round(cx, 4), round(float(points[:, 1].mean()), 4), round(cz, 4)],
            "area_m2": round(area, 4),
            "width_m": round(float(upper[0] - lower[0]), 4),
            "length_m": round(float(upper[2] - lower[2]), 4),
        })
    return marks


def inside_polygon(points, polygon):
    x, y = points[:, 0], points[:, 1]
    inside = np.zeros(len(points), dtype=bool)
    count = len(polygon)
    for i in range(count):
        x0, y0 = polygon[i]
        x1, y1 = polygon[(i + 1) % count]
        crosses = (y0 > y) != (y1 > y)
        with np.errstate(divide="ignore", invalid="ignore"):
            at = x0 + (y - y0) * (x1 - x0) / (y1 - y0)
        inside ^= crosses & (x < at)
    return inside


def dilate(mask, rings):
    grown = mask.copy()
    for _ in range(rings):
        step = grown.copy()
        step[1:] |= grown[:-1]
        step[:-1] |= grown[1:]
        step[:, 1:] |= grown[:, :-1]
        step[:, :-1] |= grown[:, 1:]
        grown = step
    return grown


def erode(mask, rings):
    return ~dilate(~mask, rings)


def spread_max(values, reach):
    padded = np.pad(values, reach, mode="edge")
    windows = np.lib.stride_tricks.sliding_window_view(padded, 2 * reach + 1)
    return windows.max(axis=1)


def close_tops(top, flags):
    top = top.copy()
    wall = np.nonzero(flags)[0]
    for c in np.nonzero(~flags)[0]:
        left, right = wall[wall < c], wall[wall > c]
        sides = [top[left[-1]]] if len(left) else []
        sides += [top[right[0]]] if len(right) else []
        top[c] = min(sides) if sides else 0
    return top


def upper_tops(t, height, signed, shift, columns):
    near = (signed - shift > GAP) & (signed - shift < UPPER_REACH) & (height > UPPER_MIN)
    found = np.zeros(columns)
    if not near.any():
        return found
    cu = np.clip((t[near] / CELL).astype(int), 0, columns - 1)
    values = height[near]
    for c in range(columns):
        pick = values[np.abs(cu - c) <= TOP_SPREAD_CELLS]
        if len(pick) >= UPPER_POINTS:
            found[c] = np.percentile(pick, UPPER_PERCENTILE)
    return found


def close_profile(top, reach):
    values = np.asarray(top, dtype=np.float64)
    padded = np.pad(values, reach, mode="constant", constant_values=-np.inf)
    windows = np.lib.stride_tricks.sliding_window_view(padded, 2 * reach + 1)
    left = windows[:, :reach + 1].max(axis=1)
    right = windows[:, reach:].max(axis=1)
    return np.maximum(values, np.minimum(left, right)).astype(np.asarray(top).dtype)


def solid_tops(covered, gap):
    tops = np.zeros(len(covered), dtype=int)
    for c, column in enumerate(covered):
        filled = np.nonzero(column)[0]
        if len(filled) == 0:
            continue
        jumps = np.nonzero(np.diff(filled) > gap + 1)[0]
        tops[c] = (filled[jumps[0]] if len(jumps) else filled[-1]) + 1
    return tops


def close_runs(flags, gap, reach):
    flags = flags.copy()
    wall = np.nonzero(flags)[0]
    if len(wall) == 0:
        return flags
    for left, right in zip(wall[:-1], wall[1:]):
        if 1 < right - left <= gap + 1:
            flags[left:right] = True
    if wall[0] <= reach:
        flags[:wall[0]] = True
    if len(flags) - 1 - wall[-1] <= reach:
        flags[wall[-1]:] = True
    return flags


def grid_quads(mask, origin, axis_u, axis_v, step, flip, behind=None):
    rows, cols = np.nonzero(mask)
    if len(rows) == 0:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros(0, dtype=bool)
    corner_keys = np.concatenate([
        np.stack([rows, cols], 1), np.stack([rows + 1, cols], 1),
        np.stack([rows + 1, cols + 1], 1), np.stack([rows, cols + 1], 1)])
    unique, inverse = np.unique(corner_keys, axis=0, return_inverse=True)
    inverse = inverse.reshape(4, -1).T
    vertices = origin + unique[:, 0:1] * step * axis_u + unique[:, 1:2] * step * axis_v
    a, b, c, d = inverse[:, 0], inverse[:, 1], inverse[:, 2], inverse[:, 3]
    faces = np.concatenate([np.stack([a, b, c], 1), np.stack([a, c, d], 1)])
    if flip:
        faces = faces[:, ::-1]
    flags = behind[rows, cols] if behind is not None else np.zeros(len(rows), dtype=bool)
    return vertices, faces, np.concatenate([flags, flags])


def clip_to_cell(polygon, low, high):
    points = [tuple(p) for p in polygon]
    for axis in (0, 1):
        for bound, keep_below in ((low[axis], False), (high[axis], True)):
            result = []
            for i, current in enumerate(points):
                previous = points[i - 1]
                inside_now = current[axis] <= bound if keep_below else current[axis] >= bound
                inside_before = previous[axis] <= bound if keep_below else previous[axis] >= bound
                if inside_now != inside_before:
                    share = (bound - previous[axis]) / (current[axis] - previous[axis])
                    cross = [previous[0] + share * (current[0] - previous[0]), previous[1] + share * (current[1] - previous[1])]
                    cross[axis] = bound
                    result.append(tuple(cross))
                if inside_now:
                    result.append(current)
            points = result
            if not points:
                return []
    return points


def ear_triangles(points):
    points = [p for i, p in enumerate(points) if np.hypot(p[0] - points[i - 1][0], p[1] - points[i - 1][1]) > 1e-9]
    if len(points) < 3:
        return []
    area = sum(points[i - 1][0] * points[i][1] - points[i][0] * points[i - 1][1] for i in range(len(points)))
    if abs(area) < 1e-12:
        return []
    order = list(range(len(points))) if area > 0 else list(range(len(points)))[::-1]
    triangles = []
    guard = 0
    while len(order) > 3 and guard < 200:
        guard += 1
        for k in range(len(order)):
            a, b, c = order[k - 1], order[k], order[(k + 1) % len(order)]
            pa, pb, pc = points[a], points[b], points[c]
            turn = (pb[0] - pa[0]) * (pc[1] - pa[1]) - (pb[1] - pa[1]) * (pc[0] - pa[0])
            if turn <= 1e-14:
                continue
            blocked = False
            for other in order:
                if other in (a, b, c):
                    continue
                q = points[other]
                d1 = (pb[0] - pa[0]) * (q[1] - pa[1]) - (pb[1] - pa[1]) * (q[0] - pa[0])
                d2 = (pc[0] - pb[0]) * (q[1] - pb[1]) - (pc[1] - pb[1]) * (q[0] - pb[0])
                d3 = (pa[0] - pc[0]) * (q[1] - pc[1]) - (pa[1] - pc[1]) * (q[0] - pc[0])
                if d1 > 0 and d2 > 0 and d3 > 0:
                    blocked = True
                    break
            if not blocked:
                triangles.append((pa, pb, pc))
                order.pop(k)
                break
        else:
            break
    if len(order) == 3:
        triangles.append(tuple(points[i] for i in order))
    return triangles


def edge_cells(mask, corner_inside):
    full = corner_inside[:-1, :-1] & corner_inside[1:, :-1] & corner_inside[:-1, 1:] & corner_inside[1:, 1:]
    return mask & ~full


def clipped_floor(cells, outline, low, level):
    found = []
    for i, j in zip(*np.nonzero(cells)):
        cell_low = low + np.array([i, j]) * CELL
        for pa, pb, pc in ear_triangles(clip_to_cell(outline, cell_low, cell_low + CELL)):
            found.append([[pa[0], level, pa[1]], [pb[0], level, pb[1]], [pc[0], level, pc[1]]])
    if not found:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64)
    corners = np.round(np.array(found).reshape(-1, 3), 9)
    vertices, inverse = np.unique(corners, axis=0, return_inverse=True)
    faces = inverse.reshape(-1, 3)
    normal_y = np.cross(vertices[faces[:, 1]] - vertices[faces[:, 0]], vertices[faces[:, 2]] - vertices[faces[:, 0]])[:, 1]
    faces[normal_y < 0] = faces[normal_y < 0][:, ::-1]
    return vertices, faces


def stairs_footprints(boxes):
    found = []
    for box in boxes:
        if box.get("category") != "stairs" or len(box.get("transform", [])) != 16:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        found.append((matrix[:3, 3], matrix[:3, 0], matrix[:3, 2], float(box["dimensions"][0]), float(box["dimensions"][2])))
    return found


def floor_reach(vertices, level, low, size, inside, seen_past, others):
    blocked = np.zeros(size, dtype=bool)
    band = (vertices[:, 1] > level + FLOOR_BLOCK_LOW) & (vertices[:, 1] < level + FLOOR_BLOCK_HIGH)
    cells = np.floor((vertices[band][:, [0, 2]] - low) / CELL).astype(int)
    ok = (cells >= 0).all(axis=1) & (cells < size).all(axis=1)
    blocked[cells[ok, 0], cells[ok, 1]] = True
    i, j = np.mgrid[0:size[0], 0:size[1]]
    centres = low + (np.stack([i, j], -1).reshape(-1, 2) + 0.5) * CELL
    taken = np.zeros(size, dtype=bool)
    for outline in others:
        taken |= inside_polygon(centres, outline).reshape(size)
    open_cells = ~inside & ~blocked & ~taken
    if not open_cells.any():
        return np.zeros(size, dtype=bool)
    points = np.stack([centres[:, 0], np.full(len(centres), level), centres[:, 1]], -1)[open_cells.reshape(-1)]
    through, hit = past_and_hit(seen_past, points)
    seen = np.zeros(size, dtype=bool)
    seen[open_cells] = (hit >= FLOOR_SEEN_MIN) & (through <= hit)
    grown = inside.copy()
    for _ in range(int(round(FLOOR_REACH / CELL))):
        step = dilate(grown, 1) & (grown | seen)
        if (step == grown).all():
            break
        grown = step
    beyond = grown & ~inside
    return beyond | (dilate(beyond, FLOOR_UNDER_WALL_CELLS) & blocked & ~taken & ~inside)


def floor_fill(vertices, floor, boxes=(), backing=False, seen_past=None):
    corners = np.array(floor["corners"], dtype=np.float64)
    level = float(np.median(corners[:, 1]))
    outline = corners[:, [0, 2]]
    margin = FLOOR_REACH if seen_past is not None else 0.0
    low = outline.min(axis=0) - margin
    size = np.ceil((outline.max(axis=0) + margin - low) / CELL).astype(int)
    covered = np.zeros(size, dtype=bool)
    near = np.abs(vertices[:, 1] - level) < GAP
    cells = np.floor((vertices[near][:, [0, 2]] - low) / CELL).astype(int)
    ok = (cells >= 0).all(axis=1) & (cells < size).all(axis=1)
    covered[cells[ok, 0], cells[ok, 1]] = True
    below = vertices[:, 1] < level - BELOW_FLOOR
    drop = np.floor((vertices[below][:, [0, 2]] - low) / CELL).astype(int)
    ok = (drop >= 0).all(axis=1) & (drop < size).all(axis=1)
    covered[drop[ok, 0], drop[ok, 1]] = True
    dropped = np.zeros(size, dtype=bool)
    dropped[drop[ok, 0], drop[ok, 1]] = True
    grown = covered.copy()
    grown[1:] |= covered[:-1]
    grown[:-1] |= covered[1:]
    grown[:, 1:] |= covered[:, :-1]
    grown[:, :-1] |= covered[:, 1:]
    i, j = np.mgrid[0:size[0], 0:size[1]]
    centres = low + (np.stack([i, j], -1).reshape(-1, 2) + 0.5) * CELL
    gi, gj = np.mgrid[0:size[0] + 1, 0:size[1] + 1]
    corner_inside = inside_polygon(low + np.stack([gi, gj], -1).reshape(-1, 2) * CELL, outline).reshape(size[0] + 1, size[1] + 1)
    inside = inside_polygon(centres, outline).reshape(size)
    beyond = np.zeros(size, dtype=bool)
    if seen_past is not None:
        others = [np.array(b["corners"], dtype=np.float64)[:, [0, 2]] for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3 and b is not floor]
        beyond = floor_reach(vertices, level, low, size, inside, seen_past, others)
        inside = inside | beyond
    if backing:
        inside = inside | corner_inside[:-1, :-1] | corner_inside[1:, :-1] | corner_inside[:-1, 1:] | corner_inside[1:, 1:]
        tips = np.clip(np.floor((outline - low) / CELL).astype(int), 0, size - 1)
        inside[tips[:, 0], tips[:, 1]] = True
    mask = (inside if backing else dilate(inside & ~grown, OVERLAP_CELLS) & inside) & ~dilate(dropped, 1)
    flat = centres.reshape(size[0], size[1], 2)
    points = np.stack([flat[..., 0], np.full(size, level), flat[..., 1]], -1)
    for centre, x_axis, z_axis, width, depth in stairs_footprints(boxes):
        rel = points - centre
        within = (np.abs(rel @ x_axis) <= width / 2 + STAIRS_MARGIN) & (np.abs(rel @ z_axis) <= depth / 2 + STAIRS_MARGIN)
        mask &= ~within
    origin = np.array([low[0], level - (BACKING if backing else BEHIND), low[1]])
    if not backing:
        return grid_quads(mask, origin, np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), CELL, flip=True), int(mask.sum())
    edge = edge_cells(mask, corner_inside) & ~dilate(beyond, 1)
    gv, gf, gb = grid_quads(mask & ~edge, origin, np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), CELL, flip=True, behind=erode(covered, 1))
    cv, cf = clipped_floor(edge, outline, low, origin[1])
    vertices_all = np.round(np.concatenate([gv, cv]), 9)
    welded, inverse = np.unique(vertices_all, axis=0, return_inverse=True)
    inverse = inverse.reshape(-1)
    faces_all = inverse[np.concatenate([gf, cf + len(gv)])]
    return (welded, faces_all, np.concatenate([gb, np.zeros(len(cf), dtype=bool)])), int(mask.sum())


def ceiling_fill(vertices, floor, boxes, seen_past):
    empty = (np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros(0, dtype=bool)), 0
    corners = np.array(floor["corners"], dtype=np.float64)
    level = float(np.median(corners[:, 1]))
    outline = corners[:, [0, 2]]
    high = vertices[vertices[:, 1] > level + WALL_MIN_HEIGHT]
    height = ceiling_line.ceiling_field(high)
    if height is None:
        return empty
    margin = FLOOR_UNDER_WALL_CELLS * CELL
    low = outline.min(axis=0) - margin
    size = np.ceil((outline.max(axis=0) + margin - low) / CELL).astype(int)
    i, j = np.mgrid[0:size[0], 0:size[1]]
    centres = low + (np.stack([i, j], -1).reshape(-1, 2) + 0.5) * CELL
    inside = inside_polygon(centres, outline).reshape(size)
    taken = np.zeros(size, dtype=bool)
    for b in boxes:
        if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3 and b is not floor:
            taken |= inside_polygon(centres, np.array(b["corners"], dtype=np.float64)[:, [0, 2]]).reshape(size)
    area = dilate(inside, FLOOR_UNDER_WALL_CELLS) & (inside | ~taken)
    top = height(centres[:, 0], centres[:, 1]).reshape(size)
    covered = np.zeros(size, dtype=bool)
    on_top = np.abs(high[:, 1] - height(high[:, 0], high[:, 2])) < CEILING_GAP
    cells = np.floor((high[on_top][:, [0, 2]] - low) / CELL).astype(int)
    ok = (cells >= 0).all(axis=1) & (cells < size).all(axis=1)
    covered[cells[ok, 0], cells[ok, 1]] = True
    candidate = area & ~np.isnan(top) & ~erode(covered, 1)
    if not candidate.any():
        return empty
    ci, cj = np.nonzero(candidate)
    flat = centres.reshape(size[0], size[1], 2)[ci, cj]
    through, hit = past_and_hit(seen_past, np.stack([flat[:, 0], top[ci, cj], flat[:, 1]], -1))
    solid = (hit >= SEEN_PAST_MIN) & (through <= hit)
    mask = np.zeros(size, dtype=bool)
    mask[ci[solid], cj[solid]] = True
    if not mask.any():
        return empty
    gv, gf, gb = grid_quads(mask, np.array([low[0], 0.0, low[1]]), np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), CELL, flip=False, behind=covered)
    lift = height(gv[:, 0], gv[:, 2])
    gv[:, 1] = np.where(np.isnan(lift), float(np.median(top[mask])), lift) + BACKING
    return (gv, gf, gb), int(mask.sum())


def openings(boxes):
    found = []
    for box in boxes:
        if box.get("kind") not in ("door", "window") or len(box.get("transform", [])) != 16:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        found.append((matrix[:3, 3], matrix[:3, 0], float(box["dimensions"][0]), float(box["dimensions"][1])))
    return found


def wall_fill(vertices, floor, boxes, backing=False, seen_past=None):
    corners = np.array(floor["corners"], dtype=np.float64)
    level = float(np.median(corners[:, 1]))
    outline = corners[:, [0, 2]]
    area = 0.5 * np.sum(outline[:, 0] * np.roll(outline[:, 1], -1) - np.roll(outline[:, 0], -1) * outline[:, 1])
    holes = openings(boxes)
    all_vertices, all_faces, all_behind, filled, walls, occluded, notched, closed_door = [], [], [], 0, 0, 0, 0, 0
    offset = 0
    for k in range(len(outline)):
        a, b = outline[k], outline[(k + 1) % len(outline)]
        along = b - a
        length = float(np.linalg.norm(along))
        if length < 2 * CELL:
            continue
        direction = along / length
        inward = np.array([-direction[1], direction[0]]) * (1 if area > 0 else -1)
        flat = vertices[:, [0, 2]] - a
        t = flat @ direction
        signed = flat @ inward
        near = (t >= 0) & (t <= length) & (np.abs(signed) < PLANE_REACH) & (vertices[:, 1] > level + 0.1)
        if near.sum() < WALL_MIN_VERTICES:
            continue
        shift = float(np.median(signed[near]))
        height = float(np.clip(np.percentile(vertices[near, 1] - level, 98), WALL_MIN_HEIGHT, WALL_MAX_HEIGHT))
        on_plane = (t >= 0) & (t <= length) & (np.abs(signed - shift) < GAP)
        columns = int(np.ceil(length / CELL))
        rows = int(np.ceil(height / CELL))
        covered = np.zeros((columns, rows), dtype=bool)
        cu = np.clip((t[on_plane] / CELL).astype(int), 0, columns - 1)
        cv = np.clip(((vertices[on_plane, 1] - level) / CELL).astype(int), 0, rows - 1)
        covered[cu, cv] = True
        behind = None
        if backing:
            solid = spread_max(solid_tops(covered, RUN_GAP_CELLS), TOP_SPREAD_CELLS)
            upper = np.ceil(upper_tops(t, vertices[:, 1] - level, signed, shift, columns) / CELL).astype(int)
            upper = np.where(upper - solid <= UPPER_JUMP / CELL, upper, 0)
            top = np.minimum(np.maximum(solid, upper), rows)
            share = covered.sum(axis=1) / np.maximum(top, 1)
            wall_column = (share >= COLUMN_SHARE) & (top * CELL >= TOP_MIN)
            closed = close_runs(wall_column, COLUMN_GAP_CELLS, END_REACH_CELLS)
            top = close_tops(np.where(wall_column, top, 0), wall_column) if wall_column.any() else top
            wall_column = closed
            mask = wall_column[:, None] & (np.arange(rows)[None, :] < top[:, None])
            notch_top = np.minimum(close_profile(np.where(wall_column, top, 0), TOP_CLOSE_CELLS), rows)
            notches = wall_column[:, None] & (np.arange(rows)[None, :] < notch_top[:, None]) & ~mask
            if seen_past is not None and notches.any():
                nu, nv = np.nonzero(notches)
                base_plane = np.array([a[0], level, a[1]]) + shift * np.array([inward[0], 0, inward[1]])
                points = base_plane + ((nu + 0.5) * CELL)[:, None] * np.array([direction[0], 0, direction[1]]) + ((nv + 0.5) * CELL)[:, None] * np.array([0, 1.0, 0])
                notches[nu[seen_open(seen_past, points)], nv[seen_open(seen_past, points)]] = False
            notched += int(notches.sum())
            mask |= notches
            behind = erode(covered, 1)
            if seen_past is not None and wall_column.any():
                reach = close_tops(np.where(wall_column, top, 0), wall_column)
                extra = (np.arange(rows)[None, :] < reach[:, None]) & ~mask
                if extra.any():
                    cu, cv = np.nonzero(extra)
                    base_plane = np.array([a[0], level, a[1]]) + shift * np.array([inward[0], 0, inward[1]])
                    points = base_plane + ((cu + 0.5) * CELL)[:, None] * np.array([direction[0], 0, direction[1]]) + ((cv + 0.5) * CELL)[:, None] * np.array([0, 1.0, 0])
                    hidden = past_and_hit(seen_past, points)[0] < SEEN_PAST_MIN
                    mask[cu[hidden], cv[hidden]] = True
                    behind[cu[hidden], cv[hidden]] = True
                    occluded += int(hidden.sum())
        else:
            wall_column = covered.mean(axis=1) >= COLUMN_SHARE
            mask = dilate(wall_column[:, None] & ~covered, OVERLAP_CELLS) & wall_column[:, None]
        base3 = np.array([a[0], level, a[1]]) + (shift - (BACKING if backing else BEHIND)) * np.array([inward[0], 0, inward[1]])
        axis_u = np.array([direction[0], 0, direction[1]])
        axis_v = np.array([0, 1.0, 0])
        normal3 = np.array([inward[0], 0, inward[1]])
        for centre, x_axis, width, tall in holes:
            if abs((centre - base3) @ normal3) > OPENING_REACH:
                continue
            s = (centre - base3) @ axis_u
            h = centre[1] - level
            half_w = 0.5 * width * max(abs(x_axis @ axis_u), 1e-3)
            u0, u1 = int(max(0, (s - half_w) // CELL)), int(min(columns, np.ceil((s + half_w) / CELL)))
            v0, v1 = int(max(0, (h - tall / 2) // CELL)), int(min(rows, np.ceil((h + tall / 2) / CELL)))
            if not backing or seen_past is None:
                mask[u0:u1, v0:v1] = False
                continue
            hole = np.zeros_like(mask)
            hole[u0:u1, v0:v1] = mask[u0:u1, v0:v1]
            hu, hv = np.nonzero(hole)
            if len(hu) == 0:
                continue
            points = base3 + (BACKING if backing else BEHIND) * normal3 + ((hu + 0.5) * CELL)[:, None] * axis_u + ((hv + 0.5) * CELL)[:, None] * axis_v
            through, hit = past_and_hit(seen_past, points)
            solid = (hit >= SEEN_PAST_MIN) & ~seen_open(seen_past, points)
            mask[hu[~solid], hv[~solid]] = False
            closed_door += int(solid.sum())
        if not mask.any():
            continue
        walls += 1
        filled += int(mask.sum())
        (wv, wf, wb) = grid_quads(mask, base3, axis_u, axis_v, CELL, flip=False, behind=behind)
        test = np.cross(wv[wf[0, 1]] - wv[wf[0, 0]], wv[wf[0, 2]] - wv[wf[0, 0]])
        if test @ normal3 < 0:
            wf = wf[:, ::-1]
        all_vertices.append(wv)
        all_faces.append(wf + offset)
        all_behind.append(wb)
        offset += len(wv)
    if not all_vertices:
        return (np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros(0, dtype=bool)), 0, 0, occluded, notched, closed_door
    return (np.concatenate(all_vertices), np.concatenate(all_faces), np.concatenate(all_behind)), filled, walls, occluded, notched, closed_door


def past_and_hit(seen_past, points):
    counts = np.asarray(seen_past(points))
    if counts.ndim == 1:
        return counts, np.zeros_like(counts)
    return counts[:, 0], counts[:, 1]


def seen_open(seen_past, points):
    through, hit = past_and_hit(seen_past, points)
    return (through >= SEEN_PAST_MIN) & (through > hit)


def segment_distance(point, outline):
    best = np.inf
    for k in range(len(outline)):
        a, b = outline[k], outline[(k + 1) % len(outline)]
        along = b - a
        share = np.clip((point - a) @ along / max(along @ along, 1e-12), 0, 1)
        best = min(best, float(np.linalg.norm(point - (a + share * along))))
    return best


def top_fill(vertices, centre, ax, ay, az, width, height, depth, seen_past):
    top = centre + ay * height / 2
    columns, rows = int(np.ceil(width / CELL)), int(np.ceil(depth / CELL))
    if columns < 2 or rows < 2:
        return None
    rel = vertices - top
    near = (np.abs(rel @ ay) < TOP_REACH) & (np.abs(rel @ ax) < width / 2) & (np.abs(rel @ az) < depth / 2)
    covered = np.zeros((columns, rows), dtype=bool)
    covered[np.clip(((rel[near] @ ax + width / 2) / CELL).astype(int), 0, columns - 1), np.clip(((rel[near] @ az + depth / 2) / CELL).astype(int), 0, rows - 1)] = True
    if not covered.any():
        return None
    top = top + ay * float(np.median(rel[near] @ ay))
    corner = top - ax * width / 2 - az * depth / 2
    cu, cv = np.mgrid[0:columns, 0:rows]
    points = corner + ((cu.reshape(-1) + 0.5) * CELL)[:, None] * ax + ((cv.reshape(-1) + 0.5) * CELL)[:, None] * az
    open_cells = (past_and_hit(seen_past, points)[0] >= SEEN_PAST_MIN).reshape(columns, rows) & ~covered
    region = covered.copy()
    for _ in range(TOP_GROW_ROUNDS):
        grown = dilate(region, 1) & ~open_cells
        if (grown == region).all():
            break
        region = grown
    mask = dilate(region & ~covered, 1) & region
    return grid_quads(mask, corner - ay * TOP_BELOW, ax, az, CELL, flip=False)[:2], ay, int(mask.sum())


def object_fill(vertices, boxes, outlines, seen_past):
    all_vertices, all_faces, all_behind, offset, cells = [], [], [], 0, 0
    for box in boxes:
        if box.get("category") not in TOP_OBJECTS or len(box.get("transform", [])) != 16 or len(box.get("dimensions", [])) != 3:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        centre, ax, ay, az = matrix[:3, 3], matrix[:3, 0], matrix[:3, 1], matrix[:3, 2]
        width, height, depth = (float(x) for x in box["dimensions"])
        if box.get("category") in TOP_OBJECTS:
            found = top_fill(vertices, centre, ax, ay, az, width, height, depth, seen_past)
            if found is not None:
                (tv, tf), up, count = found
                if len(tf):
                    test = np.cross(tv[tf[0, 1]] - tv[tf[0, 0]], tv[tf[0, 2]] - tv[tf[0, 0]])
                    if test @ up < 0:
                        tf = tf[:, ::-1]
                    all_vertices.append(tv)
                    all_faces.append(tf + offset)
                    all_behind.append(np.zeros(len(tf), dtype=bool))
                    offset += len(tv)
                    cells += count
        if box.get("category") not in SOLID_OBJECTS:
            continue
        for normal, half, span_axis, span in ((az, depth / 2, ax, width), (-az, depth / 2, ax, width), (ax, width / 2, az, depth), (-ax, width / 2, az, depth)):
            face_centre = centre + normal * half
            if any(segment_distance(face_centre[[0, 2]], outline) < WALL_SKIP for outline in outlines):
                continue
            columns, rows = int(np.ceil(span / CELL)), int(np.ceil(height / CELL))
            if columns < 2 or rows < 2:
                continue
            corner = face_centre - span_axis * span / 2 - ay * height / 2
            cu, cv = np.mgrid[0:columns, 0:rows]
            cu, cv = cu.reshape(-1), cv.reshape(-1)
            points = corner + ((cu + 0.5) * CELL)[:, None] * span_axis + ((cv + 0.5) * CELL)[:, None] * ay
            mask = np.zeros((columns, rows), dtype=bool)
            mask[cu, cv] = past_and_hit(seen_past, points)[0] < SEEN_PAST_MIN
            if not mask.any():
                continue
            fv, ff, _ = grid_quads(mask, corner - normal * BACKING, span_axis, ay, CELL, flip=False)
            test = np.cross(fv[ff[0, 1]] - fv[ff[0, 0]], fv[ff[0, 2]] - fv[ff[0, 0]])
            if test @ normal < 0:
                ff = ff[:, ::-1]
            all_vertices.append(fv)
            all_faces.append(ff + offset)
            all_behind.append(np.ones(len(ff), dtype=bool))
            offset += len(fv)
            cells += int(mask.sum())
    if not all_vertices:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros(0, dtype=bool), 0
    return np.concatenate(all_vertices), np.concatenate(all_faces), np.concatenate(all_behind), cells


def plane_fill(vertices, boxes, backing=False, seen_past=None):
    floors = [b for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    parts_vertices, parts_faces, parts_classes, parts_behind = [], [], [], []
    report = {"floor_cells_filled": 0, "wall_cells_filled": 0, "walls_filled": 0, "wall_cells_behind_furniture": 0, "wall_top_notch_cells_filled": 0, "door_cells_backed_where_seen_solid": 0}
    offset = 0
    for floor in floors:
        (fv, ff, fb), count = floor_fill(vertices, floor, boxes, backing, seen_past)
        report["floor_cells_filled"] += count
        (wv, wf, wb), wall_count, walls, occluded, notched, closed_door = wall_fill(vertices, floor, boxes, backing, seen_past)
        report["wall_cells_behind_furniture"] += occluded
        report["wall_top_notch_cells_filled"] += notched
        report["door_cells_backed_where_seen_solid"] += closed_door
        report["wall_cells_filled"] += wall_count
        report["walls_filled"] += walls
        parts = [(fv, ff, fb, FLOOR_CLASS), (wv, wf, wb, WALL_CLASS)]
        if backing and seen_past is not None:
            (cv, cf, cb), ceiling_count = ceiling_fill(vertices, floor, boxes, seen_past)
            report["ceiling_cells_filled"] = report.get("ceiling_cells_filled", 0) + ceiling_count
            parts.append((cv, cf, cb, CEILING_CLASS))
        for v, f, b, c in parts:
            if len(f) == 0:
                continue
            parts_vertices.append(v)
            parts_faces.append(f + offset)
            parts_classes.append(np.full(len(f), c, dtype=np.uint8))
            parts_behind.append(b)
            offset += len(v)
    if backing and seen_past is not None:
        ov, of, ob, report["object_side_cells_filled"] = object_fill(vertices, boxes, [np.array(f["corners"], dtype=np.float64)[:, [0, 2]] for f in floors], seen_past)
        if len(of):
            parts_vertices.append(ov)
            parts_faces.append(of + offset)
            parts_classes.append(np.full(len(of), OBJECT_CLASS, dtype=np.uint8))
            parts_behind.append(ob)
            offset += len(ov)
    if not parts_vertices:
        return np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64), np.zeros(0, dtype=np.uint8), report, np.zeros(0, dtype=bool)
    behind = np.concatenate(parts_behind)
    report["fill_faces_behind_mesh"] = int(behind.sum())
    return np.concatenate(parts_vertices), np.concatenate(parts_faces), np.concatenate(parts_classes), report, behind
