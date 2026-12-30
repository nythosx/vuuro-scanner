import io
import json
import math
import os
import shutil
import struct
import tempfile
import unittest

import numpy as np
from PIL import Image

import texture_capture as tc

HALF = np.array([2.0, 1.25, 1.5])
CENTRE = np.array([0.0, 1.25, 0.0])


def colour_at(points):
    scaled = points * 2 + 0.25
    checker = np.floor(scaled).sum(axis=1) % 2
    red = 0.25 + 0.5 * checker
    green = 0.3 + 0.4 * (points[:, 1] / 2.5)
    blue = 0.3 + 0.2 * ((points[:, 0] + 2) / 4)
    return np.stack([red, green, blue], axis=1)


def box_mesh(step=0.25):
    vertices, faces = [], []

    def plane(origin, du, dv, nu, nv):
        base = len(vertices)
        for j in range(nv + 1):
            for i in range(nu + 1):
                vertices.append(origin + du * (i / nu) + dv * (j / nv))
        for j in range(nv):
            for i in range(nu):
                a = base + j * (nu + 1) + i
                b, c, d = a + 1, a + nu + 1, a + nu + 2
                faces.extend([(a, b, d), (a, d, c)])

    lo = CENTRE - HALF
    size = HALF * 2
    nx, ny, nz = (int(round(s / step)) for s in size)
    ex, ey, ez = np.array([size[0], 0, 0]), np.array([0, size[1], 0]), np.array([0, 0, size[2]])
    plane(lo, ex, ez, nx, nz)
    plane(lo + ey, ex, ez, nx, nz)
    plane(lo, ex, ey, nx, ny)
    plane(lo + ez, ex, ey, nx, ny)
    plane(lo, ez, ey, nz, ny)
    plane(lo + ex, ez, ey, nz, ny)
    return np.array(vertices, dtype=np.float32), np.array(faces, dtype=np.uint32)


def pose(yaw, position):
    c, s = math.cos(yaw), math.sin(yaw)
    matrix = np.eye(4)
    matrix[:3, :3] = [[c, 0, s], [0, 1, 0], [-s, 0, c]]
    matrix[:3, 3] = position
    return matrix


def render(matrix, width, height, fx, cx, cy):
    u, v = np.meshgrid(np.arange(width) + 0.5, np.arange(height) + 0.5)
    rays = np.stack([(u - cx) / fx, -(v - cy) / fx, -np.ones_like(u)], axis=-1).reshape(-1, 3)
    world = rays @ matrix[:3, :3].T
    origin = matrix[:3, 3]
    t = np.full(len(world), np.inf)
    for axis in range(3):
        d = world[:, axis]
        with np.errstate(divide="ignore", invalid="ignore"):
            for bound in (CENTRE[axis] - HALF[axis], CENTRE[axis] + HALF[axis]):
                candidate = (bound - origin[axis]) / d
                t = np.where((candidate > 1e-6) & (candidate < t), candidate, t)
    points = origin + world * t[:, None]
    image = (colour_at(points).reshape(height, width, 3) * 255).astype(np.uint8)
    depth = (t * 1000).astype(np.uint16).reshape(height, width)
    return image, depth


