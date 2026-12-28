import http.server
import json
import os
import shutil
import tempfile
import threading
import unittest
import zipfile

import numpy as np

import photo_model
import plan3d
import plan3d_mesh
from test_texture_capture import read_glb


def matrix(position, yaw=0.0):
    c, s = np.cos(yaw), np.sin(yaw)
    columns = [[c, 0, -s, 0], [0, 1, 0, 0], [s, 0, c, 0], [position[0], position[1], position[2], 1]]
    return [float(v) for column in columns for v in column]


def room_boxes(width=5.0, depth=4.0, level=-1.0):
    corners = [[0, level, 0], [width, level, 0], [width, level, depth], [0, level, depth]]
    return [
        {"kind": "floor", "category": "floor", "transform": matrix([width / 2, level, depth / 2]), "dimensions": [width, depth, 0], "corners": corners},
        {"kind": "door", "category": "door", "transform": matrix([2.0, level + 1.0, 0.0]), "dimensions": [0.9, 2.0, 0]},
        {"kind": "window", "category": "window", "transform": matrix([4.0, level + 1.5, 0.0]), "dimensions": [1.2, 1.2, 0]},
        {"kind": "object", "category": "sofa", "transform": matrix([2.5, level + 0.4, 3.5]), "dimensions": [2.0, 0.8, 0.9]},
        {"kind": "object", "category": "table", "transform": matrix([2.5, level + 0.4, 1.8]), "dimensions": [1.4, 0.8, 0.8]},
        {"kind": "object", "category": "stairs", "transform": matrix([0.6, level + 0.5, 1.0]), "dimensions": [0.9, 0.0, 0.6]},
    ]


def wall_positions(geometry):
    return np.concatenate([np.concatenate(group.positions) for group in geometry.wall_groups if group.positions])


def up_quad_mesh(rects, classes=None):
    vertices, faces = [], []
    for x0, x1, z0, z1, y in rects:
        base = len(vertices)
        vertices.extend([[x0, y, z0], [x0, y, z1], [x1, y, z0], [x1, y, z1]])
        faces.extend([[base, base + 1, base + 2], [base + 3, base + 2, base + 1]])
    return plan3d_mesh.MeshData(np.array(vertices, dtype=float), np.array(faces), np.zeros(len(faces), dtype=int) if classes is None else classes)


def wall_box(a, b, level=-1.0, height=2.6):
    a, b = np.array(a, dtype=float), np.array(b, dtype=float)
    d = b - a
    centre = (a + b) / 2
    return {"kind": "wall", "category": "wall", "transform": matrix([centre[0], level + height / 2, centre[1]], float(np.arctan2(-d[1], d[0]))), "dimensions": [float(np.linalg.norm(d)), height, 0]}


def thick_wall_boxes(depth=0.3, door=False):
    boxes = [b for b in room_boxes() if b["category"] not in ("stairs",)]
    inner = 5.0 - depth
    boxes += [wall_box([5, 1], [inner, 1]), wall_box([inner, 1], [inner, 3]), wall_box([inner, 3], [5, 3]), wall_box([5, 0], [5, 4])]
    if door:
        boxes.append({"kind": "door", "category": "door", "transform": matrix([inner, -1.0 + 1.0, 2.0], np.pi / 2), "dimensions": [0.8, 2.0, 0]})
    return boxes


def floor_outline(boxes):
    floor = [b for b in boxes if b["kind"] == "floor"][0]
    return plan3d.clean_outline(np.array(floor["corners"], dtype=float)[:, [0, 2]])


class PlanTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-plan3d-")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_a_thick_wall_drawn_inside_the_floor_is_left_out_of_the_floor_which_follows_its_inner_face(self):
        boxes = thick_wall_boxes()
        outline, pockets = plan3d.close_wall_pockets(floor_outline(boxes), boxes)
        self.assertEqual(len(pockets), 1)
        self.assertAlmostEqual(abs(plan3d.signed_area(pockets[0])), 0.6, places=2)
        self.assertTrue(any(np.allclose(p, [4.7, 1.0], atol=1e-6) for p in outline))
        self.assertTrue(any(np.allclose(p, [4.7, 3.0], atol=1e-6) for p in outline))
        _, _, report = plan3d.plan_from_boxes(boxes, height=2.6)
        self.assertEqual(report["thick_wall_pockets"], [0.6])

    def test_a_step_behind_a_straight_wall_becomes_one_straight_wall(self):
        outline = np.array([[0.0, 0.0], [4.0, 0.0], [4.0, 1.0], [4.4, 1.0], [4.4, 3.0], [0.0, 3.0]])
        boxes = [wall_box([4.0, 1.0], [4.0, 3.0])]
        closed, pockets = plan3d.close_wall_pockets(outline, boxes)
        self.assertEqual(len(pockets), 1)
        self.assertEqual(len(closed), 4)
        self.assertFalse(any(np.allclose(p, [4.0, 1.0], atol=1e-6) for p in closed))
        self.assertAlmostEqual(abs(plan3d.signed_area(closed)), 12.0, places=6)

    def test_a_walled_space_with_a_door_is_kept_as_floor(self):
        boxes = thick_wall_boxes(door=True)
        outline, pockets = plan3d.close_wall_pockets(floor_outline(boxes), boxes)
        self.assertEqual(pockets, [])
        self.assertEqual(len(outline), 4)

    def test_a_walled_space_deeper_than_a_wall_is_kept_as_floor(self):
        boxes = thick_wall_boxes(depth=1.0)
        outline, pockets = plan3d.close_wall_pockets(floor_outline(boxes), boxes)
        self.assertEqual(pockets, [])
        self.assertEqual(len(outline), 4)

    def test_walls_on_the_outline_leave_it_unchanged(self):
        boxes = room_boxes() + [wall_box([0, 0], [5, 0]), wall_box([5, 0], [5, 4])]
        outline, pockets = plan3d.close_wall_pockets(floor_outline(boxes), boxes)
        self.assertEqual(pockets, [])
        self.assertEqual(len(outline), 4)

    def test_the_plan_marks_each_room_like_the_phone_does_so_the_tour_can_name_and_visit_it(self):
        boxes = room_boxes() + [{"kind": "floor", "corners": [[6, -1, 0], [8, -1, 0], [8, -1, 3], [6, -1, 3]]}, {"kind": "floor", "corners": [[0, -1, 0], [0.3, -1, 0], [0.3, -1, 0.3]]}]
        geometry, _, _ = plan3d.plan_from_boxes(boxes, height=2.6)
        marks = geometry.scene_extras["rooms"]
        self.assertEqual(len(marks), 2)
        self.assertEqual(marks[0], {"center": [2.5, -1.0, 2.0], "area_m2": 20.0, "width_m": 5.0, "length_m": 4.0})
        self.assertEqual(marks[1]["area_m2"], 6.0)

    def test_a_room_with_a_door_and_a_window_becomes_a_small_valid_glb(self):
        geometry, floor, report = plan3d.plan_from_boxes(room_boxes(), height=2.6)
        path = os.path.join(self.root, "plan.glb")
        plan3d.write_plan_glb(path, geometry.arrays(), floor, walls=geometry.wall_groups, extras=geometry.scene_extras)
        self.assertIsNone(photo_model.glb_problem(path))
        self.assertLess(os.path.getsize(path), plan3d.MAX_GLB_BYTES)
        gltf, _ = read_glb(path)
        walls = [n for n in gltf["nodes"] if (n.get("extras") or {}).get("wall")]
        self.assertEqual(len(walls), 4)
        for node in walls:
            self.assertEqual(len(node["extras"]["inward"]), 2)
            self.assertEqual(len(node["extras"]["mid"]), 2)
        self.assertEqual(gltf["nodes"][-1]["name"], "floor")
        self.assertEqual(len(gltf["meshes"]), len(gltf["nodes"]))
        self.assertEqual(report["windows_with_glass"], 1)
        self.assertEqual(report["furniture"], {"sofa": 1, "table": 1})

    def test_the_door_opening_leaves_the_wall_open_to_the_floor(self):
        geometry, _, _ = plan3d.plan_from_boxes(room_boxes(), height=2.6)
        positions = wall_positions(geometry)
        lintel = positions[(np.abs(positions[:, 2]) < 0.001) & (np.abs(positions[:, 0] - 2.0) < 0.5) & (positions[:, 1] > -0.9)]
        self.assertTrue(len(lintel) > 0)
        self.assertGreater(lintel[:, 1].min(), -1.0 + 1.9)

    def test_a_wall_sits_outside_the_floor_polygon(self):
        geometry, _, _ = plan3d.plan_from_boxes(room_boxes(), height=2.6)
        positions = wall_positions(geometry)
        self.assertLess(positions[:, 0].min(), -0.1)
        self.assertGreater(positions[:, 0].max(), 5.1)
        self.assertLess(positions[:, 2].min(), -0.1)

    def test_a_clockwise_polygon_gives_the_same_wall_side(self):
        boxes = room_boxes()
        boxes[0]["corners"] = boxes[0]["corners"][::-1]
        geometry, _, _ = plan3d.plan_from_boxes(boxes, height=2.6)
        positions = wall_positions(geometry)
        self.assertLess(positions[:, 0].min(), -0.1)
        self.assertGreater(positions[:, 0].max(), 5.1)

    def test_a_sofa_against_a_wall_faces_into_the_room(self):
        outline = plan3d.clean_outline(np.array([[0, 0], [5, 0], [5, 4], [0, 4]], dtype=float))
        frames = plan3d.edge_frames(outline)
        box = {"kind": "object", "category": "sofa", "transform": matrix([2.5, -0.6, 3.7]), "dimensions": [2.0, 0.8, 0.9]}
        _, _, front, _, _, _ = plan3d.object_frame(box, frames)
        self.assertLess(front[2], -0.9)

    def test_a_sofa_turned_ninety_degrees_swaps_width_and_depth(self):
        outline = plan3d.clean_outline(np.array([[0, 0], [5, 0], [5, 4], [0, 4]], dtype=float))
        frames = plan3d.edge_frames(outline)
        box = {"kind": "object", "category": "sofa", "transform": matrix([4.7, -0.6, 2.0], yaw=np.pi / 2), "dimensions": [2.0, 0.8, 0.9]}
        _, _, front, w, _, d = plan3d.object_frame(box, frames)
        self.assertLess(front[0], -0.9)
        self.assertAlmostEqual(w, 2.0)
        self.assertAlmostEqual(d, 0.9)

    def test_a_bed_along_a_wall_puts_its_head_at_the_nearest_short_end(self):
        outline = plan3d.clean_outline(np.array([[0, 0], [5, 0], [5, 4], [0, 4]], dtype=float))
        frames = plan3d.edge_frames(outline)
        for yaw in (0.0, np.pi / 2, np.pi, -np.pi / 2):
            box = {"kind": "object", "category": "bed", "transform": matrix([1.1, -0.6, 3.25], yaw=yaw), "dimensions": [2.0, 0.6, 1.4] if yaw in (0.0, np.pi) else [1.4, 0.6, 2.0]}
            centre, _, front, w, _, d = plan3d.object_frame(box, frames)
            self.assertAlmostEqual(w, 1.4)
            self.assertAlmostEqual(d, 2.0)
            head = centre - front * d / 2
            self.assertLess(head[0], 0.2, yaw)
            self.assertGreater(front[0], 0.9, yaw)

    def test_a_concave_floor_is_covered_by_its_triangles(self):
        outline = np.array([[0, 0], [4, 0], [4, 4], [2, 4], [2, 2], [0, 2]], dtype=float)
        triangles = plan3d.triangulate(outline)
        area = sum(abs((outline[b][0] - outline[a][0]) * (outline[c][1] - outline[a][1]) - (outline[b][1] - outline[a][1]) * (outline[c][0] - outline[a][0])) / 2 for a, b, c in triangles)
        self.assertAlmostEqual(area, 12.0)

    def test_a_two_room_capture_keeps_the_other_room_furniture_out_of_this_plan(self):
        first = [dict(box, room=1) for box in room_boxes()]
        second = [dict(box, room=2) for box in room_boxes()]
        for box in second:
            box["transform"] = list(box["transform"])
            box["transform"][12] += 10.0
            if box.get("corners"):
                box["corners"] = [[x + 10.0, y, z] for x, y, z in box["corners"]]
        _, _, report = plan3d.plan_from_boxes(first + second, height=2.6)
        alone = plan3d.plan_from_boxes(first, height=2.6)[2]
        self.assertEqual(report["rooms_left_out"], 1)
        self.assertEqual(report["furniture"], alone["furniture"])
        self.assertEqual(alone["rooms_left_out"], 0)

    def test_a_capture_without_a_floor_polygon_says_so(self):
        with self.assertRaises(ValueError):
            plan3d.plan_from_boxes([b for b in room_boxes() if b["kind"] != "floor"])

    def test_the_zip_with_roomplan_boxes_builds_without_a_mesh(self):
        zip_path = os.path.join(self.root, "lidar-test.zip")
        with zipfile.ZipFile(zip_path, "w") as archive:
            archive.writestr("CAP/capture.json", "{}")
            archive.writestr("CAP/mesh/anchors.json", json.dumps({"anchors": []}))
            archive.writestr("CAP/roomplan_boxes.json", json.dumps(room_boxes()))
        out = os.path.join(self.root, "out", "plan.glb")
        report = plan3d.build(zip_path, out=out, work=os.path.join(self.root, "work"), use_mesh=False, log=lambda _: None)
        self.assertEqual(report["glb"], out)
        self.assertTrue(os.path.isfile(os.path.splitext(out)[0] + ".json"))
        self.assertIsNone(photo_model.glb_problem(out))

    def test_every_furniture_category_makes_between_one_and_twenty_parts(self):
        for category in list(plan3d.COLOURS) + ["unknown"]:
            parts = plan3d.template(category, 1.2, 0.9, 0.7, raised=False, rise_sign=1)
            self.assertTrue(1 <= len(parts) <= 20, category)
            for part in parts:
                x0, x1, y0, y1, z0, z1 = part[:6]
                self.assertLess(x0, x1, category)
                self.assertLess(y0, y1, category)
                self.assertLess(z0, z1, category)


