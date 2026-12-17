import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components, dijkstra
from scipy.spatial import cKDTree

import plane_fill

CEILING_CLASS = 3
HIDDEN_CLASSES = (3,)
BELOW_FLOOR = 0.1
STAIRS_REACH = 0.3
VERTICAL_NY = 0.3
DOWN_NY = -0.5
DOWN_MIN_HEIGHT = 1.5
SMOOTH_ROUNDS = 4
TEETH_ROUNDS = 3
TEETH_MIN_HEIGHT = 1.2
HOLE_MAX_EDGES = 80
HOLE_MAX_SIZE = 0.6
HOLE_MAX_BEND = 0.12
EDGE_ROUNDS = 6
EDGE_MAX_MOVE = 0.03
EDGE_STEP = 0.5
COLOUR_NEIGHBOURS = 8
NORMAL_WEIGHT = 0.15
FLAT_NY = 0.8
SNAP_REACH = 0.03
SNAP_SEARCH = 0.06
SNAP_MARGIN = 0.05
SNAP_MIN_POINTS = 30
FLAT_SEAM_WEIGHT = 3.0
FURNITURE = ("table", "chair", "sofa", "bed", "storage", "television", "refrigerator", "oven", "stove", "dishwasher", "washerDryer", "sink", "bathtub", "toilet", "fireplace")
FURNITURE_MARGIN = 0.1
STRUCTURE_REACH = 0.06
STRUCTURE_FACING = 0.85
PIECE_MIN_AREA = 0.3
SPUR_ROUNDS = 6
OUTWARD_REACH = 0.35
OPEN_ROUNDS = 3
FRINGE_ERODE = 10
FRINGE_GROW = 10
FRINGE_RADIUS = 0.25
FRINGE_MIN_HEIGHT = 1.0
OPEN_REACH = 0.6
CUT_ROUNDS = 90
CUT_LAMBDA = 0.5
CUT_MU = -0.53
CUT_MAX_MOVE = 0.4
CUT_MIN_HEIGHT = 0.5
OUTWARD_FACING = 0.5
WALL_CLASS = 1
SPUR_MIN_NEIGHBOURS = 2