def write_capture(root, frames=8, width=320, height=240, fx=200.0):
    mesh = os.path.join(root, "mesh")
    os.makedirs(mesh)
    vertices, faces = box_mesh()
    vertices.astype("<f4").tofile(os.path.join(mesh, "anchor_0000.vertices"))
    faces.astype("<u4").tofile(os.path.join(mesh, "anchor_0000.faces"))
    anchors = {"anchors": [{"file_stem": "anchor_0000", "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1], "vertex_count": len(vertices), "face_count": len(faces)}]}
    with open(os.path.join(mesh, "anchors.json"), "w") as handle:
        json.dump(anchors, handle)
    frame_dir = os.path.join(root, "frames")
    os.makedirs(frame_dir)
    for index in range(frames):
        for tilt, name in ((0.0, "a"), (-0.9, "b"), (0.9, "c")):
            matrix = pose(index * 2 * math.pi / frames, CENTRE + np.array([0.3 * math.cos(index), 0.0, 0.3 * math.sin(index)]))
            pitch = np.eye(4)
            pitch[:3, :3] = [[1, 0, 0], [0, math.cos(tilt), -math.sin(tilt)], [0, math.sin(tilt), math.cos(tilt)]]
            matrix = matrix @ pitch
            image, depth = render(matrix, width, height, fx, width / 2, height / 2)
            stem = f"frame_{index:04d}{name}"
            Image.fromarray(image).save(os.path.join(frame_dir, stem + ".png"))
            dw, dh = width // 4, height // 4
            depth[::4, ::4][:dh, :dw].astype("<u2").tofile(os.path.join(frame_dir, stem + ".depth"))
            meta = {
                "index": index * 3 + "abc".index(name),
                "image": stem + ".png",
                "image_width": width,
                "image_height": height,
                "camera_transform": matrix.T.reshape(-1).tolist(),
                "intrinsics_fx_fy_cx_cy": [fx, fx, width / 2, height / 2],
                "depth": stem + ".depth",
                "depth_width": dw,
                "depth_height": dh,
                "blur_px_estimate": 1.0,
            }
            with open(os.path.join(frame_dir, stem + ".json"), "w") as handle:
                json.dump(meta, handle)
    return vertices, faces


def read_glb(path):
    with open(path, "rb") as handle:
        data = handle.read()
    magic, version, total = struct.unpack_from("<III", data, 0)
    assert magic == 0x46546C67 and version == 2 and total == len(data)
    json_length, _ = struct.unpack_from("<II", data, 12)
    gltf = json.loads(data[20:20 + json_length])
    bin_start = 20 + json_length + 8
    return gltf, data[bin_start:]


def read_corners(gltf, binary, primitive, name):
    kinds = {5126: "<f4", 5123: "<u2", 5125: "<u4", 5121: "u1"}
    widths = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}

    def read(index):
        accessor = gltf["accessors"][index]
        view = gltf["bufferViews"][accessor["bufferView"]]
        dtype = np.dtype(kinds[accessor["componentType"]])
        start = view["byteOffset"] + accessor.get("byteOffset", 0)
        values = np.frombuffer(binary[start:start + accessor["count"] * widths[accessor["type"]] * dtype.itemsize], dtype=dtype).reshape(accessor["count"], -1)
        if accessor.get("normalized"):
            return values.astype(np.float64) / np.iinfo(dtype).max
        return values.astype(np.float64)

    values = read(primitive["attributes"][name])
    if "indices" in primitive:
        values = values[read(primitive["indices"]).reshape(-1).astype(np.int64)]
    return values


class TextureCaptureTests(unittest.TestCase):
    def test_blurry_photos_lose_to_sharp_ones(self):
        self.assertEqual(tc.blur_penalty(None), 1.0)
        self.assertEqual(tc.blur_penalty(float("nan")), 1.0)
        self.assertAlmostEqual(tc.blur_penalty(0.0), 1.0)
        self.assertAlmostEqual(tc.blur_penalty(6.0), 16.0)
        self.assertAlmostEqual(tc.blur_penalty(12.0), 625.0)
        self.assertGreater(tc.blur_penalty(13.4), 625.0)

    def test_blur_is_measured_against_a_1920_wide_photo(self):
        self.assertAlmostEqual(tc.reference_blur(12.0, 3840), 6.0)
        self.assertAlmostEqual(tc.reference_blur(5.0, 1920), 5.0)
        self.assertIsNone(tc.reference_blur(None, 1920))
        self.assertIsNone(tc.reference_blur(float("nan"), 1920))
        self.assertAlmostEqual(tc.reference_blur(5.0, 0), 5.0)

    def test_a_high_res_photo_with_the_same_real_blur_wins_over_a_normal_one(self):
        corners = np.array([[[-0.2, -0.2, -2.0], [0.2, -0.2, -2.0], [0.0, 0.2, -2.0]]])
        normals = np.array([[0.0, 0.0, 1.0]])

        def frame(width, height, fx, blur):
            return {"pose": np.eye(4), "view": np.eye(4), "fx": fx, "fy": fx, "cx": width / 2, "cy": height / 2, "width": width, "height": height, "blur": tc.reference_blur(blur, width), "depth": None}

        normal = tc.score_faces(corners, normals, frame(1920, 1440, 1330.0, 4.0))
        high = tc.score_faces(corners, normals, frame(4032, 3024, 2793.0, 4.0 * 4032 / 1920))
        self.assertTrue(np.isfinite(normal[0]) and np.isfinite(high[0]))
        self.assertLess(high[0], normal[0])

    def test_a_photo_measured_soft_costs_more_and_a_sharp_one_nothing_extra(self):
        self.assertEqual(tc.soft_penalty(None), 1.0)
        self.assertEqual(tc.soft_penalty(float("nan")), 1.0)
        self.assertAlmostEqual(tc.soft_penalty(1.0), 1.0)
        self.assertAlmostEqual(tc.soft_penalty(1.4), 1.0)
        self.assertAlmostEqual(tc.soft_penalty(0.5), 4.0)
        self.assertAlmostEqual(tc.soft_penalty(0.05), 25.0)

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-texture-")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_the_report_counts_measured_sharpness_and_skipping_is_off_by_default(self):
        write_capture(self.root)
        report = tc.texture_capture(self.root, os.path.join(self.root, "model.glb"), log=lambda _: None)
        self.assertGreater(report["photos_with_measured_sharpness"], 0)
        self.assertNotIn("blurry_photos_left_out", report)
        skipped = tc.texture_capture(self.root, os.path.join(self.root, "model2.glb"), log=lambda _: None, skip_blurry=True)
        self.assertEqual(skipped["blurry_photos_left_out"], 0)

    def test_the_photo_model_shows_the_colours_of_the_room(self):
        write_capture(self.root)
        out = os.path.join(self.root, "model.glb")
        report = tc.texture_capture(self.root, out, log=lambda _: None)
        self.assertGreater(report["faces_in_photo"] + report["faces_filled"], 0.8 * report["triangles"])
        gltf, binary = read_glb(out)
        pages = []
        for image in gltf["images"]:
            view = gltf["bufferViews"][image["bufferView"]]
            pages.append(np.asarray(Image.open(io.BytesIO(binary[view["byteOffset"]:view["byteOffset"] + view["byteLength"]])).convert("RGB"), dtype=np.float32) / 255)
        errors = []
        for primitive in gltf["meshes"][0]["primitives"]:
            material = gltf["materials"][primitive["material"]]
            texture = material["pbrMetallicRoughness"].get("baseColorTexture")
            if texture is None:
                continue
            page = pages[gltf["textures"][texture["index"]]["source"]]

            positions = read_corners(gltf, binary, primitive, "POSITION").reshape(-1, 3, 3)
            uvs = read_corners(gltf, binary, primitive, "TEXCOORD_0").reshape(-1, 3, 2)
            tints = read_corners(gltf, binary, primitive, "COLOR_0")[:, :3].reshape(-1, 3, 3)
            centre = positions.mean(axis=1)
            uv = uvs.mean(axis=1)
            h, w = page.shape[:2]
            x = np.clip((uv[:, 0] * w).astype(int), 0, w - 1)
            y = np.clip((uv[:, 1] * h).astype(int), 0, h - 1)
            shown = page[y, x] * tints.mean(axis=1)
            inner = (np.abs(((centre * 2 + 0.25) % 1) - 0.5) < 0.3).all(axis=1)
            errors.append(np.abs(shown[inner] - colour_at(centre[inner])).max(axis=1))
        errors = np.concatenate(errors)
        self.assertGreater(len(errors), 100)
        self.assertLess(np.median(errors), 0.06)
        self.assertLess(np.percentile(errors, 90), 0.15)

    def test_a_loose_piece_away_from_the_room_is_left_out(self):
        vertices, faces = box_mesh(step=0.1)
        far = vertices[:4] + np.array([10, 10, 10], dtype=np.float32)
        all_vertices = np.concatenate([vertices, far]).astype(np.float64)
        all_faces = np.concatenate([faces, np.array([[len(vertices), len(vertices) + 1, len(vertices) + 2]], dtype=np.uint32)]).astype(np.int64)
        keep = tc.loose_keep(all_vertices, all_faces)
        self.assertTrue(keep[:-1].all())
        self.assertFalse(keep[-1])

    def test_a_small_patch_of_a_nearly_as_good_photo_joins_its_neighbours(self):
        count = 20
        slots = np.full((count, tc.MAX_LABELS), -1)
        costs = np.full((count, tc.MAX_LABELS), np.inf)
        for face in range(count):
            slots[face, :2] = [0, 1]
            costs[face, :2] = [1.2, 1.0] if 5 <= face <= 7 else [1.0, 2.0]
        src = np.array([f for f in range(count - 1)] + [f + 1 for f in range(count - 1)])
        dst = np.array([f + 1 for f in range(count - 1)] + [f for f in range(count - 1)])
        self.assertEqual(tc.solve_labels(slots, costs, src, dst).tolist(), [0] * count)
        costs[5:8, 0] = 3.0
        expected = [0] * count
        expected[5:8] = [1, 1, 1]
        self.assertEqual(tc.solve_labels(slots, costs, src, dst).tolist(), expected)

    def test_neighbours_share_an_edge(self):
        faces = np.array([[0, 1, 2], [1, 3, 2], [2, 3, 4], [5, 6, 0]])
        src, dst = tc.edge_neighbours(faces)
        pairs = set(zip(src.tolist(), dst.tolist()))
        self.assertEqual(pairs, {(0, 1), (1, 0), (1, 2), (2, 1)})

    def test_charts_join_neighbours_with_the_same_photo(self):
        labels = np.array([0, 0, 1, 1, 0, -1])
        src = np.array([0, 1, 2, 3, 4, 1, 2, 3, 4, 5])
        dst = np.array([1, 2, 3, 4, 5, 0, 1, 2, 3, 4])
        chart = tc.charts(labels, src, dst)
        self.assertEqual(chart[0], chart[1])
        self.assertEqual(chart[2], chart[3])
        self.assertNotEqual(chart[1], chart[2])
        self.assertNotEqual(chart[4], chart[0])

    def test_parts_are_packed_without_overlap(self):
        rects = [(i % 5, 0, 0, 300 + 37 * (i % 7), 200 + 53 * (i % 4)) for i in range(60)]
        (placements, heights), scale = tc.plan_atlas(rects, 4)
        self.assertEqual(scale, 1)
        for i, a in enumerate(placements):
            self.assertLessEqual(a[1] + a[3], tc.PAGE)
            self.assertLessEqual(a[2] + a[4], heights[a[0]])
            for b in placements[i + 1:]:
                if a[0] == b[0]:
                    apart = a[1] + a[3] <= b[1] or b[1] + b[3] <= a[1] or a[2] + a[4] <= b[2] or b[2] + b[4] <= a[2]
                    self.assertTrue(apart)




class SeamBlendTest(unittest.TestCase):
    def chains(self, length=6):
        nodes = 2 * length
        rows, cols = [], []
        for side in range(2):
            for i in range(length - 1):
                a, b = side * length + i, side * length + i + 1
                rows += [a, b]
                cols += [b, a]
        adjacency = tc.csr_matrix((np.ones(len(rows)), (rows, cols)), shape=(nodes, nodes))
        vertex = np.r_[np.arange(length), np.arange(length - 1, 2 * length - 1)]
        return adjacency, vertex

    def test_two_photos_meet_halfway_at_the_seam_and_the_change_fades_inward(self):
        adjacency, vertex = self.chains(12)
        level = np.r_[np.zeros((12, 3)), np.full((12, 3), 0.4)]
        blend = tc.seam_blend(level, vertex, adjacency, np.ones(24, dtype=bool))
        self.assertAlmostEqual(blend[11, 0], 0.2, places=6)
        self.assertAlmostEqual(blend[12, 0], -0.2, places=6)
        self.assertTrue(np.all(np.diff(blend[:12, 0]) > 0))
        self.assertLess(abs(blend[0, 0]), 0.05)
        self.assertLess(abs(blend[23, 0]), 0.05)

    def test_a_seam_with_matching_colours_is_left_alone(self):
        adjacency, vertex = self.chains()
        level = np.full((12, 3), 0.3)
        self.assertTrue(np.allclose(tc.seam_blend(level, vertex, adjacency, np.ones(12, dtype=bool)), 0))

    def test_a_washed_out_side_is_not_used_at_the_seam(self):
        adjacency, vertex = self.chains()
        level = np.r_[np.zeros((6, 3)), np.full((6, 3), 0.4)]
        good = np.ones(12, dtype=bool)
        good[6] = False
        self.assertTrue(np.allclose(tc.seam_blend(level, vertex, adjacency, good), 0))



class GainMapTest(unittest.TestCase):
    def test_the_gain_follows_the_corners_across_the_pixels(self):
        points = np.array([[0.0, 0.0], [40.0, 0.0], [0.0, 40.0], [40.0, 40.0]])
        offsets = np.array([[0.0] * 3, [0.4] * 3, [0.0] * 3, [0.4] * 3])
        gain = tc.gain_map(points, offsets, 41, 41)
        self.assertEqual(gain.shape, (41, 41, 3))
        self.assertLess(abs(gain[20, 2, 0]), 0.05)
        self.assertLess(abs(gain[20, 38, 0] - 0.4), 0.05)
        self.assertLess(abs(gain[20, 20, 0] - 0.2), 0.05)

    def test_one_gain_everywhere_when_the_corners_agree(self):
        points = np.array([[0.0, 0.0], [9.0, 0.0], [0.0, 9.0]])
        gain = tc.gain_map(points, np.full((3, 3), 0.25), 10, 10)
        self.assertTrue(np.allclose(gain, 0.25))

    def test_pixels_outside_every_triangle_take_the_nearest_gain(self):
        points = np.array([[0.0, 0.0], [10.0, 0.0], [0.0, 10.0]])
        offsets = np.array([[0.0] * 3, [0.3] * 3, [0.0] * 3])
        gain = tc.gain_map(points, offsets, 30, 30)
        self.assertTrue(np.isfinite(gain).all())
        self.assertLess(abs(gain[2, 29, 0] - 0.3), 0.05)


class PlainFloorTest(unittest.TestCase):
    def test_floor_levels_come_from_the_floor_boxes(self):
        boxes = [{"kind": "floor", "corners": [[0, -1.5, 0], [1, -1.5, 0], [1, -1.5, 1]]}, {"kind": "wall", "corners": [[0, 0, 0]] * 3}, {"kind": "floor", "corners": []}]
        self.assertEqual(tc.floor_levels(boxes).tolist(), [-1.5])
        self.assertEqual(len(tc.floor_levels([])), 0)

    def test_only_flat_faces_at_floor_height_count_as_floor(self):
        centroids = np.array([[0, -1.5, 0], [0, -1.47, 0], [0, -0.8, 0], [0, -1.5, 0]], dtype=float)
        normals = np.array([[0, 1, 0], [0, 1, 0], [0, 1, 0], [1, 0, 0]], dtype=float)
        level_of = tc.floor_level_of(centroids, normals, np.array([-1.5]))
        self.assertEqual(level_of.tolist(), [0, 0, -1, -1])
        self.assertEqual(tc.floor_level_of(centroids, normals, np.array([])).tolist(), [-1] * 4)

    def test_each_floor_gets_the_median_of_its_photographed_faces(self):
        level_of = np.array([0, 0, 0, 0, 1, 1, -1])
        seen = np.array([True, True, True, False, True, False, True])
        colours = np.array([[0.5] * 3, [0.6] * 3, [0.9] * 3, [0.0] * 3, [0.3] * 3, [1.0] * 3, [0.1] * 3])
        medians = tc.plain_floor_colours(level_of, seen, colours)
        self.assertEqual(sorted(medians), [0, 1])
        self.assertAlmostEqual(float(medians[0][0]), 0.6)
        self.assertAlmostEqual(float(medians[1][0]), 0.3)
        self.assertEqual(tc.plain_floor_colours(np.array([0, 0]), np.array([False, False]), np.zeros((2, 3))), {})


class SteadyFramesTest(unittest.TestCase):
    def frames(self, moves):
        return [{"index": i, "m_s": m, "deg_s": d} for i, (m, d) in enumerate(moves)]

    def test_frames_after_a_jump_are_left_out_when_most_came_before(self):
        frames = self.frames([(0.1, 5)] * 5 + [(9.7, 535)] + [(0.1, 5)] * 2)
        kept, dropped = tc.steady_frames(frames)
        self.assertEqual([f["index"] for f in kept], [0, 1, 2, 3, 4])
        self.assertEqual(dropped, 3)

    def test_frames_before_a_jump_are_left_out_when_most_came_after(self):
        frames = self.frames([(0.1, 5)] * 2 + [(0.2, 400)] + [(0.1, 5)] * 4)
        kept, dropped = tc.steady_frames(frames)
        self.assertEqual([f["index"] for f in kept], [2, 3, 4, 5, 6])
        self.assertEqual(dropped, 2)

    def test_a_steady_capture_keeps_every_frame(self):
        frames = self.frames([(1.0, 99)] * 6)
        self.assertEqual(tc.steady_frames(frames), (frames, 0))

    def test_a_small_position_fix_is_not_a_jump(self):
        frames = self.frames([(0.1, 5)] * 3 + [(4.0, 5)] + [(0.1, 5)] * 3)
        self.assertEqual(tc.steady_frames(frames), (frames, 0))

    def test_cached_scores_from_another_photo_list_are_not_used(self):
        path = os.path.join(tempfile.mkdtemp(), "scores.npz")
        np.savez(path, slots=np.zeros(2), photos=np.array(["a.jpg", "b.jpg"]))
        self.assertEqual(tc.cache_photos(np.load(path)), ["a.jpg", "b.jpg"])
        np.savez(path, slots=np.zeros(2))
        self.assertIsNone(tc.cache_photos(np.load(path)))
        self.assertEqual(tc.photo_names([{"image": os.path.join("frames", "a.jpg")}]), ["a.jpg"])

    def test_a_jump_on_the_first_frame_splits_nothing(self):
        frames = self.frames([(5.0, 5)] + [(0.1, 5)] * 3)
        self.assertEqual(tc.steady_frames(frames)[1], 0)



class MeshMatchTest(unittest.TestCase):
    def wall(self):
        xs = np.linspace(-1, 1, 41)
        gx, gy = np.meshgrid(xs, xs)
        vertices = np.stack([gx.ravel(), gy.ravel(), np.full(gx.size, -2.0)], axis=1)
        faces = []
        for row in range(40):
            for col in range(40):
                a = row * 41 + col
                faces += [[a, a + 1, a + 41], [a + 1, a + 42, a + 41]]
        return vertices, np.array(faces)

    def frame(self, depth_m):
        return {"pose": np.eye(4), "view": np.eye(4), "fx": 200.0, "fy": 200.0, "cx": 128.0, "cy": 96.0, "width": 256, "height": 192, "depth": np.full((48, 64), depth_m, dtype=np.float32)}

    def test_a_photo_whose_depth_sees_past_the_mesh_is_left_out(self):
        vertices, faces = self.wall()
        frames = [self.frame(2.0) for _ in range(4)] + [self.frame(3.0)]
        shares = tc.mesh_match_shares(frames, vertices, faces)
        self.assertGreater(shares[0], 0.9)
        self.assertLess(shares[4], 0.1)
        kept, dropped = tc.matching_frames(frames, vertices, faces)
        self.assertEqual(dropped, 1)
        self.assertEqual(len(kept), 4)
        self.assertTrue(all(f["depth"][0, 0] == 2.0 for f in kept))

    def test_no_more_than_the_cap_of_photos_is_left_out(self):
        vertices, faces = self.wall()
        frames = [self.frame(2.0) for _ in range(2)] + [self.frame(3.0) for _ in range(3)]
        kept, dropped = tc.matching_frames(frames, vertices, faces)
        self.assertEqual(dropped, int(len(frames) * tc.MATCH_MAX_DROP))
        self.assertEqual(len(kept), len(frames) - dropped)

    def test_a_photo_without_depth_or_with_too_little_seen_is_kept(self):
        vertices, faces = self.wall()
        far = self.frame(2.0)
        far["view"] = np.eye(4)
        far["view"][2, 3] = 10.0
        none = self.frame(2.0)
        none["depth"] = None
        self.assertEqual(tc.mesh_match_shares([far, none], vertices, faces), [None, None])
        self.assertEqual(tc.matching_frames([far, none], vertices, faces)[1], 0)

if __name__ == "__main__":
    unittest.main()