class SlopeTests(unittest.TestCase):
    def test_a_wall_follows_a_sloped_ceiling_in_the_mesh(self):
        outline = np.array([[0, 0], [6, 0], [6, 4], [0, 4]], dtype=float)
        pts = []
        for x in np.arange(0.05, 5.95, 0.02):
            top = 1.0 + 0.4 * x
            for y in np.arange(0.1, top, 0.1):
                pts.append([x, y, 0.0])
        profiles = plan3d.wall_profiles(np.array(pts), outline, 0.0)
        self.assertIsNotNone(profiles[0])
        self.assertAlmostEqual(plan3d.profile_height(profiles[0], 0.3), 1.12, delta=0.2)
        self.assertAlmostEqual(plan3d.profile_height(profiles[0], 5.7), 3.28, delta=0.2)
        self.assertIsNone(profiles[1])
        geometry = plan3d.Geometry(0.0, 3.4)
        groups, _, _ = plan3d.build_walls(geometry, outline, [], 0.12, None, profiles)
        ys = np.concatenate([np.concatenate(g.positions) for g in groups if g.positions])[:, 1]
        near = np.concatenate(groups[0].positions)
        self.assertGreater(float(near[:, 1].max()) - float(near[near[:, 0] < 1.0][:, 1].max()), 1.5)


