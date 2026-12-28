import argparse
import io
import json
import math
import os
import struct
import sys
import urllib.error
import urllib.parse
import urllib.request
import zipfile

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import photo_model
import plan3d_mesh
import plane_fill
import texture_capture

WALL_THICKNESS = 0.12
WALL_HEIGHT_DEFAULT = 2.6
WALL_HEIGHT_MIN = 2.0
WALL_HEIGHT_MAX = 4.0
DOOR_MAX_HEIGHT = 2.1
WINDOW_HEADROOM = 0.25
OPENING_MAX_DISTANCE = 0.6
OPENING_END_SLACK = 0.3
OPENING_MIN_WIDTH = 0.3
MITRE_LIMIT = 3.0
POCKET_MAX_DEPTH = 0.6
POCKET_JOIN = 0.06
POCKET_MAX_SHARE = 0.1
POCKET_MAX_WALLS = 4
POCKET_STRAIGHT = 0.03
GRADIENT_LOW = 0.84
WALL_NEAR_FURNITURE = 0.5
SNAP_TO_FLOOR = 0.15
PLANK_WIDTH = 0.14
TILE_SIZE = 1.12
TILE_PIXELS = 512
TEXTURE_MAX = 2048
SHADOW_CELL = 0.02
SUN_AZIMUTH_DEG = 35.0
SUN_ELEVATION_DEG = 60.0
OBJECT_SHADOW = np.array([0.15, 0.14, 0.12])
AO_STRENGTH = 0.09
OBJECT_SHADOW_BLUR = 0.08
WALL_AO_STRENGTH = 0.09
WALL_AO_REACH = 0.4
STAIR_STEP = 0.19
RAIL_HEIGHT = 0.95
RAIL_SPACING = 0.9
PARTITION_THICKNESS = 0.1
PATH_LIMIT = 300
SOFT_SEGMENTS = 2
SOFT_MIN_RADIUS = 0.008
WALL_PROFILE_BIN = 0.3
WALL_PROFILE_POINTS = 12
WALL_PROFILE_TOLERANCE = 0.16
WALL_PROFILE_MIN = 0.5
RAIL = "9A98B2"
MAX_GLB_BYTES = 2 * 1024 * 1024
STAIR_RISER = 0.18
STAIRS_MIN_HEIGHT = 0.15
WALL_CLASS = 1

WALL_INNER = "D5DBDD"
WALL_TOP = "F2EDE6"
GLASS = "EAF2F6"
GENERIC = "C8C8D0"
COLOURS = {
    "sofa": "B7B6D3",
    "chair": "A9AAC4",
    "table": "CDBFA4",
    "bed": "BDB9D6",
    "storage": "C9BB9F",
    "television": "5E5B7A",
    "toilet": "E6E8EE",
    "sink": "E6E8EE",
    "bathtub": "EEF0F4",
    "refrigerator": "D8DADF",
    "stove": "D8DADF",
    "oven": "D8DADF",
    "dishwasher": "D8DADF",
    "washerDryer": "E2E4EA",
    "fireplace": "D6D2CC",
    "stairs": "CDBFA4",
}
DARK = "55536E"


def clamp(value, low, high):
    return max(low, min(high, value))


def linear(hex_colour):
    rgb = np.array([int(hex_colour[i:i + 2], 16) for i in (0, 2, 4)], dtype=np.float64) / 255.0
    return np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)


def tinted(hex_colour, shade):
    return np.clip(linear(hex_colour) * shade, 0.0, 1.0)


