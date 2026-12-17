import warnings

import numpy as np
from scipy import ndimage

CELL = 0.1
REACH = 5
MIN_POINTS = 200
STRAY = 0.05
LIFT_BAND = 0.3
LIFT_GAP = 0.02
WALL_NY = 0.5
SMOOTH = 3
HIGH_MARGIN = 0.15
BEYOND_MARGIN = 0.02
CELL_SPREAD = 0.3
LOW_DROP = 0.5
LOW_WINDOW = 2 * REACH + 1


def ceiling_field(points):
    if len(points) < MIN_POINTS:
        return None
    x0, z0 = float(points[:, 0].min()), float(points[:, 2].min())
    ix = ((points[:, 0] - x0) / CELL).astype(np.int64)
    iz = ((points[:, 2] - z0) / CELL).astype(np.int64)
    shape = (ix.max() + 1, iz.max() + 1)
    top = np.full(shape, -np.inf)
    np.maximum.at(top, (ix, iz), points[:, 1])
    keep = points[:, 1] >= top[ix, iz] - CELL_SPREAD
    grid = np.full(shape, np.inf)
    np.minimum.at(grid, (ix[keep], iz[keep]), points[keep, 1])
    valid = np.isfinite(grid)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        around = ndimage.generic_filter(np.where(valid, grid, np.nan), np.nanmedian, size=LOW_WINDOW, mode="constant", cval=np.nan)
    low = valid & np.isfinite(around) & (grid < around - LOW_DROP)
    grid[low] = np.inf
    valid = np.isfinite(grid)
    if not valid.any():
        return None
    distance, (near_x, near_z) = ndimage.distance_transform_edt(~valid, return_indices=True)
    filled = np.where(distance <= REACH, grid[near_x, near_z], np.nan)
    smooth = ndimage.median_filter(np.where(np.isnan(filled), -1e9, filled), size=SMOOTH)
    filled = np.where(np.isnan(filled), np.nan, np.maximum(smooth, -1e8))
    filled = np.where(filled < -1e8, np.nan, filled)

    def height(x, z):
        gx = ((x - x0) / CELL).astype(np.int64)
        gz = ((z - z0) / CELL).astype(np.int64)
        inside = (gx >= 0) & (gz >= 0) & (gx < filled.shape[0]) & (gz < filled.shape[1])
        out = np.full(len(x), np.nan)
        out[inside] = filled[gx[inside], gz[inside]]
        return out

    return height


def boundary_vertices(faces):
    edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
    edges = np.sort(edges, axis=1)
    unique, counts = np.unique(edges, axis=0, return_counts=True)
    return np.unique(unique[counts == 1])


def above_ceiling_faces(vertices, faces, ceiling_faces, margin=HIGH_MARGIN):
    if len(faces) == 0 or len(ceiling_faces) == 0:
        return np.zeros(len(faces), dtype=bool)
    height = ceiling_field(vertices[np.unique(ceiling_faces)])
    if height is None:
        return np.zeros(len(faces), dtype=bool)
    corners = vertices[faces]
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    normals = cross / np.maximum(np.linalg.norm(cross, axis=1), 1e-12)[:, None]
    centre = corners.mean(axis=1)
    top = height(centre[:, 0], centre[:, 2])
    flat = np.abs(normals[:, 1]) >= WALL_NY
    known = ~np.isnan(top)
    corner_top = np.stack([height(corners[:, i, 0], corners[:, i, 2]) for i in range(3)], axis=1)
    beyond = np.all(corners[:, :, 1] > np.where(np.isnan(corner_top), np.inf, corner_top) + BEYOND_MARGIN, axis=1)
    return (flat & known & (centre[:, 1] > top - margin)) | beyond


def trim(vertices, faces, ceiling_faces):
    report = {"ceiling_strays_moved": 0, "ceiling_gap_points_raised": 0}
    if len(faces) == 0 or len(ceiling_faces) == 0:
        return vertices, report
    height = ceiling_field(vertices[np.unique(ceiling_faces)])
    if height is None:
        return vertices, report
    vertices = vertices.copy()
    used = np.unique(faces)
    top = height(vertices[used, 0], vertices[used, 2])
    known = ~np.isnan(top)
    stray = known & (vertices[used, 1] > top + STRAY)
    vertices[used[stray], 1] = top[stray]
    report["ceiling_strays_moved"] = int(stray.sum())
    corners = vertices[faces]
    cross = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    normals = cross / np.maximum(np.linalg.norm(cross, axis=1), 1e-12)[:, None]
    wall = np.abs(normals[:, 1]) < WALL_NY
    wall_vertices = np.zeros(len(vertices), dtype=bool)
    wall_vertices[np.unique(faces[wall])] = True
    edge = np.zeros(len(vertices), dtype=bool)
    edge[boundary_vertices(faces)] = True
    candidates = used[edge[used] & wall_vertices[used] & known]
    ceiling = height(vertices[candidates, 0], vertices[candidates, 2])
    low = vertices[candidates, 1]
    raise_up = (low >= ceiling - LIFT_BAND) & (low <= ceiling - LIFT_GAP)
    vertices[candidates[raise_up], 1] = ceiling[raise_up]
    report["ceiling_gap_points_raised"] = int(raise_up.sum())
    return vertices, report