class SoftEdgeTests(unittest.TestCase):
    def test_a_rounded_box_has_unit_normals_and_stays_inside_its_box(self):
        geometry = plan3d.Geometry(0.0, 2.6)
        origin = np.array([1.0, 0.0, 2.0])
        right = np.array([1.0, 0.0, 0.0])
        front = np.array([0.0, 0.0, 1.0])
        geometry.rounded(origin, right, front, -0.5, 0.5, 0.0, 0.4, -0.3, 0.3, "AA8899", 1.0, 0.06)
        positions, normals, colours, indices = geometry.arrays()
        self.assertTrue(np.allclose(np.linalg.norm(normals, axis=1), 1.0, atol=1e-4))
        self.assertLessEqual(float(positions[:, 0].max()), 1.5 + 1e-5)
        self.assertGreaterEqual(float(positions[:, 0].min()), 0.5 - 1e-5)
        self.assertLessEqual(float(positions[:, 1].max()), 0.4 + 1e-5)
        self.assertGreaterEqual(float(positions[:, 1].min()), -1e-5)
        self.assertGreater(len(indices), 12 * 3)
        triangles = positions[indices.reshape(-1, 3)]
        facing = np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0])
        keep = np.linalg.norm(facing, axis=1) > 1e-9
        average = normals[indices.reshape(-1, 3)].mean(axis=1)
        self.assertTrue(np.all(np.einsum("ij,ij->i", facing[keep], average[keep]) > 0))
        self.assertEqual(len(geometry.footprints), 1)

    def test_a_tiny_radius_falls_back_to_a_plain_box(self):
        geometry = plan3d.Geometry(0.0, 2.6)
        geometry.rounded(np.zeros(3), np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), -0.5, 0.5, 0.0, 0.4, -0.3, 0.3, "AA8899", 1.0, 0.0)
        self.assertEqual(geometry.count, 20)

    def test_sofa_bed_and_chair_parts_carry_a_radius(self):
        for parts in (plan3d.sofa(2.0, 0.9, 0.9), plan3d.bed(1.6, 0.6, 2.0), plan3d.chair(0.5, 0.9, 0.5)):
            self.assertTrue(any(len(part) > 7 and part[7] > 0 for part in parts))