def floor_level(boxes):
    levels = [float(np.median(np.array(b["corners"], dtype=np.float64)[:, 1])) for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    return min(levels) if levels else None


def in_stairs(points, boxes, reach=STAIRS_REACH):
    inside = np.zeros(len(points), dtype=bool)
    for centre, x_axis, z_axis, width, depth in plane_fill.stairs_footprints(boxes):
        rel = points - centre
        inside |= (np.abs(rel @ x_axis) <= width / 2 + reach) & (np.abs(rel @ z_axis) <= depth / 2 + reach)
    return inside


def below_floor_keep(vertices, faces, boxes):
    level = floor_level(boxes)
    if level is None:
        return np.ones(len(faces), dtype=bool)
    centroids = vertices[faces].mean(axis=1)
    low = centroids[:, 1] < level - BELOW_FLOOR
    keep = ~low
    keep[low] = in_stairs(centroids[low], boxes)
    return keep


def face_normals(vertices, faces):
    corners = vertices[faces]
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    return cross / np.maximum(np.linalg.norm(cross, axis=1), 1e-12)[:, None]


def point_in_polygon(points, polygon):
    x, z = points[:, 0], points[:, 1]
    inside = np.zeros(len(points), dtype=bool)
    count = len(polygon)
    for i in range(count):
        ax, az = polygon[i]
        bx, bz = polygon[(i + 1) % count]
        crosses = (az > z) != (bz > z)
        with np.errstate(divide="ignore", invalid="ignore"):
            at = (bx - ax) * (z - az) / (bz - az) + ax
        inside ^= crosses & (x < at)
    return inside


def outward_wall_faces(vertices, faces, classes, boxes, reach=OUTWARD_REACH, facing=OUTWARD_FACING):
    result = np.zeros(len(faces), dtype=bool)
    polygons = []
    for box in boxes:
        corners = box.get("corners") or []
        if box.get("kind") == "floor" and len(corners) >= 3:
            polygons.append(np.array(corners, dtype=np.float64)[:, [0, 2]])
    if not polygons or len(faces) == 0:
        return result
    normals = face_normals(vertices, faces)
    centres = vertices[faces].mean(axis=1)
    candidate = (classes == WALL_CLASS) & (np.abs(normals[:, 1]) < VERTICAL_NY)
    if not candidate.any():
        return result
    points = centres[candidate][:, [0, 2]]
    flat = normals[candidate][:, [0, 2]]
    length = np.maximum(np.linalg.norm(flat, axis=1), 1e-9)
    flat = flat / length[:, None]
    best = np.full(len(points), np.inf)
    outward = np.zeros(len(points), dtype=bool)
    for polygon in polygons:
        count = len(polygon)
        for i in range(count):
            a, b = polygon[i], polygon[(i + 1) % count]
            edge = b - a
            size = float(np.linalg.norm(edge))
            if size < 1e-6:
                continue
            tangent = edge / size
            normal = np.array([-tangent[1], tangent[0]])
            middle = (a + b) / 2
            if not point_in_polygon((middle + normal * 0.05)[None, :], polygon)[0]:
                normal = -normal
            along = np.clip((points - a) @ tangent, 0, size)
            nearest = a + np.outer(along, tangent)
            distance = np.linalg.norm(points - nearest, axis=1)
            closer = distance < best
            best[closer] = distance[closer]
            outward[closer] = (flat[closer] @ normal) < -facing
    result[np.nonzero(candidate)[0]] = (best < reach) & outward
    return result


def piece_area_keep(vertices, faces, src, dst, minimum=PIECE_MIN_AREA):
    count = len(faces)
    if count == 0:
        return np.ones(0, dtype=bool)
    graph = coo_matrix((np.ones(len(src)), (src, dst)), shape=(count, count))
    _, label = connected_components(graph, directed=False)
    corners = vertices[faces]
    area = 0.5 * np.linalg.norm(np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1)
    total = np.bincount(label, weights=area)
    return total[label] >= minimum


def cut_off_pieces(faces, dropped, src, dst, anchors):
    count = len(faces)
    if count == 0 or not dropped.any() or len(anchors) == 0:
        return np.zeros(count, dtype=bool)
    live = dropped[src] & dropped[dst]
    graph = coo_matrix((np.ones(int(live.sum())), (src[live], dst[live])), shape=(count, count))
    _, label = connected_components(graph, directed=False)
    touching = dropped & np.isin(faces, anchors).any(axis=1)
    held = np.zeros(int(label.max()) + 1, dtype=bool)
    held[label[touching]] = True
    return dropped & held[label]


def spur_keep(count, src, dst, rounds=SPUR_ROUNDS, minimum=SPUR_MIN_NEIGHBOURS):
    keep = np.ones(count, dtype=bool)
    for _ in range(rounds):
        live = keep[src] & keep[dst]
        neighbours = np.bincount(src[live], minlength=count)
        thin = keep & (neighbours < minimum)
        if not thin.any():
            break
        keep &= ~thin
    return keep


def opening_keep(count, src, dst, rounds=OPEN_ROUNDS, grow=None, protect=None):
    grow = rounds if grow is None else grow
    live = np.ones(count, dtype=bool)
    for _ in range(rounds):
        both = live[src] & live[dst]
        neighbours = np.bincount(src[both], minlength=count)
        live &= (neighbours >= 3) | (protect if protect is not None else False)
    grown = live.copy()
    for _ in range(grow):
        grown |= np.bincount(src[grown[dst]], minlength=count) > 0
    if protect is not None:
        grown |= protect
    return grown


def opening_by_distance(centres, src, dst, radius=FRINGE_RADIUS, protect=None):
    count = len(centres)
    if count == 0:
        return np.ones(0, dtype=bool)
    weight = np.linalg.norm(centres[src] - centres[dst], axis=1) + 1e-9
    graph = coo_matrix((weight, (src, dst)), shape=(count, count)).tocsr()
    neighbours = np.bincount(src, minlength=count)
    edge = np.nonzero(neighbours < 3)[0]
    if len(edge) == 0:
        return np.ones(count, dtype=bool)
    inside = dijkstra(graph, directed=False, indices=edge, min_only=True, limit=radius * 1.5)
    inside = np.where(np.isfinite(inside), inside, np.inf)
    core = inside >= radius
    if protect is not None:
        core |= protect
    if not core.any():
        return protect.copy() if protect is not None else np.zeros(count, dtype=bool)
    reach = dijkstra(graph, directed=False, indices=np.nonzero(core)[0], min_only=True, limit=radius * 1.5)
    keep = np.isfinite(reach) & (reach <= radius * 1.05)
    keep |= core
    if protect is not None:
        keep |= protect
    return keep


def near_points(centres, points, reach=OPEN_REACH):
    if len(points) == 0 or len(centres) == 0:
        return np.zeros(len(centres), dtype=bool)
    distance, _ = cKDTree(points).query(centres, distance_upper_bound=reach)
    return np.isfinite(distance)


def smooth_cut(vertices, faces, movable, rounds=CUT_ROUNDS, lam=CUT_LAMBDA, mu=CUT_MU, max_move=CUT_MAX_MOVE):
    edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    unique, counts = np.unique(np.sort(edges, axis=1), axis=0, return_counts=True)
    border = unique[counts == 1]
    if len(border) == 0:
        return vertices, {"cut_points_smoothed": 0, "cut_max_move": 0.0, "cut_mean_move": 0.0}
    degree = np.bincount(border.reshape(-1), minlength=len(vertices))
    moving_flag = (degree >= 2) & movable
    usable = border[moving_flag[border[:, 0]] | moving_flag[border[:, 1]]]
    moving = np.nonzero(moving_flag)[0]
    if len(moving) == 0 or len(usable) == 0:
        return vertices, {"cut_points_smoothed": 0, "cut_max_move": 0.0, "cut_mean_move": 0.0}
    smoothed = vertices.copy()
    for step in range(rounds * 2):
        factor = lam if step % 2 == 0 else mu
        total = np.zeros_like(smoothed)
        np.add.at(total, usable[:, 0], smoothed[usable[:, 1]])
        np.add.at(total, usable[:, 1], smoothed[usable[:, 0]])
        count = np.zeros(len(vertices))
        np.add.at(count, usable[:, 0], 1)
        np.add.at(count, usable[:, 1], 1)
        target = total[moving] / np.maximum(count[moving], 1)[:, None]
        smoothed[moving] += factor * (target - smoothed[moving])
        offset = smoothed[moving] - vertices[moving]
        length = np.linalg.norm(offset, axis=1, keepdims=True)
        smoothed[moving] = vertices[moving] + offset * np.minimum(1.0, max_move / np.maximum(length, 1e-12))
    moved = np.linalg.norm(smoothed[moving] - vertices[moving], axis=1)
    return smoothed, {"cut_points_smoothed": int(len(moving)), "cut_max_move": round(float(moved.max()), 3), "cut_mean_move": round(float(moved.mean()), 3)}


def neighbour_votes(flags, src, dst, count):
    votes = np.bincount(src, weights=flags[dst].astype(np.float64), minlength=count)
    total = np.bincount(src, minlength=count)
    return votes, total


def hidden_faces(vertices, faces, classes, src, dst, level):
    normals = face_normals(vertices, faces)
    centre_y = vertices[faces][:, :, 1].mean(axis=1)
    height = centre_y - (level if level is not None else float(np.percentile(centre_y, 2)))
    hidden = np.isin(classes, HIDDEN_CLASSES)
    hidden &= np.abs(normals[:, 1]) >= VERTICAL_NY
    hidden |= (normals[:, 1] < DOWN_NY) & (height > DOWN_MIN_HEIGHT)
    for _ in range(SMOOTH_ROUNDS):
        votes, total = neighbour_votes(hidden, src, dst, len(faces))
        flip_on = ~hidden & (total >= 2) & (votes * 2 > total)
        flip_off = hidden & (total >= 2) & ((total - votes) * 2 > total)
        if not flip_on.any() and not flip_off.any():
            break
        hidden = (hidden | flip_on) & ~flip_off
    for _ in range(TEETH_ROUNDS):
        visible = ~hidden
        shown_neighbours = np.bincount(src, weights=visible[dst].astype(np.float64), minlength=len(faces))
        teeth = visible & (shown_neighbours <= 1) & (height > TEETH_MIN_HEIGHT)
        if not teeth.any():
            break
        hidden |= teeth
    return hidden


def boundary_loops(faces):
    edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    owner = np.tile(np.arange(len(faces)), 3)
    key = np.sort(edges, axis=1)
    _, inverse, counts = np.unique(key, axis=0, return_inverse=True, return_counts=True)
    single = counts[inverse.reshape(-1)] == 1
    hole_edges = edges[single][:, ::-1]
    hole_owner = owner[single]
    out = {}
    clash = set()
    for (a, b), face in zip(hole_edges.tolist(), hole_owner.tolist()):
        if a in out:
            clash.add(a)
        out[a] = (b, face)
    loops = []
    seen = set()
    for start in list(out):
        if start in seen or start in clash:
            continue
        loop, owners, node, ok = [], [], start, True
        while True:
            if node in seen or node in clash or node not in out:
                ok = False
                break
            seen.add(node)
            loop.append(node)
            node, face = out[node]
            owners.append(face)
            if node == start:
                break
            if len(loop) > HOLE_MAX_EDGES:
                ok = False
                break
        if ok and len(loop) >= 3:
            loops.append((loop, owners))
    return loops


def fill_holes(vertices, faces, classes):
    new_vertices, new_faces, new_classes = [], [], []
    base = len(vertices)
    for loop, owners in boundary_loops(faces):
        points = vertices[loop]
        if np.ptp(points, axis=0).max() > HOLE_MAX_SIZE:
            continue
        centre = points.mean(axis=0)
        around = np.cross(points - centre, np.roll(points, -1, axis=0) - centre).sum(axis=0)
        if around @ face_normals(vertices, faces[owners]).sum(axis=0) <= 0:
            continue
        _, _, axes = np.linalg.svd(points - centre)
        if np.abs((points - centre) @ axes[2]).max() > HOLE_MAX_BEND:
            continue
        index = base + len(new_vertices)
        new_vertices.append(centre)
        owner_class = int(np.bincount(classes[owners]).argmax())
        for i in range(len(loop)):
            new_faces.append((loop[i], loop[(i + 1) % len(loop)], index))
            new_classes.append(owner_class)
    if not new_faces:
        return vertices, faces, classes, 0
    return (np.concatenate([vertices, np.array(new_vertices)]),
            np.concatenate([faces, np.array(new_faces, dtype=faces.dtype)]),
            np.concatenate([classes, np.array(new_classes, dtype=classes.dtype)]),
            len(new_vertices))


def smooth_edges(vertices, faces, movable=None, rounds=EDGE_ROUNDS, step=EDGE_STEP, max_move=EDGE_MAX_MOVE):
    edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    key = np.sort(edges, axis=1)
    unique, counts = np.unique(key, axis=0, return_counts=True)
    border = unique[counts == 1]
    if len(border) == 0:
        return vertices, 0
    ends = border.reshape(-1)
    degree = np.bincount(ends, minlength=len(vertices))
    simple = degree == 2
    if movable is not None:
        simple &= movable
    usable = border[simple[border[:, 0]] | simple[border[:, 1]]]
    moving = np.nonzero(simple)[0]
    if len(moving) == 0:
        return vertices, 0
    smoothed = vertices.copy()
    for _ in range(rounds):
        total = np.zeros_like(smoothed)
        np.add.at(total, usable[:, 0], smoothed[usable[:, 1]])
        np.add.at(total, usable[:, 1], smoothed[usable[:, 0]])
        target = total[moving] / 2.0
        smoothed[moving] += step * (target - smoothed[moving])
        offset = smoothed[moving] - vertices[moving]
        length = np.linalg.norm(offset, axis=1, keepdims=True)
        smoothed[moving] = vertices[moving] + offset * np.minimum(1.0, max_move / np.maximum(length, 1e-12))
    return smoothed, int(len(moving))


def corner_colours(corners, normals, known_centroids, known_normals, known_colours, k=COLOUR_NEIGHBOURS):
    if len(known_centroids) == 0:
        return np.full((len(corners), 3, 3), 0.6)
    k = min(k, len(known_centroids))
    tree = cKDTree(np.hstack([known_centroids, known_normals * NORMAL_WEIGHT]))
    queries = np.hstack([corners.reshape(-1, 3), np.repeat(normals, 3, axis=0) * NORMAL_WEIGHT])
    distance, index = tree.query(queries, k=k)
    if k == 1:
        distance, index = distance[:, None], index[:, None]
    weights = 1.0 / np.maximum(distance, 0.01) ** 2
    weights /= weights.sum(axis=1, keepdims=True)
    colours = (known_colours[index] * weights[:, :, None]).sum(axis=1)
    return colours.reshape(-1, 3, 3)


def flat_vertices(vertices, faces):
    normals = face_normals(vertices, faces)
    lowest = np.full(len(vertices), np.inf)
    for k in range(3):
        np.minimum.at(lowest, faces[:, k], normals[:, 1])
    return lowest > FLAT_NY


def flat_planes(vertices, flat, boxes):
    planes = []
    floors = [b for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    for floor in floors:
        corners = np.array(floor["corners"], dtype=np.float64)
        level = float(np.median(corners[:, 1]))
        outline = corners[:, [0, 2]]
        inside = plane_fill.inside_polygon(vertices[:, [0, 2]], outline) & ~in_stairs(vertices, boxes, 0.1)
        planes.append((level, inside))
    for box in boxes:
        if box.get("category") not in plane_fill.TOP_OBJECTS or len(box.get("transform", [])) != 16 or len(box.get("dimensions", [])) != 3:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        centre, ax, ay, az = matrix[:3, 3], matrix[:3, 0], matrix[:3, 1], matrix[:3, 2]
        width, height, depth = (float(x) for x in box["dimensions"])
        rel = vertices - centre
        inside = (np.abs(rel @ ax) <= width / 2 + SNAP_MARGIN) & (np.abs(rel @ az) <= depth / 2 + SNAP_MARGIN)
        planes.append((float(centre[1] + height / 2), inside))
    found = []
    for guess, inside in planes:
        near = flat & inside & (np.abs(vertices[:, 1] - guess) < SNAP_SEARCH)
        if near.sum() < SNAP_MIN_POINTS:
            continue
        found.append((float(np.median(vertices[near, 1])), inside))
    return found


def covered_wall_faces(vertices, faces, classes, fill_vertices, fill_faces, fill_classes, fill_behind, reach=STRUCTURE_REACH, facing=STRUCTURE_FACING):
    mesh_walls = np.nonzero(classes == plane_fill.WALL_CLASS)[0]
    plane_walls = np.nonzero(fill_behind & (fill_classes == plane_fill.WALL_CLASS))[0]
    dropped = np.zeros(len(faces), dtype=bool)
    reached = np.zeros(len(fill_faces), dtype=bool)
    if len(mesh_walls) == 0 or len(plane_walls) == 0:
        return dropped, reached

    def centres_and_normals(v, f):
        corners = v[f]
        cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
        return corners.mean(axis=1), cross / np.maximum(np.linalg.norm(cross, axis=1), 1e-12)[:, None]

    mesh_centres, mesh_normals = centres_and_normals(vertices, faces[mesh_walls])
    plane_centres, plane_normals = centres_and_normals(fill_vertices, fill_faces[plane_walls])
    distance, nearest = cKDTree(plane_centres).query(mesh_centres, distance_upper_bound=reach)
    close = np.isfinite(distance)
    aligned = np.zeros(len(mesh_walls), dtype=bool)
    aligned[close] = np.abs((mesh_normals[close] * plane_normals[nearest[close]]).sum(axis=1)) >= facing
    dropped[mesh_walls[aligned]] = True
    back_distance, back = cKDTree(mesh_centres[aligned]).query(plane_centres, distance_upper_bound=reach) if aligned.any() else (np.full(len(plane_walls), np.inf), None)
    reached[plane_walls[np.isfinite(back_distance)]] = True
    return dropped, reached


def snap_flat(vertices, faces, boxes):
    vertices = vertices.copy()
    if len(faces) == 0:
        return vertices, np.zeros(len(vertices), dtype=bool)
    flat = flat_vertices(vertices, faces)
    snapped = np.zeros(len(vertices), dtype=bool)
    for height, inside in flat_planes(vertices, flat, boxes):
        pick = flat & inside & ~snapped & (np.abs(vertices[:, 1] - height) < SNAP_REACH)
        vertices[pick, 1] = height
        snapped |= pick
    return vertices, snapped


def in_furniture(points, boxes, margin=FURNITURE_MARGIN):
    inside = np.zeros(len(points), dtype=bool)
    for box in boxes:
        if box.get("category") not in FURNITURE or len(box.get("transform", [])) != 16 or len(box.get("dimensions", [])) != 3:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        rel = points - matrix[:3, 3]
        half = np.array([float(x) for x in box["dimensions"]]) / 2 + margin
        inside |= (np.abs(rel @ matrix[:3, 0]) <= half[0]) & (np.abs(rel @ matrix[:3, 1]) <= half[1]) & (np.abs(rel @ matrix[:3, 2]) <= half[2])
    return inside


def seam_weights(faces, snapped, src, dst, furniture=None):
    together = snapped[faces].all(axis=1)
    if furniture is not None:
        together = together | furniture
    return np.where(together[src] & together[dst], FLAT_SEAM_WEIGHT, 1.0)
