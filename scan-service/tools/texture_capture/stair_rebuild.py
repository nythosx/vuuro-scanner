import numpy as np

import plan3d
import plan3d_mesh

WELL_MARGIN = 0.12
FLOOR_GAP = 0.03
CELL = 0.1
WELD = 1e-5


def floor_and_outline(boxes):
    floors = [b for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    if not floors:
        return None, None
    corners = np.array(floors[0]["corners"], dtype=np.float64)
    outline = plan3d.clean_outline(corners[:, [0, 2]])
    if len(outline) < 3:
        return None, None
    return float(np.median(corners[:, 1])), outline


def frame(fit, level):
    origin = np.array([fit["centre"][0], level, fit["centre"][1]])
    right = np.array([fit["across"][0], 0.0, fit["across"][1]])
    front = np.array([fit["axis"][0], 0.0, fit["axis"][1]])
    return origin, right, front


def to_local(points, fit, level):
    origin, right, front = frame(fit, level)
    rel = points - origin
    return rel @ right, rel[:, 1], rel @ front


def cut_mask(centroids, fit, level):
    x, y, z = to_local(centroids, fit, level)
    half_w, half_l = fit["width"] / 2, fit["length"] / 2
    return (np.abs(x) <= half_w + WELL_MARGIN) & (np.abs(z) <= half_l + WELL_MARGIN) & (y < -FLOOR_GAP)


def rectangle(corner, du, dv, normal, nu, nv):
    if np.cross(du, dv) @ normal < 0:
        du, dv, nu, nv = dv, du, nv, nu
    us = np.linspace(0.0, 1.0, nu + 1)
    vs = np.linspace(0.0, 1.0, nv + 1)
    grid = corner + us[:, None, None] * du + vs[None, :, None] * dv
    points = grid.reshape(-1, 3)
    index = np.arange(len(points)).reshape(nu + 1, nv + 1)
    a, b, c, d = index[:-1, :-1].ravel(), index[1:, :-1].ravel(), index[1:, 1:].ravel(), index[:-1, 1:].ravel()
    faces = np.concatenate([np.stack([a, b, c], axis=1), np.stack([a, c, d], axis=1)])
    return points, faces


def cells(length):
    return max(1, int(np.ceil(abs(length) / CELL - 1e-9)))


def stair_surfaces(fit, level):
    origin, right, front = frame(fit, level)
    up = np.array([0.0, 1.0, 0.0])
    L, Wd, drop, steps, direction = fit["length"], fit["width"], fit["drop"], fit["steps"], fit["direction"]
    rise, run = drop / steps, L / steps
    nx, nz = cells(Wd), cells(run)

    def at(x, y, z):
        return origin + right * x + up * y + front * z

    parts = []
    for k in range(steps):
        start = -direction * L / 2 + direction * k * run
        top = -(k + 1) * rise
        parts.append(rectangle(at(-Wd / 2, top, start), right * Wd, front * direction * run, up, nx, nz))
        parts.append(rectangle(at(-Wd / 2, top, start), right * Wd, up * rise, front * direction, nx, cells(rise)))
        for sign in (-1, 1):
            parts.append(rectangle(at(sign * Wd / 2, top, start), front * direction * run, up * (-top), -right * sign, nz, cells(top)))
    points = np.concatenate([p for p, _ in parts])
    offsets = np.cumsum([0] + [len(p) for p, _ in parts[:-1]])
    faces = np.concatenate([f + o for (_, f), o in zip(parts, offsets)])
    return weld(points, faces)


def weld(points, faces):
    keys = np.round(points / WELD).astype(np.int64)
    unique, first, inverse = np.unique(keys, axis=0, return_index=True, return_inverse=True)
    faces = inverse.reshape(-1)[faces]
    good = (faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 0] != faces[:, 2])
    return points[first], faces[good]


def rebuild(vertices, faces, classes, boxes):
    keep = np.ones(len(faces), dtype=bool)
    empty = np.zeros((0, 3)), np.zeros((0, 3), dtype=np.int64)
    result = {"keep": keep, "vertices": empty[0], "faces": empty[1], "report": []}
    if not any(b.get("category") == "stairs" for b in boxes):
        return result
    level, outline = floor_and_outline(boxes)
    if level is None:
        return result
    fits, _ = plan3d.fit_stairs(boxes, outline, level, plan3d_mesh.MeshData(vertices, faces, classes))
    centroids = vertices[faces].mean(axis=1)
    new_points, new_faces = [], []
    for fit in fits:
        if "skipped" in fit:
            result["report"].append(fit)
            continue
        cut = cut_mask(centroids, fit, level) & keep
        keep &= ~cut
        p, f = stair_surfaces(fit, level)
        new_faces.append(f + sum(len(q) for q in new_points))
        new_points.append(p)
        result["report"].append({"steps": fit["steps"], "length_m": round(fit["length"], 2), "width_m": round(fit["width"], 2), "drop_m": round(fit["drop"], 2), "mesh_faces_replaced": int(cut.sum()), "step_faces": int(len(f))})
    if new_points:
        result["vertices"], result["faces"] = np.concatenate(new_points), np.concatenate(new_faces)
    result["keep"] = keep
    return result