class MeshFeatureTests(unittest.TestCase):
    def test_a_table_top_height_is_measured_from_the_mesh(self):
        mesh = up_quad_mesh([(-2, 2, -2, 2, 0.0), (-0.6, 0.6, -0.4, 0.4, 0.72)])
        result = plan3d_mesh.measure_box(mesh, np.array([0.0, 0.4, 0.0]), np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), 1.2, 0.84, 0.8, 0.0, "table")
        self.assertAlmostEqual(result["top"], 0.72, delta=0.05)
        table = plan3d.table(1.2, 0.84, 0.8, result)
        self.assertAlmostEqual(max(part[3] for part in table), result["top"], places=2)

    def test_a_seat_height_is_measured_and_used_by_the_sofa(self):
        mesh = up_quad_mesh([(-1, 1, -0.4, 0.4, 0.45), (-1, 1, -0.45, -0.3, 0.8)])
        result = plan3d_mesh.measure_box(mesh, np.array([0.0, 0.4, 0.0]), np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), 2.0, 0.9, 0.9, 0.0, "sofa")
        self.assertAlmostEqual(result["seat"], 0.45, delta=0.05)

    def test_an_l_shaped_footprint_is_split_in_rectangles(self):
        xs, zs = np.meshgrid(np.arange(-1.0, 1.0, 0.04), np.arange(-1.0, 1.0, 0.04))
        keep = ~((xs > -0.2) & (zs > -0.2))
        pts = np.stack([xs[keep], np.full(int(keep.sum()), 0.5), zs[keep]], axis=1)
        mesh = plan3d_mesh.MeshData(pts, np.zeros((1, 3), dtype=int), np.zeros(1, dtype=int))
        rectangles = plan3d_mesh.footprint_rectangles(mesh, np.array([0.0, 0.45, 0.0]), np.array([1.0, 0, 0]), np.array([0, 0, 1.0]), 2.0, 0.9, 2.0, 0.0)
        self.assertIsNotNone(rectangles)
        self.assertGreaterEqual(len(rectangles), 2)
        parts = plan3d.sofa_pieces(rectangles, 2.0, 0.9, 2.0, {})
        self.assertTrue(all(p[0] < p[1] and p[2] < p[3] and p[4] < p[5] for p in parts))

    def stair_mesh(self):
        rects = []
        for x in np.arange(0, 6, 0.2):
            for z in np.arange(0, 6, 0.2):
                if not (2.0 <= x < 3.2 and 2.0 <= z < 4.2):
                    rects.append((x, x + 0.2, z, z + 0.2, 0.0))
        for x in np.arange(2.0, 3.2, 0.1):
            for z in np.arange(2.0, 4.2, 0.1):
                rects.append((x, x + 0.1, z, z + 0.1, -0.25 * (int((z - 2.0) / 0.22) + 1)))
        return up_quad_mesh(rects)

    def test_a_stairwell_is_found_where_the_floor_is_missing_and_the_mesh_goes_down(self):
        mesh = self.stair_mesh()
        outline = np.array([[0, 0], [6, 0], [6, 6], [0, 6]], dtype=float)
        well = plan3d_mesh.stairwell(mesh, outline, 0.0, np.array([2.6, 3.0]))
        self.assertIsNotNone(well)
        centre, axis, across, length, width = well
        self.assertTrue(1.5 < length < 2.4)
        self.assertTrue(1.0 < width < 1.4)
        profile = plan3d_mesh.stairs_profile(mesh, centre, axis, across, length, width, 0.0)
        self.assertTrue(profile["fitted"])
        self.assertGreater(profile["direction"] * axis[1], 0.5)
        self.assertTrue(1.5 < profile["drop"] <= plan3d_mesh.STAIRS_MAX_DROP)

    def test_stairs_cut_a_hole_in_the_floor_and_add_steps_and_rails(self):
        mesh = self.stair_mesh()
        boxes = [
            {"kind": "floor", "category": "floor", "transform": matrix([3, 0, 3]), "dimensions": [6, 6, 0], "corners": [[0, 0, 0], [6, 0, 0], [6, 0, 6], [0, 0, 6]]},
            {"kind": "object", "category": "stairs", "transform": matrix([2.6, -0.1, 2.6]), "dimensions": [1.0, 0.0, 0.6]},
        ]
        geometry, floor, report = plan3d.plan_from_boxes(boxes, mesh=mesh, height=2.6)
        self.assertEqual(report["stairs"][0]["direction"], "down")
        self.assertGreaterEqual(report["stairs"][0]["steps"], 8)
        self.assertEqual(report["stairs"][0]["rails"], 2)
        positions, _, _, indices, _ = floor
        triangles = positions[indices.reshape(-1, 3)][:, :, [0, 2]]
        area = sum(abs((t[1][0] - t[0][0]) * (t[2][1] - t[0][1]) - (t[1][1] - t[0][1]) * (t[2][0] - t[0][0])) / 2 for t in triangles)
        hole = report["stairs"][0]["length_m"] * report["stairs"][0]["width_m"]
        self.assertAlmostEqual(area, 36.0 - hole, delta=0.3)
        self.assertLess(np.concatenate(geometry.positions)[:, 1].min(), -1.5)

    def test_a_wall_standing_inside_the_room_becomes_a_partition(self):
        vertices, faces = [], []
        for z in np.arange(1.5, 3.5, 0.04):
            for y in np.arange(0.2, 2.3, 0.05):
                base = len(vertices)
                vertices.extend([[3.0, y, z], [3.01, y, z], [3.0, y, z + 0.01]])
                faces.append([base, base + 1, base + 2])
        mesh = plan3d_mesh.MeshData(np.array(vertices), np.array(faces), np.full(len(faces), plan3d_mesh.WALL_CLASS))
        outline = np.array([[0, 0], [6, 0], [6, 6], [0, 6]], dtype=float)
        segments = plan3d_mesh.find_partitions(mesh, outline, 0.0, 2.6, [])
        self.assertEqual(len(segments), 1)
        a, b = segments[0]
        self.assertGreater(float(np.linalg.norm(b - a)), 1.5)
        self.assertAlmostEqual(float((a[0] + b[0]) / 2), 3.0, delta=0.1)

    def test_an_upright_part_of_a_sloped_roof_that_does_not_reach_the_floor_is_no_partition(self):
        vertices, faces = [], []
        for z in np.arange(1.5, 3.5, 0.04):
            for y in np.arange(1.1, 2.3, 0.05):
                base = len(vertices)
                vertices.extend([[3.0, y, z], [3.01, y, z], [3.0, y, z + 0.01]])
                faces.append([base, base + 1, base + 2])
        mesh = plan3d_mesh.MeshData(np.array(vertices), np.array(faces), np.full(len(faces), plan3d_mesh.WALL_CLASS))
        outline = np.array([[0, 0], [6, 0], [6, 6], [0, 6]], dtype=float)
        self.assertEqual(plan3d_mesh.find_partitions(mesh, outline, 0.0, 2.6, []), [])

    def test_the_walk_path_is_read_from_the_frame_files(self):
        root = tempfile.mkdtemp(prefix="vuuro-plan3d-path-")
        try:
            zip_path = os.path.join(root, "lidar-test.zip")
            with zipfile.ZipFile(zip_path, "w") as archive:
                archive.writestr("CAP/capture.json", "{}")
                archive.writestr("CAP/mesh/anchors.json", json.dumps({"anchors": []}))
                for index in range(5):
                    archive.writestr("CAP/frames/%06d.json" % index, json.dumps({"index": index, "camera_transform": matrix([index * 1.0, 1.3, 2.0])}))
            path = plan3d.read_path(zip_path)
            self.assertEqual(path["total"], 5)
            self.assertEqual(path["points"][3][:4], [3, 3.0, 1.3, 2.0])
            self.assertEqual(len(path["points"][0]), 6)
        finally:
            shutil.rmtree(root, ignore_errors=True)


class UploadTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-plan3d-up-")
        self.seen = {}
        seen = self.seen

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                seen.update({"path": self.path, "token": self.headers.get("X-Scan-Access-Token"), "body": body, "type": self.headers.get("Content-Type")})
                code = 401 if self.headers.get("X-Scan-Access-Token") == "bad" else 201
                payload = json.dumps({"lidar_model": {"plan_url": "http://x/plan.glb"}} if code == 201 else {"error": "denied"}).encode()
                self.send_response(code)
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args):
                pass

        self.server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.glb = os.path.join(self.root, "plan.glb")
        with open(self.glb, "wb") as handle:
            handle.write(b"glTF-bytes")

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        shutil.rmtree(self.root, ignore_errors=True)

    def test_the_plan_is_posted_to_the_session_with_the_token(self):
        answer = plan3d.upload_plan(self.glb, self.base + "/", "abc-123", "secret")
        self.assertEqual(self.seen["path"], "/scan-sessions/abc-123/lidar-plan")
        self.assertEqual(self.seen["token"], "secret")
        self.assertEqual(self.seen["body"], b"glTF-bytes")
        self.assertEqual(self.seen["type"], "model/gltf-binary")
        self.assertEqual(answer["lidar_model"]["plan_url"], "http://x/plan.glb")

    def test_a_refusal_is_reported_with_its_status(self):
        with self.assertRaises(ValueError) as caught:
            plan3d.upload_plan(self.glb, self.base, "abc", "bad")
        self.assertIn("HTTP 401", str(caught.exception))

    def test_an_unreachable_server_is_reported(self):
        self.server.shutdown()
        self.server.server_close()
        with self.assertRaises(ValueError) as caught:
            plan3d.upload_plan(self.glb, self.base, "abc", "secret", timeout=3)
        self.assertIn("could not reach", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