class Geometry:
    def __init__(self, level, height):
        self.level = level
        self.height = height
        self.positions = []
        self.normals = []
        self.colours = []
        self.indices = []
        self.count = 0
        self.footprints = []
        self.extras = None

    def face(self, quad, colour, centroid):
        quad = np.asarray(quad, dtype=np.float64)
        normal = np.cross(quad[1] - quad[0], quad[2] - quad[0])
        length = np.linalg.norm(normal)
        if length < 1e-9:
            return
        normal = normal / length
        if np.dot(normal, quad.mean(axis=0) - centroid) < 0:
            quad = quad[::-1]
            normal = -normal
        gradient = GRADIENT_LOW + (1.0 - GRADIENT_LOW) * np.clip((quad[:, 1] - self.level) / self.height, 0.0, 1.0)
        base = self.count
        self.positions.append(quad)
        self.normals.append(np.tile(normal, (4, 1)))
        self.colours.append(np.clip(colour[None, :] * gradient[:, None], 0.0, 1.0))
        self.indices.append(np.array([base, base + 1, base + 2, base, base + 2, base + 3], dtype=np.uint32))
        self.count += 4

    def hexahedron(self, points, colours, skip_bottom=True):
        p = np.asarray(points, dtype=np.float64)
        centroid = p.mean(axis=0)
        sides = [(0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
        for index, side in enumerate(sides):
            self.face(p[list(side)], colours[index], centroid)
        self.face(p[[4, 5, 6, 7]], colours[4], centroid)
        if not skip_bottom or p[:4, 1].min() > self.level + 0.02:
            self.face(p[[0, 3, 2, 1]], colours[5], centroid)
        if float(p[4:, 1].max()) > self.level + 0.02:
            self.footprints.append((p[:4, [0, 2]].copy(), float(p[:4, 1].min()), float(p[4:, 1].max())))

    def box(self, origin, right, front, x0, x1, y0, y1, z0, z1, hex_colour, shade=1.0):
        up = np.array([0.0, 1.0, 0.0])
        if x1 - x0 < 1e-4 or y1 - y0 < 1e-4 or z1 - z0 < 1e-4:
            return
        corners = []
        for y in (y0, y1):
            for x, z in ((x0, z0), (x1, z0), (x1, z1), (x0, z1)):
                corners.append(origin + right * x + up * y + front * z)
        colour = tinted(hex_colour, shade)
        top = tinted(hex_colour, min(1.0, shade * 1.05))
        self.hexahedron(corners, [colour, colour, colour, colour, top, colour])

    def rounded(self, origin, right, front, x0, x1, y0, y1, z0, z1, hex_colour, shade, radius):
        r = min(radius, 0.45 * (x1 - x0), 0.45 * (y1 - y0), 0.45 * (z1 - z0))
        if r < SOFT_MIN_RADIUS:
            self.box(origin, right, front, x0, x1, y0, y1, z0, z1, hex_colour, shade)
            return
        up = np.array([0.0, 1.0, 0.0])
        raised = origin[1] + y0 > self.level + 0.02
        reach = np.array([r, r if raised else 0.0, r])
        mins = np.array([x0, y0, z0])
        maxs = np.array([x1, y1, z1])
        lo = mins + reach
        hi = maxs - r
        segments = SOFT_SEGMENTS
        stops = []
        for axis in range(3):
            low = [mins[axis] + reach[axis] * i / segments for i in range(segments + 1)] if reach[axis] > 0 else [mins[axis]]
            high = [maxs[axis] - r * i / segments for i in range(segments, -1, -1)]
            stops.append(np.array(low + high))
        base_colour = tinted(hex_colour, shade)
        top_colour = tinted(hex_colour, min(1.0, shade * 1.05))
        for axis in range(3):
            for side in (0, 1):
                if axis == 1 and side == 0 and not raised:
                    continue
                others = [k for k in range(3) if k != axis]
                gb, gc = np.meshgrid(stops[others[0]], stops[others[1]], indexing="ij")
                grid = np.zeros(gb.shape + (3,))
                grid[..., axis] = mins[axis] if side == 0 else maxs[axis]
                grid[..., others[0]] = gb
                grid[..., others[1]] = gc
                centre = np.clip(grid, lo, hi)
                delta = grid - centre
                length = np.linalg.norm(delta, axis=-1, keepdims=True)
                direction = delta / np.maximum(length, 1e-9)
                local = centre + direction * r
                world = origin + local[..., 0:1] * right + local[..., 1:2] * up + local[..., 2:3] * front
                normal = direction[..., 0:1] * right + direction[..., 1:2] * up + direction[..., 2:3] * front
                rows, cols = gb.shape
                flat = world.reshape(-1, 3)
                flat_normal = normal.reshape(-1, 3)
                index = np.arange(rows * cols).reshape(rows, cols)
                a, b, c, d = index[:-1, :-1].ravel(), index[1:, :-1].ravel(), index[1:, 1:].ravel(), index[:-1, 1:].ravel()
                probe = np.cross(flat[b[0]] - flat[a[0]], flat[c[0]] - flat[a[0]])
                if np.dot(probe, flat_normal[a[0]] + flat_normal[c[0]]) < 0:
                    b, d = d, b
                triangles = np.stack([a, b, c, a, c, d], axis=1).reshape(-1)
                blend = np.clip(flat_normal[:, 1], 0.0, 1.0)[:, None]
                colour = base_colour[None, :] * (1.0 - blend) + top_colour[None, :] * blend
                gradient = GRADIENT_LOW + (1.0 - GRADIENT_LOW) * np.clip((flat[:, 1] - self.level) / self.height, 0.0, 1.0)
                self.positions.append(flat)
                self.normals.append(flat_normal)
                self.colours.append(np.clip(colour * gradient[:, None], 0.0, 1.0))
                self.indices.append((triangles + self.count).astype(np.uint32))
                self.count += len(flat)
        if origin[1] + y1 > self.level + 0.02:
            ring = np.array([origin + right * x + front * z for x, z in ((x0, z0), (x1, z0), (x1, z1), (x0, z1))])
            self.footprints.append((ring[:, [0, 2]].copy(), float(origin[1] + y0), float(origin[1] + y1)))

    def arrays(self):
        if not self.positions:
            return None
        return (
            np.concatenate(self.positions).astype(np.float32),
            np.concatenate(self.normals).astype(np.float32),
            np.concatenate(self.colours),
            np.concatenate(self.indices),
        )


def signed_area(outline):
    x, z = outline[:, 0], outline[:, 1]
    return 0.5 * float(np.sum(x * np.roll(z, -1) - np.roll(x, -1) * z))


def edge_frames(outline):
    sign = 1.0 if signed_area(outline) > 0 else -1.0
    frames = []
    count = len(outline)
    for k in range(count):
        a, b = outline[k], outline[(k + 1) % count]
        along = b - a
        length = float(np.linalg.norm(along))
        if length < 1e-6:
            frames.append(None)
            continue
        direction = along / length
        inward = np.array([-direction[1], direction[0]]) * sign
        frames.append((a, b, direction, inward, length))
    return frames


def clean_outline(corners):
    points = []
    for point in corners:
        if not points or np.linalg.norm(point - points[-1]) > 0.02:
            points.append(point)
    if len(points) > 1 and np.linalg.norm(points[0] - points[-1]) <= 0.02:
        points.pop()
    return np.array(points)


def wall_segments(boxes):
    segments = []
    for box in boxes:
        if box.get("kind") != "wall" or len(box.get("transform", [])) != 16 or len(box.get("dimensions") or []) < 1:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        axis = matrix[[0, 2], 0]
        norm = float(np.linalg.norm(axis))
        width = float(box["dimensions"][0])
        if norm < 1e-6 or width < 0.05:
            continue
        half = axis / norm * width / 2
        centre = matrix[[0, 2], 3]
        segments.append((centre - half, centre + half))
    return segments


def outline_place(point, outline):
    best = None
    count = len(outline)
    start = 0.0
    for k in range(count):
        a, b = outline[k], outline[(k + 1) % count]
        along = b - a
        length = float(np.linalg.norm(along))
        if length > 1e-9:
            t = clamp(float((point - a) @ along) / length, 0.0, length)
            distance = float(np.linalg.norm(a + along / length * t - point))
            if best is None or distance < best[0]:
                best = (distance, start + t)
        start += length
    return best


def polyline_distance(point, line):
    best = float("inf")
    for a, b in zip(line[:-1], line[1:]):
        along = b - a
        length = float(np.linalg.norm(along))
        t = 0.0 if length < 1e-9 else clamp(float((point - a) @ along) / length, 0.0, length)
        best = min(best, float(np.linalg.norm(a + (along / length * t if length >= 1e-9 else 0.0) - point)))
    return best


def wall_chains(segments, outline):
    def touches(point):
        return outline_place(point, outline)[0] <= POCKET_JOIN

    loose = [(a, b) for a, b in segments if not (touches(a) and touches(b) and touches((a + b) / 2))]
    chains = []

    def walk(points, used):
        if len(points) >= 2 and touches(points[-1]):
            chains.append(points)
            return
        if len(used) >= POCKET_MAX_WALLS:
            return
        for index, (a, b) in enumerate(loose):
            if index in used:
                continue
            for near, far in ((a, b), (b, a)):
                if np.linalg.norm(near - points[-1]) <= POCKET_JOIN:
                    walk(points + [far], used | {index})

    for index, (a, b) in enumerate(loose):
        for near, far in ((a, b), (b, a)):
            if touches(near):
                walk([near, far], {index})
    return chains


def vertices_between(outline, start, end):
    total = 0.0
    places = []
    count = len(outline)
    for k in range(count):
        places.append(total)
        total += float(np.linalg.norm(outline[(k + 1) % count] - outline[k]))
    span = (end - start) % total
    picked = [((place - start) % total, k) for k, place in enumerate(places)]
    return [outline[k] for offset, k in sorted(picked) if 1e-6 < offset < span - 1e-6]


def pocket_from_chain(outline, chain, openings):
    start = outline_place(chain[0], outline)[1]
    end = outline_place(chain[-1], outline)[1]
    path = [chain[0]] + vertices_between(outline, start, end) + [chain[-1]]
    pocket = np.array(path + list(chain[-2:0:-1]))
    area = abs(signed_area(pocket))
    if area < 0.01 or area > POCKET_MAX_SHARE * abs(signed_area(outline)):
        return None
    if max(polyline_distance(p, chain) for p in path) > POCKET_MAX_DEPTH:
        return None
    if max(polyline_distance(p, path) for p in chain) > POCKET_MAX_DEPTH:
        return None
    if not all(point_in_polygon((a + b) / 2, outline) for a, b in zip(chain[:-1], chain[1:])):
        return None
    for opening in openings:
        centre = np.array([opening["centre"][0], opening["centre"][2]])
        if min(polyline_distance(centre, chain), polyline_distance(centre, path)) <= OPENING_MAX_DISTANCE / 2:
            return None
    rest = vertices_between(outline, end, start)
    return np.array(list(chain) + rest), pocket


def close_wall_pockets(outline, boxes):
    segments = wall_segments(boxes)
    openings = opening_boxes(boxes)
    fills = []
    for _ in range(POCKET_MAX_WALLS):
        best = None
        for chain in wall_chains(segments, outline):
            found = pocket_from_chain(outline, chain, openings)
            if found and (best is None or abs(signed_area(found[1])) < abs(signed_area(best[1]))):
                best = found
        if best is None:
            break
        closed = clean_outline(best[0])
        if len(closed) < 3:
            break
        outline = closed
        fills.append(best[1])
    return (drop_straight_corners(outline) if fills else outline), fills


def drop_straight_corners(outline):
    points = [np.asarray(p, dtype=np.float64) for p in outline]
    removed = True
    while removed and len(points) > 3:
        removed = False
        for k in range(len(points)):
            if polyline_distance(points[k], [points[k - 1], points[(k + 1) % len(points)]]) <= POCKET_STRAIGHT:
                del points[k]
                removed = True
                break
    return np.array(points)


def mitre_points(outline, frames, thickness):
    count = len(outline)
    outer = []
    for k in range(count):
        previous = frames[(k - 1) % count]
        current = frames[k]
        if previous is None or current is None:
            outer.append(outline[k] - (current or previous)[3] * thickness)
            continue
        n0, n1 = -previous[3], -current[3]
        denominator = 1.0 + float(np.dot(n0, n1))
        offset = (n0 + n1) * thickness / max(denominator, 1e-3)
        length = float(np.linalg.norm(offset))
        limit = thickness * MITRE_LIMIT
        if length > limit:
            offset = offset / length * limit
        outer.append(outline[k] + offset)
    return np.array(outer)


def opening_boxes(boxes):
    found = []
    for box in boxes:
        kind = box.get("kind")
        if kind not in ("door", "window", "opening") or len(box.get("transform", [])) != 16:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        axis = matrix[:3, 0].copy()
        axis[1] = 0.0
        norm = np.linalg.norm(axis)
        if norm < 1e-6:
            continue
        width, height = float(box["dimensions"][0]), float(box["dimensions"][1])
        centre = matrix[:3, 3]
        found.append({"kind": kind, "centre": centre, "axis": axis / norm, "width": width, "bottom": float(centre[1] - height / 2), "top": float(centre[1] + height / 2)})
    return found


def assign_openings(frames, openings, level, height):
    per_edge = [[] for _ in frames]
    for opening in openings:
        best = None
        for k, frame in enumerate(frames):
            if frame is None:
                continue
            a, _, direction, _, length = frame
            offset = np.array([opening["centre"][0], opening["centre"][2]]) - a
            t = float(offset @ direction)
            perpendicular = abs(float(offset @ np.array([-direction[1], direction[0]])))
            parallel = abs(float(np.array([opening["axis"][0], opening["axis"][2]]) @ direction))
            if perpendicular > OPENING_MAX_DISTANCE or parallel < 0.7 or t < -OPENING_END_SLACK or t > length + OPENING_END_SLACK:
                continue
            if best is None or perpendicular < best[0]:
                best = (perpendicular, k, t, length)
        if best is None:
            continue
        _, k, t, length = best
        u0 = clamp(t - opening["width"] / 2, 0.02, length - 0.02)
        u1 = clamp(t + opening["width"] / 2, 0.02, length - 0.02)
        if u1 - u0 < OPENING_MIN_WIDTH:
            continue
        bottom = max(opening["bottom"] - level, 0.0)
        top = opening["top"] - level
        if opening["kind"] == "window":
            top = min(top, height - WINDOW_HEADROOM)
            bottom = clamp(bottom, 0.3, top - 0.2)
        else:
            top = min(top, DOOR_MAX_HEIGHT)
            bottom = 0.0
        if top - bottom < 0.3:
            continue
        per_edge[k].append({"u0": u0, "u1": u1, "bottom": bottom, "top": top, "kind": opening["kind"]})
    return per_edge


def solid_intervals(height, cuts):
    intervals = [(0.0, height)]
    for bottom, top in sorted(cuts):
        pieces = []
        for low, high in intervals:
            if top <= low or bottom >= high:
                pieces.append((low, high))
                continue
            if bottom > low:
                pieces.append((low, bottom))
            if top < high:
                pieces.append((top, high))
        intervals = pieces
    return [(low, high) for low, high in intervals if high - low > 1e-3]


def profile_height(profile, u):
    return float(np.interp(u, [q[0] for q in profile], [q[1] for q in profile]))


def lift_profile(profile, u0, u1, minimum):
    kept = [q for q in profile if q[0] < u0 or q[0] > u1]
    base = kept if len(kept) >= 2 else profile
    stops = sorted({q[0] for q in base} | {u0, u1})
    return [(u, max(profile_height(base, u), minimum) if u0 <= u <= u1 else profile_height(base, u)) for u in stops]


def simplify_profile(points, tolerance):
    if len(points) <= 2:
        return points
    (x0, y0), (x1, y1) = points[0], points[-1]
    worst, index = 0.0, 0
    for i in range(1, len(points) - 1):
        expected = y0 + (y1 - y0) * (points[i][0] - x0) / max(x1 - x0, 1e-9)
        error = abs(points[i][1] - expected)
        if error > worst:
            worst, index = error, i
    if worst <= tolerance:
        return [points[0], points[-1]]
    return simplify_profile(points[: index + 1], tolerance)[:-1] + simplify_profile(points[index:], tolerance)


def wall_profiles(vertices, outline, level):
    frames = edge_frames(outline)
    if vertices is None or len(vertices) == 0:
        return [None] * len(frames)
    sample = vertices[:: max(1, len(vertices) // 300000)]
    profiles = []
    for frame in frames:
        if frame is None:
            profiles.append(None)
            continue
        a, _, direction, _, length = frame
        offset = sample[:, [0, 2]] - a
        t = offset @ direction
        perpendicular = np.abs(offset @ np.array([-direction[1], direction[0]]))
        chosen = (t >= 0) & (t <= length) & (perpendicular < 0.3) & (sample[:, 1] > level + 0.1)
        t = t[chosen]
        y = sample[chosen, 1] - level
        count = max(1, int(round(length / WALL_PROFILE_BIN)))
        edges = np.linspace(0.0, length, count + 1)
        centres, heights = [], []
        for i in range(count):
            inside = (t >= edges[i]) & (t < edges[i + 1])
            if int(inside.sum()) >= WALL_PROFILE_POINTS:
                centres.append(float((edges[i] + edges[i + 1]) / 2))
                heights.append(float(np.percentile(y[inside], 98)))
        if len(heights) < 3 or len(heights) < 0.5 * count:
            profiles.append(None)
            continue
        padded = [heights[0]] + heights + [heights[-1]]
        smooth = [float(np.median(padded[i : i + 3])) for i in range(len(heights))]
        smooth = [clamp(h, WALL_PROFILE_MIN, WALL_HEIGHT_MAX) for h in smooth]
        points = [(0.0, smooth[0])] + list(zip(centres, smooth)) + [(float(length), smooth[-1])]
        profiles.append(simplify_profile(points, WALL_PROFILE_TOLERANCE))
    return profiles


def build_walls(structure, outline, openings, thickness, extra_spans=None, profiles=None):
    frames = edge_frames(outline)
    outer = mitre_points(outline, frames, thickness)
    per_edge = assign_openings(frames, openings, structure.level, structure.height)
    for k, spans in (extra_spans or {}).items():
        per_edge[k].extend(spans)
    inner_colour = tinted(WALL_INNER, 1.0)
    top_colour = tinted(WALL_TOP, 1.0)
    glass_count = 0
    groups = []
    count = len(outline)
    for k, frame in enumerate(frames):
        if frame is None:
            continue
        a, b, direction, inward, length = frame
        outward = -inward
        geometry = Geometry(structure.level, structure.height)
        middle_point = a + direction * length / 2
        geometry.extras = {"wall": True, "inward": [round(float(inward[0]), 4), round(float(inward[1]), 4)], "mid": [round(float(middle_point[0]), 3), round(float(middle_point[1]), 3)]}
        profile = (profiles[k] if profiles and profiles[k] else None) or [(0.0, structure.height), (float(length), structure.height)]
        spans = per_edge[k]
        for s in spans:
            if s["kind"] == "window":
                profile = lift_profile(profile, s["u0"], s["u1"], s["top"] + WINDOW_HEADROOM)
        for s in spans:
            if s["kind"] == "window":
                s["top"] = min(s["top"], profile_height(profile, (s["u0"] + s["u1"]) / 2) - WINDOW_HEADROOM)
        spans = [s for s in spans if s["kind"] != "window" or s["top"] - s["bottom"] >= 0.3]
        marks = sorted({0.0, length} | {s["u0"] for s in spans} | {s["u1"] for s in spans} | {float(q[0]) for q in profile})

        def ground(u, side):
            if side == "inner":
                return a + direction * u
            if u <= 1e-6:
                return outer[k]
            if u >= length - 1e-6:
                return outer[(k + 1) % count]
            return a + direction * u + outward * thickness

        for ua, ub in zip(marks[:-1], marks[1:]):
            if ub - ua < 1e-3:
                continue
            middle = (ua + ub) / 2
            cuts = [(s["bottom"], s["top"]) for s in spans if s["u0"] <= middle <= s["u1"]]
            ha, hb = profile_height(profile, ua), profile_height(profile, ub)
            for low, high in solid_intervals(max(ha, hb), cuts):
                ring = [ground(ua, "inner"), ground(ub, "inner"), ground(ub, "outer"), ground(ua, "outer")]
                if abs(high - max(ha, hb)) < 1e-3:
                    tops = [ha, hb, hb, ha]
                else:
                    tops = [high] * 4
                tops = [max(h, low + 0.01) for h in tops]
                bottom = [np.array([p[0], structure.level + low, p[1]]) for p in ring]
                top = [np.array([p[0], structure.level + h, p[1]]) for p, h in zip(ring, tops)]
                geometry.hexahedron(bottom + top, [inner_colour, top_colour, top_colour, top_colour, top_colour, top_colour])
        for s in spans:
            if s["kind"] != "window":
                continue
            centre_u = (s["u0"] + s["u1"]) / 2
            middle = a + direction * centre_u + outward * (thickness / 2)
            origin = np.array([middle[0], structure.level, middle[1]])
            right = np.array([direction[0], 0.0, direction[1]])
            front = np.array([outward[0], 0.0, outward[1]])
            geometry.box(origin, right, front, -(s["u1"] - s["u0"]) / 2, (s["u1"] - s["u0"]) / 2, s["bottom"], s["top"], -0.01, 0.01, GLASS)
            glass_count += 1
        groups.append(geometry)
    return groups, glass_count, outer


def nearest_edge(point, frames):
    best = None
    for frame in frames:
        if frame is None:
            continue
        a, _, direction, inward, length = frame
        offset = point - a
        t = clamp(float(offset @ direction), 0.0, length)
        distance = float(np.linalg.norm(offset - direction * t))
        if best is None or distance < best[0]:
            best = (distance, inward)
    return best


def object_frame(box, frames):
    matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
    width, height, depth = (float(v) for v in box["dimensions"])
    ux = matrix[:3, 0].copy()
    ux[1] = 0.0
    uz = matrix[:3, 2].copy()
    uz[1] = 0.0
    if np.linalg.norm(ux) < 1e-6 or np.linalg.norm(uz) < 1e-6:
        ux, uz = np.array([1.0, 0.0, 0.0]), np.array([0.0, 0.0, 1.0])
    ux, uz = ux / np.linalg.norm(ux), uz / np.linalg.norm(uz)
    centre = matrix[:3, 3]
    front = uz
    near = nearest_edge(np.array([centre[0], centre[2]]), frames)
    if near is not None:
        distance, inward = near
        reach = max(width, depth) / 2
        if distance - reach < WALL_NEAR_FURNITURE:
            target = np.array([inward[0], 0.0, inward[1]])
            candidates = [uz, -uz, ux, -ux]
            front = max(candidates, key=lambda c: float(c @ target))
    right = np.array([front[2], 0.0, -front[0]])
    along_front_is_depth = abs(float(front @ uz)) > 0.5
    w, d = (width, depth) if along_front_is_depth else (depth, width)
    if str(box.get("category", "")) == "bed":
        right, front, w, d = bed_frame(centre, right, front, w, d, frames)
    return centre, right, front, w, height, d


def bed_frame(centre, right, front, w, d, frames):
    axis, short = (front, w) if d >= w else (right, d)
    length = max(w, d)
    point = np.array([centre[0], centre[2]])

    def gap(sign):
        near = nearest_edge(point - sign * axis[[0, 2]] * length / 2, frames)
        return near[0] if near is not None else np.inf

    front = axis if gap(1) <= gap(-1) else -axis
    return np.array([front[2], 0.0, -front[0]]), front, short, length


def sofa(W, H, D, m=None):
    m = m or {}
    seat = clamp(m.get("seat", 0.55 * H), 0.3, 0.7 * H + 0.1)
    top = max(m.get("top", H), seat + 0.2)
    cushion = clamp(0.12, 0.08, seat - 0.15)
    arm = clamp(0.12 * W, 0.12, 0.22)
    inner = W - 2 * arm
    n = int(clamp(round(inner / 0.7), 1, 4))
    back = 0.22 * D
    arm_top = min(top, seat + 0.2)
    parts = [(-W / 2, W / 2, 0, seat - cushion, -D / 2, D / 2, 0.92, 0.04)]
    for i in range(n):
        x0 = -W / 2 + arm + i * inner / n
        parts.append((x0 + 0.005, x0 + inner / n - 0.005, seat - cushion, seat, -D / 2 + back, D / 2, 1.0, 0.05))
    parts.append((-W / 2 + arm, W / 2 - arm, seat - cushion, top, -D / 2, -D / 2 + back, 1.0, 0.08))
    parts.append((-W / 2, -W / 2 + arm, 0, arm_top, -D / 2, D / 2, 0.97, 0.07))
    parts.append((W / 2 - arm, W / 2, 0, arm_top, -D / 2, D / 2, 0.97, 0.07))
    return parts


def sofa_pieces(rectangles, W, H, D, m=None):
    m = m or {}
    seat = clamp(m.get("seat", 0.55 * H), 0.3, 0.7 * H + 0.1)
    top = max(m.get("top", H), seat + 0.2)
    cushion = clamp(0.12, 0.08, seat - 0.15)
    strip = 0.18
    parts = []
    for x0, x1, z0, z1 in rectangles:
        parts.append((x0, x1, 0, seat - cushion, z0, z1, 0.92, 0.04))
        parts.append((x0 + 0.01, x1 - 0.01, seat - cushion, seat, z0 + 0.01, z1 - 0.01, 1.0, 0.05))
        if z0 <= -D / 2 + 0.06:
            parts.append((x0, x1, seat - cushion, top, z0, min(z1, z0 + strip), 1.0, 0.08))
        if x0 <= -W / 2 + 0.06:
            parts.append((x0, min(x1, x0 + strip), seat - cushion, top, z0, z1, 1.0, 0.08))
        if x1 >= W / 2 - 0.06:
            parts.append((max(x0, x1 - strip), x1, seat - cushion, top, z0, z1, 1.0, 0.08))
    return parts


def chair(W, H, D, m=None):
    m = m or {}
    seat_top = clamp(m.get("seat", 0.5 * H), 0.25, H)
    thick = 0.04
    leg = 0.04
    parts = [(-W / 2, W / 2, seat_top - thick, seat_top, -D / 2, D / 2, 1.0, 0.02)]
    for x in (-W / 2 + 0.02, W / 2 - 0.02 - leg):
        for z in (-D / 2 + 0.02, D / 2 - 0.02 - leg):
            parts.append((x, x + leg, 0, seat_top - thick, z, z + leg, 0.9))
    if H > seat_top + 0.15:
        parts.append((-0.45 * W, 0.45 * W, seat_top, m.get("top", H), -D / 2, -D / 2 + max(0.04, 0.05 * D), 1.0, 0.02))
    return parts


def table(W, H, D, m=None):
    m = m or {}
    height = m.get("top", H)
    top = min(0.05, 0.06 * height)
    leg = clamp(0.05 * min(W, D), 0.04, 0.08)
    inset = min(0.04, min(W, D) / 4)
    parts = [(-W / 2, W / 2, height - top, height, -D / 2, D / 2, 1.0)]
    for x in (-W / 2 + inset, W / 2 - inset - leg):
        for z in (-D / 2 + inset, D / 2 - inset - leg):
            parts.append((x, x + leg, 0, height - top, z, z + leg, 0.9))
    return parts


def bed(W, H, D, m=None):
    m = m or {}
    mattress_top = clamp(m.get("seat", 0.6 * H), 0.3, H)
    frame_top = 0.5 * mattress_top
    head = max(0.05, 0.06 * D)
    pillow_h = max(0.08, 0.05 * H)
    parts = [
        (-W / 2, W / 2, 0, frame_top, -D / 2, D / 2, 0.9, 0.03),
        (-W / 2 + 0.02, W / 2 - 0.02, frame_top, mattress_top, -D / 2 + head, D / 2 - 0.01, 1.0, 0.07),
        (-W / 2, W / 2, frame_top, max(H, mattress_top + 0.2), -D / 2, -D / 2 + head, 0.95, 0.04),
    ]
    for x in (-0.22 * W, 0.22 * W):
        parts.append((x - 0.2 * W, x + 0.2 * W, mattress_top, mattress_top + pillow_h, -D / 2 + head + 0.02, -D / 2 + head + 0.02 + 0.15 * D, 1.05, 0.06))
    return parts


def storage(W, H, D, m=None):
    H = (m or {}).get("top", H)
    if D <= 0.5 and H >= 1.2:
        side = clamp(0.03 * W, 0.02, 0.04)
        board = 0.02
        n = int(clamp(round(H / 0.35), 2, 8))
        parts = [
            (-W / 2, -W / 2 + side, 0, H, -D / 2, D / 2, 0.95),
            (W / 2 - side, W / 2, 0, H, -D / 2, D / 2, 0.95),
            (-W / 2 + side, W / 2 - side, 0, H, -D / 2, -D / 2 + 0.02, 0.85),
        ]
        for i in range(n + 1):
            y = i * (H - board) / n
            parts.append((-W / 2 + side, W / 2 - side, y, y + board, -D / 2 + 0.02, D / 2, 1.0))
        return parts
    plinth = 0.06 * H
    doors = 2 if W > 0.7 else 1
    parts = [
        (-W / 2, W / 2, plinth, H, -D / 2, D / 2, 1.0),
        (-W / 2 + 0.02, W / 2 - 0.02, 0, plinth, -D / 2 + 0.02, D / 2 - 0.02, 0.7),
    ]
    for i in range(doors):
        x0 = -W / 2 + i * W / doors
        x1 = x0 + W / doors
        parts.append((x0 + 0.01, x1 - 0.01, 0.1 * H, 0.94 * H, D / 2, D / 2 + 0.01, 1.04))
        hx = x1 - 0.06 if i == 0 and doors == 2 else (x0 + 0.06 if doors == 2 else x1 - 0.06)
        parts.append((hx - 0.01, hx + 0.01, 0.45 * H, 0.57 * H, D / 2 + 0.01, D / 2 + 0.03, 0.55))
    return parts


def television(W, H, D, raised):
    thick = min(max(D, 0.03), 0.06)
    if raised:
        return [(-W / 2, W / 2, 0, H, -thick / 2, thick / 2, 1.0)]
    return [
        (-W / 2, W / 2, 0.15 * H, H, -thick / 2, thick / 2, 1.0),
        (-0.03 * W, 0.03 * W, 0.03 * H, 0.15 * H, -thick / 2, thick / 2, 0.8),
        (-0.175 * W, 0.175 * W, 0, 0.03 * H, -0.3 * D, 0.3 * D, 0.8),
    ]


def toilet(W, H, D):
    return [
        (-0.3 * W, 0.3 * W, 0, 0.45 * H, -0.2 * D, 0.5 * D, 0.95),
        (-0.45 * W, 0.45 * W, 0.25 * H, 0.45 * H, -0.2 * D, 0.5 * D, 1.0),
        (-W / 2, W / 2, 0.45 * H, H, -D / 2, -0.2 * D, 1.0),
        (-0.42 * W, 0.42 * W, 0.45 * H, 0.49 * H, -0.18 * D, 0.46 * D, 1.04),
    ]


def sink(W, H, D):
    return [
        (-W / 2 + 0.01, W / 2 - 0.01, 0, 0.92 * H, -D / 2 + 0.01, D / 2 - 0.01, 0.95),
        (-W / 2, W / 2, 0.92 * H, H, -D / 2, D / 2, 1.0),
        (-0.35 * W, 0.35 * W, H, H + 0.005, -0.3 * D, 0.35 * D, 0.82),
        (-0.02, 0.02, H, H + 0.12, -D / 2 + 0.03, -D / 2 + 0.07, 0.7),
    ]


def bathtub(W, H, D):
    rim = 0.08
    return [
        (-W / 2, W / 2, 0, 0.15 * H, -D / 2, D / 2, 0.95),
        (-W / 2, W / 2, 0.15 * H, H, -D / 2, -D / 2 + rim, 1.0),
        (-W / 2, W / 2, 0.15 * H, H, D / 2 - rim, D / 2, 1.0),
        (-W / 2, -W / 2 + rim, 0.15 * H, H, -D / 2 + rim, D / 2 - rim, 1.0),
        (W / 2 - rim, W / 2, 0.15 * H, H, -D / 2 + rim, D / 2 - rim, 1.0),
    ]


def refrigerator(W, H, D):
    split = 0.65 * H
    return [
        (-W / 2, W / 2, 0, H, -D / 2, D / 2, 1.0),
        (-W / 2 + 0.01, W / 2 - 0.01, 0.02 * H, split - 0.01, D / 2, D / 2 + 0.01, 1.04),
        (-W / 2 + 0.01, W / 2 - 0.01, split + 0.01, 0.98 * H, D / 2, D / 2 + 0.01, 1.04),
        (W / 2 - 0.08, W / 2 - 0.06, split - 0.35 * H, split - 0.05, D / 2 + 0.01, D / 2 + 0.03, 0.6),
        (W / 2 - 0.08, W / 2 - 0.06, split + 0.05, split + 0.3 * H, D / 2 + 0.01, D / 2 + 0.03, 0.6),
    ]


def stove(W, H, D):
    parts = [
        (-W / 2, W / 2, 0, 0.97 * H, -D / 2, D / 2, 1.0),
        (-W / 2, W / 2, 0.97 * H, H, -D / 2, D / 2, 0.55),
    ]
    burner = 0.2 * min(W, D)
    for x in (-0.22 * W, 0.22 * W):
        for z in (-0.22 * D, 0.22 * D):
            parts.append((x - burner / 2, x + burner / 2, H, H + 0.005, z - burner / 2, z + burner / 2, 0.4))
    parts.append((-0.4 * W, 0.4 * W, 0.1 * H, 0.75 * H, D / 2, D / 2 + 0.01, 1.04))
    parts.append((-0.3 * W, 0.3 * W, 0.78 * H, 0.8 * H, D / 2 + 0.01, D / 2 + 0.03, 0.6))
    return parts


def oven(W, H, D):
    return [
        (-W / 2, W / 2, 0, H, -D / 2, D / 2, 1.0),
        (-0.42 * W, 0.42 * W, 0.12 * H, 0.88 * H, D / 2, D / 2 + 0.01, 1.04),
        (-0.3 * W, 0.3 * W, 0.8 * H, 0.84 * H, D / 2 + 0.01, D / 2 + 0.03, 0.6),
    ]


def washer(W, H, D):
    door = 0.5 * min(W, H)
    return [
        (-W / 2, W / 2, 0, H, -D / 2, D / 2, 1.0),
        (-door / 2, door / 2, 0.5 * H - door / 2, 0.5 * H + door / 2, D / 2, D / 2 + 0.01, 0.55),
        (-W / 2 + 0.03, W / 2 - 0.03, 0.9 * H, 0.98 * H, D / 2, D / 2 + 0.01, 0.9),
    ]


def fireplace(W, H, D):
    return [
        (-W / 2, W / 2, 0, H, -D / 2, 0.3 * D, 1.0),
        (-0.25 * W, 0.25 * W, 0.04 * H, 0.54 * H, 0.2 * D, 0.3 * D + 0.01, 0.35),
        (-0.4 * W, 0.4 * W, 0, 0.06 * H, 0.3 * D, D / 2, 0.95),
        (-0.55 * W, 0.55 * W, 0.94 * H, 0.94 * H + 0.04, -D / 2, 0.58 * D, 1.0),
    ]


def stairs(W, H, D, rise_sign):
    n = int(clamp(round(H / STAIR_RISER), 2, 20))
    along_x = W > D
    run = (W if along_x else D) / n
    length = W if along_x else D
    parts = []
    for i in range(n):
        start = -length / 2 + i * run if rise_sign > 0 else length / 2 - (i + 1) * run
        height = (i + 1) * H / n
        if along_x:
            parts.append((start, start + run, 0, height, -D / 2, D / 2, 1.0 - 0.02 * (i % 2)))
        else:
            parts.append((-W / 2, W / 2, 0, height, start, start + run, 1.0 - 0.02 * (i % 2)))
    return parts


def stairs_rise_sign(vertices, centre, right, front, W, H, D, floor_y):
    if vertices is None or len(vertices) == 0:
        return 1
    along_x = W > D
    axis = right if along_x else front
    offset = vertices - centre
    x = offset @ right
    z = offset @ front
    inside = (np.abs(x) <= W / 2 + 0.05) & (np.abs(z) <= D / 2 + 0.05) & (vertices[:, 1] > floor_y + 0.02)
    if inside.sum() < 20:
        return 1
    s = offset[inside] @ axis
    y = vertices[inside, 1]
    covariance = float(np.mean((s - s.mean()) * (y - y.mean())))
    return 1 if covariance >= 0 else -1


def template(category, W, H, D, raised=False, rise_sign=1, measured=None):
    top = (measured or {}).get("top", H)
    if category == "sofa":
        return sofa(W, H, D, measured)
    if category == "chair":
        return chair(W, H, D, measured)
    if category == "table":
        return table(W, H, D, measured)
    if category == "bed":
        return bed(W, H, D, measured)
    if category == "storage":
        return storage(W, H, D, measured)
    if category == "television":
        return television(W, H, D, raised)
    if category == "toilet":
        return toilet(W, H, D)
    if category == "sink":
        return sink(W, H, D)
    if category == "bathtub":
        return bathtub(W, H, D)
    if category == "refrigerator":
        return refrigerator(W, top, D)
    if category == "stove":
        return stove(W, top, D)
    if category in ("oven", "dishwasher"):
        return oven(W, top, D)
    if category == "washerDryer":
        return washer(W, top, D)
    if category == "fireplace":
        return fireplace(W, H, D)
    if category == "stairs":
        return stairs(W, H, D, rise_sign)
    return [(-W / 2, W / 2, 0, H, -D / 2, D / 2, 1.0)]


def build_furniture(geometry, boxes, frames, mesh, skip_ids=()):
    placed = {}
    measured_report = []
    for box in boxes:
        if box.get("kind") != "object" or len(box.get("transform", [])) != 16 or id(box) in skip_ids:
            continue
        category = str(box.get("category", ""))
        centre, right, front, W, H, D = object_frame(box, frames)
        if min(W, D) < 0.03 or H < 0.02:
            continue
        if category == "stairs" and H < STAIRS_MIN_HEIGHT:
            continue
        bottom = float(centre[1] - H / 2)
        if abs(bottom - geometry.level) < SNAP_TO_FLOOR:
            bottom = geometry.level
        origin = np.array([centre[0], bottom, centre[2]])
        raised = bottom - geometry.level > 0.5
        rise = 1
        if category == "stairs":
            rise = stairs_rise_sign(mesh.sample if mesh is not None else None, centre, right, front, W, H, D, geometry.level)
        measured = plan3d_mesh.measure_box(mesh, centre, right, front, W, H, D, bottom, category)
        parts = None
        if category == "sofa":
            rectangles = plan3d_mesh.footprint_rectangles(mesh, centre, right, front, W, H, D, bottom)
            if rectangles:
                parts = sofa_pieces(rectangles, W, H, D, measured)
        if parts is None:
            parts = template(category, W, H, D, raised, rise, measured)
        colour = COLOURS.get(category, GENERIC)
        for part in parts:
            x0, x1, y0, y1, z0, z1, shade = part[:7]
            part_colour = DARK if shade <= 0.6 else colour
            part_shade = shade if shade > 0.6 else 1.0
            if len(part) > 7:
                geometry.rounded(origin, right, front, x0, x1, y0, y1, z0, z1, part_colour, part_shade, part[7])
            else:
                geometry.box(origin, right, front, x0, x1, y0, y1, z0, z1, part_colour, part_shade)
        placed[category] = placed.get(category, 0) + 1
        if measured:
            measured_report.append({"category": category, "box_height_m": round(H, 2), **{k: round(v, 2) for k, v in measured.items()}})
    return placed, measured_report


def cluster_stairs(boxes):
    clusters = []
    for box in boxes:
        if box.get("category") != "stairs" or len(box.get("transform", [])) != 16 or len(box.get("dimensions", [])) != 3:
            continue
        matrix = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        width, depth = float(box["dimensions"][0]), float(box["dimensions"][2])
        ax = matrix[:3, 0][[0, 2]]
        az = matrix[:3, 2][[0, 2]]
        centre = matrix[:3, 3][[0, 2]]
        corners = np.array([centre + ax * sx * width / 2 + az * sz * depth / 2 for sx, sz in ((-1, -1), (1, -1), (1, 1), (-1, 1))])
        for cluster in clusters:
            if np.linalg.norm(corners.mean(axis=0) - np.mean(cluster["corners"], axis=0)) < 1.5:
                cluster["corners"].extend(corners.tolist())
                cluster["boxes"].append(box)
                break
        else:
            clusters.append({"corners": corners.tolist(), "boxes": [box]})
    return clusters


def stair_blocks(L, Wd, steps, rise, run, direction, bottom):
    blocks = []
    for i in range(steps):
        start = -direction * L / 2 + direction * i * run
        z0, z1 = (start, start + run) if direction > 0 else (start - run, start)
        blocks.append((-Wd / 2, Wd / 2, bottom, -(i + 1) * rise, z0, z1, 1.0 - 0.03 * (i % 2)))
    return blocks


def stair_rails(L, Wd, blocked):
    parts = []
    posts = max(2, int(round(L / RAIL_SPACING)) + 1)
    for side in (-1, 1):
        if side in blocked:
            continue
        x = side * (Wd / 2 + 0.03)
        for k in range(posts):
            z = -L / 2 + k * L / (posts - 1)
            parts.append((x - 0.02, x + 0.02, 0, RAIL_HEIGHT, z - 0.02, z + 0.02, 1.0))
        parts.append((x - 0.025, x + 0.025, RAIL_HEIGHT - 0.04, RAIL_HEIGHT, -L / 2, L / 2, 1.0))
        parts.append((x - 0.015, x + 0.015, 0.45, 0.48, -L / 2, L / 2, 1.0))
    return parts


def hole_corners(centre, axis, across, L, Wd):
    return np.array([centre + across * sx * Wd / 2 + axis * sz * L / 2 for sx, sz in ((-1, -1), (1, -1), (1, 1), (-1, 1))])


def fit_stairs(boxes, outline, level, mesh):
    fits = []
    handled = set()
    if mesh is None:
        return fits, handled
    outer = [tuple(p) for p in (outline if signed_area(outline) > 0 else outline[::-1])]
    for cluster in cluster_stairs(boxes):
        top_of_boxes = max(float(b["transform"][13]) + float(b["dimensions"][1]) / 2 for b in cluster["boxes"])
        if top_of_boxes - level > 0.5:
            continue
        for b in cluster["boxes"]:
            handled.add(id(b))
        seed = np.mean(np.array(cluster["corners"]), axis=0)
        well = plan3d_mesh.stairwell(mesh, outline, level, seed)
        if well is None:
            fits.append({"skipped": "no stairwell found in the mesh"})
            continue
        centre, axis, across, L, Wd = well
        shrink = 0.0
        ring = None
        for _ in range(4):
            candidate = hole_corners(centre, axis, across, L - shrink, Wd - shrink)
            if hole_valid(outer, [tuple(p) for p in candidate]):
                ring = candidate
                L, Wd = L - shrink, Wd - shrink
                break
            shrink += 0.08
        if ring is None or L < 0.6 or Wd < 0.5:
            fits.append({"skipped": "the stairwell touches the room outline"})
            continue
        profile = plan3d_mesh.stairs_profile(mesh, centre, axis, across, L, Wd, level)
        drop = profile["drop"]
        steps = int(clamp(round(drop / STAIR_STEP), 4, 18))
        blocked = set()
        for sign in (-1, 1):
            point = np.array(centre) + across * sign * (Wd / 2 + 0.12)
            if plan3d_mesh.distance_to_outline(point[None, :], outline)[0] < 0.25:
                blocked.add(sign)
        fits.append({"centre": np.array(centre, dtype=np.float64), "axis": np.array(axis, dtype=np.float64), "across": np.array(across, dtype=np.float64), "length": float(L), "width": float(Wd), "drop": float(drop), "steps": steps, "direction": profile["direction"], "blocked": blocked, "ring": ring, "fitted": profile["fitted"]})
    return fits, handled


def stair_sides(L, Wd, drop, direction, wall=0.08):
    low_end = direction * L / 2
    return [
        (-Wd / 2 - wall, -Wd / 2, -drop, -0.005, -L / 2, L / 2, 0.9),
        (Wd / 2, Wd / 2 + wall, -drop, -0.005, -L / 2, L / 2, 0.9),
        (-Wd / 2, Wd / 2, -drop, -0.005, min(low_end, low_end + direction * wall), max(low_end, low_end + direction * wall), 0.9),
    ]


def build_stairs(geometry, boxes, outline, mesh):
    holes = []
    report = []
    fits, handled = fit_stairs(boxes, outline, geometry.level, mesh)
    for fit in fits:
        if "skipped" in fit:
            report.append(fit)
            continue
        centre, axis, across = fit["centre"], fit["axis"], fit["across"]
        L, Wd, drop, steps, direction, blocked = fit["length"], fit["width"], fit["drop"], fit["steps"], fit["direction"], fit["blocked"]
        rise, run = drop / steps, L / steps
        origin = np.array([centre[0], geometry.level, centre[1]])
        right = np.array([across[0], 0.0, across[1]])
        front = np.array([axis[0], 0.0, axis[1]])
        parts = stair_blocks(L, Wd, steps, rise, run, direction, -drop)
        side = stair_sides(L, Wd, drop, direction)
        colour = COLOURS.get("stairs", GENERIC)
        ring = fit["ring"]
        for x0, x1, y0, y1, z0, z1, shade in parts + side:
            geometry.box(origin, right, front, x0, x1, y0, y1, z0, z1, colour, shade)
        for x0, x1, y0, y1, z0, z1, shade in stair_rails(L, Wd, blocked):
            geometry.box(origin, right, front, x0, x1, y0, y1, z0, z1, RAIL, shade)
        holes.append(ring)
        report.append({"direction": "down", "drop_m": round(drop, 2), "steps": steps, "length_m": round(L, 2), "width_m": round(Wd, 2), "rails": 2 - len(blocked), "fit_from_mesh": fit["fitted"]})
    return holes, report, handled


def build_partitions(mesh, outline, level, height, boxes):
    walls = []
    if mesh is None:
        return walls
    obstacles = []
    for box in boxes:
        if box.get("kind") != "object" or len(box.get("transform", [])) != 16:
            continue
        m = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        w, h, d = (float(v) for v in box["dimensions"])
        obstacles.append((m[:3, 3], m[:3, 0], m[:3, 2], m[:3, 1], w, h, d))
    for a, b in plan3d_mesh.find_partitions(mesh, outline, level, height, obstacles):
        length = float(np.linalg.norm(b - a))
        direction = (b - a) / length
        near = plan3d_mesh.point_segment_distance(mesh.wall_vertices[:, [0, 2]], a, b) < 0.12
        heights = mesh.wall_vertices[near, 1] - level
        part_height = float(clamp(np.percentile(heights, 98), 1.0, height)) if len(heights) >= 30 else height
        centre = (a + b) / 2
        origin = np.array([centre[0], level, centre[1]])
        right = np.array([direction[0], 0.0, direction[1]])
        front = np.array([-direction[1], 0.0, direction[0]])
        group = Geometry(level, height)
        group.extras = {"wall": True, "partition": True}
        group.box(origin, right, front, -length / 2, length / 2, 0, part_height, -PARTITION_THICKNESS / 2, PARTITION_THICKNESS / 2, WALL_INNER)
        walls.append(group)
    return walls


def missed_openings(mesh, outline, level, height, boxes, known_by_edge):
    frames = edge_frames(outline)
    obstacles = []
    for box in boxes:
        if box.get("kind") != "object" or len(box.get("transform", [])) != 16:
            continue
        m = np.array(box["transform"], dtype=np.float64).reshape(4, 4).T
        w, h, d = (float(v) for v in box["dimensions"])
        obstacles.append((m[:3, 3], m[:3, 0], m[:3, 2], m[:3, 1], w, h, d))
    known = {k: [(s["u0"], s["u1"]) for s in spans] for k, spans in enumerate(known_by_edge)}
    found = plan3d_mesh.find_missed_openings(mesh, frames, level, height, known, obstacles)
    extra = {}
    for item in found:
        kind = "door" if item["bottom"] < 0.2 else "window"
        top = min(item["top"], DOOR_MAX_HEIGHT) if kind == "door" else min(item["top"], height - WINDOW_HEADROOM)
        bottom = 0.0 if kind == "door" else item["bottom"]
        if top - bottom < 0.5:
            continue
        extra.setdefault(item["edge"], []).append({"u0": item["u0"], "u1": item["u1"], "bottom": bottom, "top": top, "kind": kind})
    return extra, found


def segments_cross(p1, p2, p3, p4):
    def orient(a, b, c):
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])

    d1, d2 = orient(p3, p4, p1), orient(p3, p4, p2)
    d3, d4 = orient(p1, p2, p3), orient(p1, p2, p4)
    return ((d1 > 1e-9 and d2 < -1e-9) or (d1 < -1e-9 and d2 > 1e-9)) and ((d3 > 1e-9 and d4 < -1e-9) or (d3 < -1e-9 and d4 > 1e-9))


def point_in_polygon(point, polygon):
    x, y = point
    inside = False
    for i in range(len(polygon)):
        x0, y0 = polygon[i]
        x1, y1 = polygon[(i + 1) % len(polygon)]
        if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * (x1 - x0) / (y1 - y0):
            inside = not inside
    return inside


def hole_valid(outer, hole):
    if not all(point_in_polygon(p, outer) for p in hole):
        return False
    for i in range(len(hole)):
        a, b = hole[i], hole[(i + 1) % len(hole)]
        for j in range(len(outer)):
            if segments_cross(a, b, outer[j], outer[(j + 1) % len(outer)]):
                return False
    return True


def bridge_hole(outer, hole):
    best = None
    for i, h in enumerate(hole):
        for j, o in enumerate(outer):
            distance = (h[0] - o[0]) ** 2 + (h[1] - o[1]) ** 2
            if best is not None and distance >= best[0]:
                continue
            clear = True
            for k in range(len(outer)):
                if k in (j, (j - 1) % len(outer)):
                    continue
                if segments_cross(h, o, outer[k], outer[(k + 1) % len(outer)]):
                    clear = False
                    break
            if clear:
                for k in range(len(hole)):
                    if segments_cross(h, o, hole[k], hole[(k + 1) % len(hole)]):
                        clear = False
                        break
            if clear:
                best = (distance, i, j)
    if best is None:
        return outer
    _, i, j = best
    ring = hole[i:] + hole[:i] + [hole[i]]
    return outer[: j + 1] + ring + [outer[j]] + outer[j + 1:]


def polygon_with_holes(outline, holes):
    outer = [tuple(p) for p in (outline if signed_area(outline) > 0 else outline[::-1])]
    for hole in holes:
        ring = np.array(hole)
        ring = ring if signed_area(ring) < 0 else ring[::-1]
        outer = bridge_hole(outer, [tuple(p) for p in ring])
    return outer


def triangulate(outline):
    points = [tuple(p) for p in outline]
    index = list(range(len(points)))
    if signed_area(np.array(points)) < 0:
        index.reverse()
    triangles = []

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    def inside(p, a, b, c):
        return cross(a, b, p) >= -1e-12 and cross(b, c, p) >= -1e-12 and cross(c, a, p) >= -1e-12

    guard = 0
    while len(index) > 3 and guard < 20000:
        guard += 1
        clipped = False
        for i in range(len(index)):
            a, b, c = index[i - 1], index[i], index[(i + 1) % len(index)]
            if cross(points[a], points[b], points[c]) <= 1e-12:
                continue
            corners = (points[a], points[b], points[c])
            if any(inside(points[j], *corners) for j in index if j not in (a, b, c) and points[j] not in corners):
                continue
            triangles.append((a, b, c))
            index.pop(i)
            clipped = True
            break
        if not clipped:
            break
    if len(index) == 3:
        triangles.append(tuple(index))
    return triangles


def plank_tile(seed=7):
    rng = np.random.default_rng(seed)
    size = TILE_PIXELS
    rows = int(round(TILE_SIZE / PLANK_WIDTH))
    row_h = size // rows
    tile = np.zeros((size, size, 3), dtype=np.float64)
    for r in range(rows):
        y0, y1 = r * row_h, size if r == rows - 1 else (r + 1) * row_h
        cuts = sorted(set(int(c) for c in rng.integers(0, size, size=int(rng.integers(1, 3)))))
        bounds = [0] + cuts + [size]
        offset = int(rng.integers(0, size))
        for s0, s1 in zip(bounds[:-1], bounds[1:]):
            tint = rng.uniform(-0.045, 0.045)
            base = 0.84 * (1.0 + tint) * np.array([1.0, 0.995, 0.985])
            tile[y0:y1, s0:s1] = base
        tile[y0:y1] = np.roll(tile[y0:y1], offset, axis=1)
        grain = ndimage.gaussian_filter(rng.normal(0, 1, (y1 - y0, size)), sigma=(0.8, 14), mode="wrap")
        tile[y0:y1] *= (1.0 + 0.025 * grain / max(grain.std(), 1e-6))[:, :, None]
        tile[y0:y0 + 2] *= 0.88
    for r in range(rows):
        y0 = r * row_h
        row = tile[y0 + row_h // 2, :, 0]
        edges = np.nonzero(np.abs(np.diff(row, append=row[0])) > 0.015)[0]
        for e in edges:
            tile[y0:y0 + row_h, (e + 1) % size] *= 0.86
    return np.clip(tile, 0.0, 1.0)


def rasterise(outline_px, shape):
    image = Image.new("L", (shape[1], shape[0]), 0)
    ImageDraw.Draw(image).polygon([tuple(p) for p in outline_px], fill=255)
    return np.asarray(image) > 0


def shadow_field(geometry, bounds, cell):
    min_x, min_z, max_x, max_z = bounds
    cols = int(math.ceil((max_x - min_x) / cell)) + 1
    rows = int(math.ceil((max_z - min_z) / cell)) + 1
    ground_top = np.zeros((rows, cols), dtype=np.float32)
    raised_bottom = np.full((rows, cols), np.inf, dtype=np.float32)
    raised_top = np.zeros((rows, cols), dtype=np.float32)
    occupied = np.zeros((rows, cols), dtype=bool)
    for footprint, y0, y1 in geometry.footprints:
        pixels = (footprint - np.array([min_x, min_z])) / cell
        mask = rasterise(pixels, (rows, cols))
        if not mask.any():
            continue
        bottom, top = y0 - geometry.level, y1 - geometry.level
        if bottom <= 0.05:
            ground_top = np.where(mask, np.maximum(ground_top, top), ground_top)
            occupied |= mask
        else:
            raised_bottom = np.where(mask, np.minimum(raised_bottom, bottom), raised_bottom)
            raised_top = np.where(mask, np.maximum(raised_top, top), raised_top)
    azimuth = math.radians(SUN_AZIMUTH_DEG)
    direction = np.array([math.sin(azimuth), math.cos(azimuth)])
    tangent = math.tan(math.radians(SUN_ELEVATION_DEG))
    reach = int(min(160, math.ceil(geometry.height / tangent / cell)))
    shadow = np.zeros((rows, cols), dtype=bool)
    pad = reach + 2
    padded_ground = np.pad(ground_top, pad)
    padded_bottom = np.pad(raised_bottom, pad, constant_values=np.inf)
    padded_top = np.pad(raised_top, pad)
    for step in range(1, reach + 1):
        dx = int(round(direction[0] * step))
        dz = int(round(direction[1] * step))
        h = step * cell * tangent
        window = (slice(pad + dz, pad + dz + rows), slice(pad + dx, pad + dx + cols))
        shadow |= padded_ground[window] > h
        shadow |= (padded_bottom[window] <= h) & (padded_top[window] >= h)
    return shadow & ~occupied, occupied, cols, rows


def bake_floor(geometry, outline, openings_unused=None):
    margin = 0.1
    min_x, min_z = outline.min(axis=0) - margin
    max_x, max_z = outline.max(axis=0) + margin
    extent = max(max_x - min_x, max_z - min_z)
    res = max(0.01, extent / TEXTURE_MAX)
    shadow, occupied, _, _ = shadow_field(geometry, (min_x, min_z, max_x, max_z), SHADOW_CELL)
    width = int(math.ceil((max_x - min_x) / res))
    height = int(math.ceil((max_z - min_z) / res))
    scale = np.array([height / shadow.shape[0], width / shadow.shape[1]])
    soft = ndimage.zoom(shadow.astype(np.float32), tuple(scale), order=1)[:height, :width]
    soft = ndimage.gaussian_filter(soft, OBJECT_SHADOW_BLUR / res)
    occupancy = ndimage.zoom(occupied.astype(np.float32), tuple(scale), order=1)[:height, :width]
    ao = np.clip(ndimage.gaussian_filter(occupancy, 0.12 / res) * 1.8, 0.0, 1.0)
    ao = ao * (1.0 - occupancy)
    soft = np.pad(soft, ((0, max(0, height - soft.shape[0])), (0, max(0, width - soft.shape[1]))), mode="edge")[:height, :width]
    ao = np.pad(ao, ((0, max(0, height - ao.shape[0])), (0, max(0, width - ao.shape[1]))), mode="edge")[:height, :width]
    frames = edge_frames(outline)
    lengths = [(f[4], f[2]) for f in frames if f is not None]
    direction = max(lengths, key=lambda item: item[0])[1]
    angle = math.atan2(direction[1], direction[0])
    xs = min_x + (np.arange(width) + 0.5) * res
    zs = min_z + (np.arange(height) + 0.5) * res
    gx, gz = np.meshgrid(xs, zs)
    c, s = math.cos(angle), math.sin(angle)
    u = (gx * c + gz * s) / TILE_SIZE
    v = (-gx * s + gz * c) / TILE_SIZE
    tile = plank_tile()
    coords = np.stack([(v * TILE_PIXELS) % TILE_PIXELS, (u * TILE_PIXELS) % TILE_PIXELS])
    rgb = np.stack([ndimage.map_coordinates(tile[:, :, k], coords, order=1, mode="wrap") for k in range(3)], axis=-1)
    room = rasterise(((outline - np.array([min_x, min_z])) / res), (height, width))
    wall_distance = ndimage.distance_transform_edt(room) * res
    wall_ao = np.exp(-wall_distance / WALL_AO_REACH) * room
    shade = 1.0 - soft[:, :, None] * OBJECT_SHADOW[None, None, :] - ao[:, :, None] * AO_STRENGTH - wall_ao[:, :, None] * WALL_AO_STRENGTH
    rgb = np.clip(rgb * shade, 0.0, 1.0)
    image = Image.fromarray(np.round(rgb * 255).astype(np.uint8), "RGB")
    return image, (min_x, min_z, max_x, max_z), angle


def floor_group(geometry, outline, image, bounds, holes=()):
    min_x, min_z, max_x, max_z = bounds
    ring = polygon_with_holes(outline, holes) if len(holes) else [tuple(p) for p in outline]
    triangles = triangulate(ring)
    positions = np.array([[p[0], geometry.level, p[1]] for p in ring], dtype=np.float32)
    uvs = np.array([[(p[0] - min_x) / (max_x - min_x), (p[1] - min_z) / (max_z - min_z)] for p in ring], dtype=np.float32)
    normals = np.tile(np.array([0.0, 1.0, 0.0], dtype=np.float32), (len(ring), 1))
    indices = []
    for a, b, c in triangles:
        normal = np.cross(positions[b] - positions[a], positions[c] - positions[a])
        indices.extend((a, b, c) if normal[1] > 0 else (a, c, b))
    return positions, normals, uvs, np.array(indices, dtype=np.uint32), image


def pad4(data, fill=b"\0"):
    while len(data) % 4:
        data += fill
    return data


def write_plan_glb(path, structure, floor, quality=85, walls=None, extras=None):
    bin_data = bytearray()
    views, accessors, meshes, nodes, materials, images, textures = [], [], [], [], [], [], []

    def add_view(data, target=None):
        while len(bin_data) % 4:
            bin_data.append(0)
        view = {"buffer": 0, "byteOffset": len(bin_data), "byteLength": len(data)}
        if target:
            view["target"] = target
        bin_data.extend(data)
        views.append(view)
        return len(views) - 1

    def add_accessor(array, component, kind, target, bounds=False, normalized=False):
        data = np.ascontiguousarray(array)
        entry = {"bufferView": add_view(data.tobytes(), target), "componentType": component, "count": len(data), "type": kind}
        if normalized:
            entry["normalized"] = True
        if bounds:
            entry["min"] = data.min(axis=0).tolist()
            entry["max"] = data.max(axis=0).tolist()
        accessors.append(entry)
        return len(accessors) - 1

    plan_material = []

    def add_piece(arrays, name, node_extras=None):
        positions, normals, colours, indices = arrays
        if not plan_material:
            materials.append({"name": "plan", "pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0, "roughnessFactor": 1}})
            plan_material.append(len(materials) - 1)
        rgba = np.concatenate([np.round(colours * 255).astype(np.uint8), np.full((len(colours), 1), 255, dtype=np.uint8)], axis=1)
        attributes = {
            "POSITION": add_accessor(positions, 5126, "VEC3", 34962, bounds=True),
            "NORMAL": add_accessor(normals, 5126, "VEC3", 34962),
            "COLOR_0": add_accessor(rgba, 5121, "VEC4", 34962, normalized=True),
        }
        indices_16 = len(positions) < 65536
        index_array = indices.astype("<u2" if indices_16 else "<u4")
        primitive = {"attributes": attributes, "indices": add_accessor(index_array, 5123 if indices_16 else 5125, "SCALAR", 34963), "material": plan_material[0]}
        meshes.append({"primitives": [primitive]})
        node = {"mesh": len(meshes) - 1, "name": name}
        if node_extras:
            node["extras"] = node_extras
        nodes.append(node)

    for index, group in enumerate(walls or []):
        arrays = group.arrays()
        if arrays is not None:
            add_piece(arrays, f"wall{index}", group.extras)
    if structure is not None:
        add_piece(structure, "furniture")
    positions, normals, uvs, indices, image = floor
    stream = io.BytesIO()
    image.save(stream, format="JPEG", quality=quality)
    images.append({"bufferView": add_view(stream.getvalue()), "mimeType": "image/jpeg"})
    textures.append({"source": 0, "sampler": 0})
    attributes = {
        "POSITION": add_accessor(positions, 5126, "VEC3", 34962, bounds=True),
        "NORMAL": add_accessor(normals, 5126, "VEC3", 34962),
        "TEXCOORD_0": add_accessor(uvs, 5126, "VEC2", 34962),
    }
    materials.append({"name": "floor", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicFactor": 0, "roughnessFactor": 1}, "extensions": {"KHR_materials_unlit": {}}})
    meshes.append({"primitives": [{"attributes": attributes, "indices": add_accessor(indices.astype("<u2"), 5123, "SCALAR", 34963), "material": len(materials) - 1}]})
    nodes.append({"mesh": len(meshes) - 1, "name": "floor"})
    while len(bin_data) % 4:
        bin_data.append(0)
    scene = {"nodes": list(range(len(nodes)))}
    if extras:
        scene["extras"] = extras
    gltf = {
        "asset": {"version": "2.0", "generator": "vuuro plan3d"},
        "extensionsUsed": ["KHR_materials_unlit"],
        "scene": 0,
        "scenes": [scene],
        "nodes": nodes,
        "meshes": meshes,
        "materials": materials,
        "textures": textures,
        "images": images,
        "samplers": [{"magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071}],
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(bin_data)}],
    }
    text = pad4(json.dumps(gltf, separators=(",", ":")).encode("utf-8"), b" ")
    total = 12 + 8 + len(text) + 8 + len(bin_data)
    with open(path, "wb") as out:
        out.write(struct.pack("<III", 0x46546C67, 2, total))
        out.write(struct.pack("<II", len(text), 0x4E4F534A))
        out.write(text)
        out.write(struct.pack("<II", len(bin_data), 0x004E4942))
        out.write(bin_data)


def wall_height_from_mesh(vertices, outline, level):
    if vertices is None or len(vertices) == 0:
        return WALL_HEIGHT_DEFAULT
    sample = vertices[:: max(1, len(vertices) // 200000)]
    near = np.zeros(len(sample), dtype=bool)
    for frame in edge_frames(outline):
        if frame is None:
            continue
        a, _, direction, _, length = frame
        offset = sample[:, [0, 2]] - a
        t = offset @ direction
        perpendicular = np.abs(offset @ np.array([-direction[1], direction[0]]))
        near |= (t >= 0) & (t <= length) & (perpendicular < 0.3)
    heights = sample[near & (sample[:, 1] > level + 0.1), 1] - level
    if len(heights) < 200:
        return WALL_HEIGHT_DEFAULT
    return float(clamp(np.percentile(heights, 98), WALL_HEIGHT_MIN, WALL_HEIGHT_MAX))


def plan_from_boxes(boxes, vertices=None, height=None, thickness=WALL_THICKNESS, wall_vertices=None, mesh=None, path=None):
    floors = [b for b in boxes if b.get("kind") == "floor" and len(b.get("corners") or []) >= 3]
    if not floors:
        raise ValueError("the capture has no floor polygon in roomplan_boxes.json, so there is nothing to build walls from")
    boxes, rooms_left_out = boxes_of_room(boxes, floors[0])
    corners = np.array(floors[0]["corners"], dtype=np.float64)
    outline = clean_outline(corners[:, [0, 2]])
    if len(outline) < 3:
        raise ValueError("the floor polygon has fewer than three distinct corners")
    outline, pockets = close_wall_pockets(outline, boxes)
    level = float(np.median(corners[:, 1]))
    if mesh is not None:
        vertices = mesh.vertices
        wall_vertices = mesh.wall_vertices
    wall_height = height if height is not None else wall_height_from_mesh(wall_vertices if wall_vertices is not None else vertices, outline, level)
    geometry = Geometry(level, wall_height)
    frames = edge_frames(outline)
    openings = opening_boxes(boxes)
    extra_spans = {}
    missed = []
    if mesh is not None:
        known = assign_openings(frames, openings, level, wall_height)
        extra_spans, missed = missed_openings(mesh, outline, level, wall_height, boxes, known)
    profiles = wall_profiles(wall_vertices if wall_vertices is not None else vertices, outline, level)
    wall_groups, glass, _ = build_walls(geometry, outline, openings, thickness, extra_spans, profiles)
    wall_groups.extend(build_partitions(mesh, outline, level, wall_height, boxes))
    holes, stair_report, handled = build_stairs(geometry, boxes, outline, mesh)
    placed, measured = build_furniture(geometry, boxes, frames, mesh, handled)
    image, bounds, angle = bake_floor(geometry, outline)
    floor = floor_group(geometry, outline, image, bounds, holes)
    geometry.wall_groups = wall_groups
    geometry.scene_extras = {"plan": True}
    marks = plane_fill.room_marks(boxes)
    if marks:
        geometry.scene_extras["rooms"] = marks
    if path:
        geometry.scene_extras["path"] = path["points"]
        geometry.scene_extras["path_total"] = path["total"]
    report = {
        "wall_height_m": round(wall_height, 2),
        "wall_heights_m": [[round(min(q[1] for q in pr), 2), round(max(q[1] for q in pr), 2)] if pr else None for pr in profiles],
        "wall_thickness_m": thickness,
        "floor_corners": int(len(outline)),
        "thick_wall_pockets": [round(abs(signed_area(p)), 2) for p in pockets],
        "windows_with_glass": glass,
        "walls": len([g for g in wall_groups if not (g.extras or {}).get("partition")]),
        "partitions": len([g for g in wall_groups if (g.extras or {}).get("partition")]),
        "missed_openings": [{"edge": m["edge"], "u0": round(m["u0"], 2), "u1": round(m["u1"], 2), "bottom": round(m["bottom"], 2), "top": round(m["top"], 2)} for m in missed],
        "furniture": placed,
        "measured_heights": measured,
        "stairs": stair_report,
        "path_points": len(path["points"]) if path else 0,
        "plank_angle_deg": round(math.degrees(angle), 1),
        "floor_texture": list(image.size),
        "rooms_left_out": rooms_left_out,
    }
    return geometry, floor, report


def boxes_of_room(boxes, floor):
    room = floor.get("room")
    if room is None:
        return boxes, 0
    others = {b.get("room") for b in boxes if b.get("room") is not None and b.get("room") != room}
    return [b for b in boxes if b.get("room") is None or b.get("room") == room], len(others)


def read_boxes(zip_path):
    with zipfile.ZipFile(zip_path) as archive:
        names = {i.filename for i in archive.infolist() if not i.is_dir()}
        prefix = photo_model.capture_prefix(names)
        raw = archive.read(prefix + "roomplan_boxes.json") if prefix + "roomplan_boxes.json" in names else b"[]"
    boxes = json.loads(raw)
    return boxes if isinstance(boxes, list) else []


def read_path(zip_path):
    points = []
    with zipfile.ZipFile(zip_path) as archive:
        names = {i.filename for i in archive.infolist() if not i.is_dir()}
        prefix = photo_model.capture_prefix(names)
        frame_names = sorted(n for n in names if n.startswith(prefix + "frames/") and n.endswith(".json"))
        for name in frame_names:
            try:
                meta = json.loads(archive.read(name))
                transform = meta.get("camera_transform", [])
                if len(transform) != 16:
                    continue
                matrix = np.array(transform, dtype=np.float64).reshape(4, 4).T
                forward = -matrix[:3, 2]
                norm = float(np.hypot(forward[0], forward[2]))
                fx, fz = (forward[0] / norm, forward[2] / norm) if norm > 1e-6 else (0.0, 1.0)
                points.append([int(meta.get("index", len(points))), round(float(matrix[0, 3]), 3), round(float(matrix[1, 3]), 3), round(float(matrix[2, 3]), 3), round(float(fx), 3), round(float(fz), 3)])
            except (ValueError, KeyError):
                continue
    points.sort(key=lambda p: p[0])
    total = len(points)
    if total == 0:
        return None
    if total > PATH_LIMIT:
        keep = np.unique(np.round(np.linspace(0, total - 1, PATH_LIMIT)).astype(int))
        points = [points[i] for i in keep]
    return {"points": points, "total": total}


def unpack_mesh(zip_path, work):
    with zipfile.ZipFile(zip_path) as archive:
        infos = [i for i in archive.infolist() if not i.is_dir()]
        names = {i.filename for i in infos}
        prefix = photo_model.capture_prefix(names)
        target = os.path.join(work, "mesh")
        os.makedirs(target, exist_ok=True)
        for info in infos:
            if not info.filename.startswith(prefix + "mesh/") or not photo_model.safe_name(info.filename):
                continue
            relative = info.filename[len(prefix + "mesh/"):]
            if not relative:
                continue
            destination = os.path.join(target, *relative.split("/"))
            if os.path.isfile(destination) and os.path.getsize(destination) == info.file_size:
                continue
            os.makedirs(os.path.dirname(destination), exist_ok=True)
            with archive.open(info) as source, open(destination, "wb") as sink:
                sink.write(source.read())
    return target


def default_paths(zip_path):
    base = os.path.splitext(os.path.abspath(zip_path))[0]
    return base + "-3d-plan.glb", base + "-plan-work"


def build(zip_path, out=None, work=None, use_mesh=True, log=print):
    default_out, default_work = default_paths(zip_path)
    out = os.path.abspath(out or default_out)
    work = os.path.abspath(work or default_work)
    boxes = read_boxes(zip_path)
    mesh = None
    path = read_path(zip_path)
    if use_mesh:
        mesh_folder = unpack_mesh(zip_path, work)
        vertices, faces, classes = texture_capture.load_mesh(mesh_folder)
        mesh = plan3d_mesh.MeshData(vertices, faces, classes)
        log(f"mesh with {len(vertices)} points read for the heights, stairs, partitions and openings")
        if boxes:
            boxes, aligned = plane_fill.align_boxes(boxes, vertices, faces)
            if aligned.get("boxes_aligned"):
                log("the room layout was lined up with the mesh before building the plan")
    geometry, floor, report = plan_from_boxes(boxes, mesh=mesh, path=path)
    if report.get("rooms_left_out"):
        log(f"{report['rooms_left_out']} other room(s) in this capture are left out of this plan, it shows the first room only")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    part = out + ".part"
    try:
        write_plan_glb(part, geometry.arrays(), floor, walls=geometry.wall_groups, extras=geometry.scene_extras)
        size = os.path.getsize(part)
        if size > MAX_GLB_BYTES:
            raise ValueError(f"the 3D plan is {size // 1024} KB, over the {MAX_GLB_BYTES // 1024} KB limit")
        problem = photo_model.glb_problem(part)
        if problem is not None:
            raise ValueError("the 3D plan came out unusable: " + problem)
        os.replace(part, out)
    finally:
        if os.path.exists(part):
            os.remove(part)
    report.update({"glb": out, "glb_bytes": os.path.getsize(out)})
    with open(os.path.splitext(out)[0] + ".json", "w", encoding="utf-8") as handle:
        json.dump(report, handle, indent=2)
    return report


def upload_plan(glb_path, base_url, session_id, token, timeout=120):
    with open(glb_path, "rb") as handle:
        data = handle.read()
    url = f"{base_url.rstrip('/')}/scan-sessions/{urllib.parse.quote(session_id, safe='')}/lidar-plan"
    request = urllib.request.Request(url, data=data, method="POST", headers={"Content-Type": "model/gltf-binary", "X-Scan-Access-Token": token})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        detail = error.read().decode("utf-8", "replace")[:300]
        raise ValueError(f"the Scan Service answered HTTP {error.code}: {detail}")
    except urllib.error.URLError as error:
        raise ValueError(f"could not reach {url}: {error.reason}")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build the 3D plan (schematic dollhouse) from a capture zip exported by the app.")
    parser.add_argument("zip")
    parser.add_argument("--out")
    parser.add_argument("--work")
    parser.add_argument("--no-mesh", action="store_true")
    parser.add_argument("--upload", metavar="URL", help="Scan Service address to send the plan to, for example https://scan.vuuro.com")
    parser.add_argument("--session", help="session id of the scan, needed with --upload")
    parser.add_argument("--token", help="access token of the session; the VUURO_SCAN_TOKEN environment variable is used when this is left out")
    args = parser.parse_args(argv)
    token = args.token or os.environ.get("VUURO_SCAN_TOKEN", "")
    if args.upload and (not args.session or not token):
        print("3D plan failed: --upload needs --session and a token (--token or VUURO_SCAN_TOKEN)", file=sys.stderr)
        return 2
    try:
        report = build(args.zip, args.out, args.work, use_mesh=not args.no_mesh)
    except (ValueError, photo_model.CaptureZipError, OSError, zipfile.BadZipFile) as error:
        print(f"3D plan failed: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    print(f"3D plan written to {report['glb']}")
    if args.upload:
        try:
            answer = upload_plan(report["glb"], args.upload, args.session, token)
        except (ValueError, OSError) as error:
            print(f"3D plan upload failed: {error}", file=sys.stderr)
            return 1
        print(f"3D plan sent: {answer.get('lidar_model', {}).get('plan_url', 'stored')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
