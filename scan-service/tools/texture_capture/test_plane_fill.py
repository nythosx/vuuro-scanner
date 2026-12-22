import unittest

import numpy as np

import plane_fill


def plane_points(origin, axis_u, axis_v, size_u, size_v, step=0.02, skip=None):
    u, v = np.meshgrid(np.arange(0, size_u, step), np.arange(0, size_v, step), indexing="ij")
    u, v = u.reshape(-1), v.reshape(-1)
    if skip is not None:
        keep = ~skip(u, v)
        u, v = u[keep], v[keep]
    return origin + u[:, None] * axis_u + v[:, None] * axis_v


FLOOR = {"kind": "floor", "corners": [[0, 0, 0], [4, 0, 0], [4, 0, 3], [0, 0, 3]]}
X, Y, Z = np.eye(3)


def grid_mesh(origin, axis_u, axis_v, size_u, size_v, step=0.1):
    nu, nv = int(round(size_u / step)) + 1, int(round(size_v / step)) + 1
    u, v = np.meshgrid(np.linspace(0, size_u, nu), np.linspace(0, size_v, nv), indexing="ij")
    points = origin + u.reshape(-1, 1) * axis_u + v.reshape(-1, 1) * axis_v
    index = np.arange(nu * nv).reshape(nu, nv)
    a, b, c, d = index[:-1, :-1].reshape(-1), index[1:, :-1].reshape(-1), index[1:, 1:].reshape(-1), index[:-1, 1:].reshape(-1)
    return points, np.concatenate([np.stack([a, b, c], 1), np.stack([a, c, d], 1)])


OUTLINE = [(0, 0), (5, 0), (5, 4), (2, 4), (2, 2.5), (0, 2.5)]


def l_room(height=2.5):
    parts = [grid_mesh(np.zeros(3), Z, X, 4, 5)]
    boxes = [{"kind": "floor", "corners": [[x, 0.0, z] for x, z in OUTLINE]}]
    for (x0, z0), (x1, z1) in zip(OUTLINE, OUTLINE[1:] + OUTLINE[:1]):
        along = np.array([x1 - x0, 0.0, z1 - z0])
        width = float(np.linalg.norm(along))
        along /= width
        parts.append(grid_mesh(np.array([x0, 0.0, z0]), along, Y, width, height))
        normal = np.cross(along, Y)
        matrix = np.eye(4)
        matrix[:3, 0], matrix[:3, 1], matrix[:3, 2] = along, Y, normal
        matrix[:3, 3] = [(x0 + x1) / 2, height / 2, (z0 + z1) / 2]
        boxes.append({"kind": "wall", "dimensions": [width, height, 0.0], "transform": matrix.T.reshape(-1).tolist()})
    vertices, faces, offset = [], [], 0
    for points, tris in parts:
        vertices.append(points)
        faces.append(tris + offset)
        offset += len(points)
    return np.concatenate(vertices), np.concatenate(faces), boxes


class PlaneFillTests(unittest.TestCase):

    def test_room_boxes_that_tracking_moved_are_put_back_on_the_mesh(self):
        vertices, faces, boxes = l_room()
        motion = np.eye(4)
        motion[:3, :3] = plane_fill.turn_matrix(np.radians(200))
        motion[:3, 3] = [0.6, 0.45, -0.3]
        moved = plane_fill.moved_boxes(boxes, motion)
        aligned, report = plane_fill.align_boxes(moved, vertices, faces)
        self.assertTrue(report["boxes_aligned"])
        self.assertLess(report["wall_misfit_after_m"], plane_fill.ALIGN_DONE)
        floor = np.array([b for b in aligned if b["kind"] == "floor"][0]["corners"])
        self.assertAlmostEqual(float(np.median(floor[:, 1])), 0.0, delta=0.03)
        self.assertLess(np.abs(floor[:, [0, 2]][:, None, :] - np.array(OUTLINE)[None, :, :]).sum(axis=2).min(axis=1).max(), 0.05)

    def test_room_boxes_that_already_fit_are_left_alone(self):
        vertices, faces, boxes = l_room()
        aligned, report = plane_fill.align_boxes(boxes, vertices, faces)
        self.assertFalse(report["boxes_aligned"])
        self.assertIs(aligned, boxes)

    def test_a_hole_in_the_floor_is_filled_and_the_rest_is_left_alone(self):
        hole = lambda u, v: (u > 1) & (u < 2) & (v > 1) & (v < 2)
        floor = plane_points(np.zeros(3), X, Z, 4, 3, skip=hole)
        vertices, faces, classes, report, *_ = plane_fill.plane_fill(floor, [FLOOR])
        floor_faces = faces[classes == plane_fill.FLOOR_CLASS]
        centres = vertices[floor_faces].mean(axis=1)
        self.assertTrue(((centres[:, 0] > 0.9) & (centres[:, 0] < 2.1) & (centres[:, 2] > 0.9) & (centres[:, 2] < 2.1)).all())
        self.assertGreater(report["floor_cells_filled"], 250)
        p = vertices[floor_faces]
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        self.assertTrue((normal[:, 1] > 0).all())

    def test_the_floor_fill_reaches_under_the_mesh_edge_and_sits_just_below_it(self):
        hole = lambda u, v: (u > 1) & (u < 2) & (v > 1) & (v < 2)
        floor = plane_points(np.zeros(3), X, Z, 4, 3, skip=hole)
        vertices, faces, classes, _, *_ = plane_fill.plane_fill(floor, [FLOOR])
        floor_faces = faces[classes == plane_fill.FLOOR_CLASS]
        span = vertices[floor_faces].reshape(-1, 3)
        self.assertLessEqual(span[:, 0].min(), 1.0 + 1e-9)
        self.assertGreaterEqual(span[:, 0].max(), 2.0 - 1e-9)
        self.assertTrue(np.allclose(span[:, 1], -plane_fill.BEHIND))

    def test_a_wall_hole_is_filled_but_a_door_and_an_open_side_are_not(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall_hole = lambda u, v: (u > 2.5) & (u < 3.2) & (v > 0.3) & (v < 1.0)
        door_gap = lambda u, v: wall_hole(u, v) | ((u > 0.5) & (u < 1.5) & (v < 2.1))
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=door_gap)
        side = plane_points(np.array([4.0, 0, 0]), Z, Y, 3, 2.6)
        vertices = np.concatenate([floor, wall, side])
        door = {"kind": "door", "category": "door", "dimensions": [1.0, 2.1, 0], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.0, 1.05, 0, 1]}
        filled, faces, classes, report, *_ = plane_fill.plane_fill(vertices, [FLOOR, door])
        wall_faces = faces[classes == plane_fill.WALL_CLASS]
        centres = filled[wall_faces].mean(axis=1)
        self.assertGreater(len(wall_faces), 100)
        self.assertTrue((np.abs(centres[:, 2]) < 0.05).all())
        in_hole = (centres[:, 0] > 2.4) & (centres[:, 0] < 3.3) & (centres[:, 1] > 0.2) & (centres[:, 1] < 1.1)
        self.assertGreater(in_hole.mean(), 0.9)
        in_door = (centres[:, 0] > 0.6) & (centres[:, 0] < 1.4) & (centres[:, 1] < 2.0)
        self.assertFalse(in_door.any())
        p = filled[wall_faces]
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        self.assertTrue((normal[:, 2] > 0).all())
        self.assertEqual(report["walls_filled"], 1)

    def test_the_backing_covers_the_whole_wall_behind_the_mesh_but_not_the_door(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        crack = lambda u, v: (u > 2.0) & (u < 2.04)
        door_gap = lambda u, v: crack(u, v) | ((u > 0.5) & (u < 1.5) & (v < 2.1))
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=door_gap)
        door = {"kind": "door", "category": "door", "dimensions": [1.0, 2.1, 0], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.0, 1.05, 0, 1]}
        filled, faces, classes, _, *_ = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR, door], backing=True)
        wall_faces = faces[(classes == plane_fill.WALL_CLASS)]
        centres = filled[wall_faces].mean(axis=1)
        front = np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6
        self.assertTrue(front.any())
        on_front = centres[front]
        self.assertTrue(((on_front[:, 0] > 1.95) & (on_front[:, 0] < 2.1) & (on_front[:, 1] > 1.0)).any())
        in_door = (on_front[:, 0] > 0.6) & (on_front[:, 0] < 1.4) & (on_front[:, 1] < 2.0)
        self.assertFalse(in_door.any())

    def test_wall_seen_above_a_too_tall_door_box_is_backed_but_the_open_doorway_is_not(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        doorway = lambda u, v: (u > 0.5) & (u < 1.5) & (v < 2.1)
        missing = lambda u, v: doorway(u, v) | ((u > 0.5) & (u < 1.5) & (v > 2.2) & (v < 2.5))
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=missing)
        door = {"kind": "door", "category": "door", "dimensions": [1.0, 2.6, 0], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.0, 1.3, 0, 1]}
        def seen_past(points):
            open_part = doorway(points[:, 0], points[:, 1])
            return np.stack([np.where(open_part, 6, 0), np.where(open_part, 0, 6)], axis=1)
        filled, faces, classes, report, _ = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR, door], backing=True, seen_past=seen_past)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertTrue(((front[:, 0] > 0.6) & (front[:, 0] < 1.4) & (front[:, 1] > 2.25) & (front[:, 1] < 2.45)).any())
        self.assertFalse(((front[:, 0] > 0.6) & (front[:, 0] < 1.4) & (front[:, 1] < 2.0)).any())
        self.assertGreater(report["door_cells_backed_where_seen_solid"], 0)

    def test_a_wide_open_passage_stays_open_and_a_short_end_is_closed(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=lambda u, v: ((u > 1.0) & (u < 2.2)) | (u < 0.4))
        filled, faces, classes, _, *_ = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR], backing=True)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertFalse(((front[:, 0] > 1.2) & (front[:, 0] < 2.0)).any())
        self.assertTrue((front[:, 0] < 0.3).any())

    def test_a_knee_wall_under_a_sloped_ceiling_is_backed_only_up_to_the_slope(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        knee = plane_points(np.zeros(3), X, Y, 4, 1.6, skip=lambda u, v: (u > 2.0) & (u < 2.3) & (v > 0.5) & (v < 1.2))
        slope = plane_points(np.array([0, 1.6, 0]), X, np.array([0, 0.6, 0.8]), 4, 2.5)
        post = plane_points(np.array([3.5, 1.6, 0]), X, Y, 0.1, 1.8)
        filled, faces, classes, _, behind = plane_fill.plane_fill(np.concatenate([floor, knee, slope, post]), [FLOOR], backing=True)
        wall = classes == plane_fill.WALL_CLASS
        centres = filled[faces[wall]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertTrue(((front[:, 0] > 2.0) & (front[:, 0] < 2.3) & (front[:, 1] > 0.6) & (front[:, 1] < 1.1)).any())
        self.assertLess(front[front[:, 0] < 3.0][:, 1].max(), 1.8)

    def test_a_hole_at_the_top_of_a_wall_is_backed_up_to_the_ceiling(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=lambda u, v: (u > 1.0) & (u < 2.0) & (v > 1.8))
        ceiling = plane_points(np.array([0, 2.6, 0]), X, Z, 4, 3)
        filled, faces, classes, _, behind = plane_fill.plane_fill(np.concatenate([floor, wall, ceiling]), [FLOOR], backing=True)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertTrue(((front[:, 0] > 1.3) & (front[:, 0] < 1.7) & (front[:, 1] > 2.3)).any())

    def test_backing_deep_behind_the_mesh_is_marked_and_backing_in_a_hole_is_not(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=lambda u, v: (u > 2.0) & (u < 2.5) & (v > 1.0) & (v < 1.5))
        filled, faces, classes, report, behind = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR], backing=True)
        wall_faces = classes == plane_fill.WALL_CLASS
        centres = filled[faces].mean(axis=1)
        in_hole = wall_faces & (centres[:, 0] > 2.1) & (centres[:, 0] < 2.4) & (centres[:, 1] > 1.1) & (centres[:, 1] < 1.4)
        solid = wall_faces & (centres[:, 0] > 0.5) & (centres[:, 0] < 1.5) & (centres[:, 1] > 0.5) & (centres[:, 1] < 2.0)
        self.assertTrue(in_hole.any())
        self.assertFalse(behind[in_hole].any())
        self.assertTrue(behind[solid].all())
        self.assertEqual(report["fill_faces_behind_mesh"], int(behind.sum()))

    def test_the_backing_floor_follows_a_slanted_outline_exactly(self):
        angle = np.radians(30)
        turn = np.array([[np.cos(angle), -np.sin(angle)], [np.sin(angle), np.cos(angle)]])
        outline = np.array([[0, 0], [4, 0], [4, 3], [0, 3]]) @ turn.T + 0.013
        room = {"kind": "floor", "corners": [[x, 0, z] for x, z in outline]}
        filled, faces, classes, _, _ = plane_fill.plane_fill(np.zeros((0, 3)), [room], backing=True)
        p = filled[faces[classes == plane_fill.FLOOR_CLASS]]
        area = 0.5 * np.linalg.norm(np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]), axis=1)
        self.assertAlmostEqual(area.sum(), 12.0, delta=0.01)
        floor_faces = faces[classes == plane_fill.FLOOR_CLASS]
        edges = np.sort(np.concatenate([floor_faces[:, [0, 1]], floor_faces[:, [1, 2]], floor_faces[:, [2, 0]]]), axis=1)
        unique, counts = np.unique(edges, axis=0, return_counts=True)
        open_mid = (filled[unique[counts == 1, 0]] + filled[unique[counts == 1, 1]])[:, [0, 2]] / 2 - 0.013
        local_mid = open_mid @ turn
        on_side = np.minimum.reduce([np.abs(local_mid[:, 0]), np.abs(local_mid[:, 0] - 4), np.abs(local_mid[:, 1]), np.abs(local_mid[:, 1] - 3)])
        self.assertLess(on_side.max(), 1e-6)
        flat = p.reshape(-1, 3)[:, [0, 2]] - 0.013
        local = flat @ turn
        self.assertGreater(local.min(), -1e-6)
        self.assertLess(local[:, 0].max(), 4 + 1e-6)
        self.assertLess(local[:, 1].max(), 3 + 1e-6)
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        self.assertTrue((normal[:, 1] > 0).all())

    def test_a_wide_gap_is_closed_behind_furniture_but_stays_open_where_the_camera_saw_past_the_wall(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6, skip=lambda u, v: (u > 0.8) & (u < 3.2))
        seen_past = lambda points: np.where(points[:, 0] < 2.0, 5, 0)
        filled, faces, classes, report, _ = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR], backing=True, seen_past=seen_past)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertFalse(((front[:, 0] > 1.0) & (front[:, 0] < 1.9)).any())
        shelf = (front[:, 0] > 2.1) & (front[:, 0] < 3.1)
        self.assertTrue(shelf.any())
        self.assertGreater(front[shelf][:, 1].max(), 2.4)
        self.assertGreater(report["wall_cells_behind_furniture"], 300)

    def test_an_unseen_side_of_a_shelf_is_closed_but_its_open_front_and_its_back_at_the_wall_are_not(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        wall = plane_points(np.zeros(3), X, Y, 4, 2.6)
        shelf = {"kind": "object", "category": "storage", "dimensions": [1.2, 1.8, 0.4], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 2.0, 0.9, 0.2, 1]}
        seen_past = lambda points: np.where(points[:, 2] > 0.35, 5, 0)
        filled, faces, classes, report, behind = plane_fill.plane_fill(np.concatenate([floor, wall]), [FLOOR, shelf], backing=True, seen_past=seen_past)
        sides = classes == plane_fill.OBJECT_CLASS
        centres = filled[faces[sides]].mean(axis=1)
        self.assertTrue(sides.any())
        self.assertTrue(behind[sides].all())
        self.assertTrue(((np.abs(centres[:, 0] - 1.4) < 0.05) | (np.abs(centres[:, 0] - 2.6) < 0.05)).all())
        self.assertGreater(report["object_side_cells_filled"], 100)
        p = filled[faces[sides]]
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        outward = np.sign(centres[:, 0] - 2.0)
        self.assertTrue((normal[:, 0] * outward > 0).all())

    def test_a_hole_in_a_table_top_is_closed_but_the_box_past_the_real_table_is_not(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        table_top = plane_points(np.array([1.0, 0.75, 1.0]), X, Z, 1.0, 0.8, skip=lambda u, v: (u > 0.4) & (u < 0.6) & (v > 0.3) & (v < 0.5))
        table = {"kind": "object", "category": "table", "dimensions": [1.6, 0.75, 0.8], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.8, 0.375, 1.4, 1]}
        seen_past = lambda points: np.where(points[:, 0] > 2.05, 5, 0)
        filled, faces, classes, report, behind = plane_fill.plane_fill(np.concatenate([floor, table_top]), [FLOOR, table], backing=True, seen_past=seen_past)
        tops = (classes == plane_fill.OBJECT_CLASS)
        centres = filled[faces[tops]].mean(axis=1)
        self.assertTrue(np.allclose(centres[:, 1], 0.75 - plane_fill.TOP_BELOW))
        self.assertLess(len(centres), 2 * 60)
        self.assertTrue(((centres[:, 0] > 1.4) & (centres[:, 0] < 1.6) & (centres[:, 2] > 1.3) & (centres[:, 2] < 1.5)).any())
        self.assertFalse((centres[:, 0] > 2.1).any())
        p = filled[faces[tops]]
        self.assertTrue((np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])[:, 1] > 0).all())
        self.assertFalse(behind[tops].any())

    def gable_with_notches(self):
        floor = plane_points(np.zeros(3), X, Z, 4, 3)
        profile = lambda u: 2.0 + 0.8 * (1 - np.abs(u - 2) / 2)
        notch = lambda u: ((u > 1.0) & (u < 1.5)) | ((u > 2.5) & (u < 2.9))
        wall = plane_points(np.zeros(3), X, Y, 4, 2.8, skip=lambda u, v: (v > profile(u)) | (notch(u) & (v > 1.9)))
        return np.concatenate([floor, wall]), profile

    def test_narrow_notches_at_the_top_of_a_gable_wall_are_closed_without_going_past_the_slope(self):
        points, profile = self.gable_with_notches()
        filled, faces, classes, report, behind = plane_fill.plane_fill(points, [FLOOR], backing=True)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        in_notch = (front[:, 0] > 1.2) & (front[:, 0] < 1.3) & (front[:, 1] > 2.2)
        self.assertTrue(in_notch.any())
        self.assertTrue(((front[:, 0] > 2.65) & (front[:, 0] < 2.75) & (front[:, 1] > 2.2)).any())
        self.assertLess((front[:, 1] - profile(front[:, 0])).max(), 0.2)
        self.assertGreater(report["wall_top_notch_cells_filled"], 10)

    def test_a_notch_the_camera_saw_through_stays_open(self):
        points, _ = self.gable_with_notches()
        seen_past = lambda p: np.stack([np.where((p[:, 0] > 1.0) & (p[:, 0] < 1.5) & (p[:, 1] > 1.9), 6, 0), np.where((p[:, 0] > 1.0) & (p[:, 0] < 1.5) & (p[:, 1] > 1.9), 0, 6)], axis=1)
        filled, faces, classes, report, behind = plane_fill.plane_fill(points, [FLOOR], backing=True, seen_past=seen_past)
        centres = filled[faces[classes == plane_fill.WALL_CLASS]].mean(axis=1)
        front = centres[np.abs(centres[:, 2] + plane_fill.BACKING) < 1e-6]
        self.assertFalse(((front[:, 0] > 1.2) & (front[:, 0] < 1.3) & (front[:, 1] > 2.2)).any())
        self.assertTrue(((front[:, 0] > 2.65) & (front[:, 0] < 2.75) & (front[:, 1] > 2.2)).any())

    def test_the_floor_is_not_filled_over_stairs(self):
        hole = lambda u, v: (u > 1) & (u < 2) & (v > 1) & (v < 2)
        floor = plane_points(np.zeros(3), X, Z, 4, 3, skip=hole)
        stairs = {"kind": "object", "category": "stairs", "dimensions": [1.0, 2.0, 1.0], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1.5, -1.0, 1.5, 1]}
        vertices, faces, classes, report, *_ = plane_fill.plane_fill(floor, [FLOOR, stairs])
        self.assertEqual(report["floor_cells_filled"], 0)

    def test_the_floor_is_not_filled_where_the_mesh_goes_down(self):
        hole = lambda u, v: (u > 1) & (u < 2) & (v > 1) & (v < 2)
        floor = plane_points(np.zeros(3), X, Z, 4, 3, skip=hole)
        steps = plane_points(np.array([1.0, -1.0, 1.0]), X, Z, 1, 1)
        vertices, faces, classes, report, *_ = plane_fill.plane_fill(np.concatenate([floor, steps]), [FLOOR])
        self.assertLess(report["floor_cells_filled"], 80)

    def floor_beyond(self, seen_value):
        small = {"kind": "floor", "corners": [[0, 0, 0], [3, 0, 0], [3, 0, 3], [0, 0, 3]]}
        walls = np.concatenate([
            plane_points(np.array([4.0, 0, 0]), Z, Y, 3, 2.5),
            plane_points(np.array([0, 0, 3.0]), X, Y, 4, 2.5),
            plane_points(np.zeros(3), X, Y, 4, 2.5),
        ])
        seen = lambda points: np.column_stack([np.zeros(len(points), dtype=int), np.full(len(points), seen_value)])
        (fv, ff, _), count = plane_fill.floor_fill(walls, small, [small], backing=True, seen_past=seen)
        return fv[ff].mean(axis=1), count

    def test_the_floor_reaches_past_the_outline_to_the_wall_where_photos_saw_floor(self):
        centres, _ = self.floor_beyond(3)
        self.assertGreater(centres[:, 0].max(), 3.8)
        self.assertLess(centres[:, 0].max(), 4.0)

    def test_the_floor_stays_inside_the_outline_where_no_photo_saw_floor(self):
        centres, _ = self.floor_beyond(0)
        self.assertLessEqual(centres[:, 0].max(), 3.0 + 1e-6)

    def test_the_floor_does_not_reach_over_a_drop_that_photos_saw_past(self):
        small = {"kind": "floor", "corners": [[0, 0, 0], [3, 0, 0], [3, 0, 3], [0, 0, 3]]}
        seen = lambda points: np.column_stack([np.full(len(points), 3), np.zeros(len(points), dtype=int)])
        (fv, ff, _), _ = plane_fill.floor_fill(np.zeros((0, 3)), small, [small], backing=True, seen_past=seen)
        self.assertLessEqual(fv[ff].mean(axis=1)[:, 0].max(), 3.0 + 1e-6)

    def test_the_floor_does_not_reach_into_another_rooms_floor(self):
        small = {"kind": "floor", "corners": [[0, 0, 0], [3, 0, 0], [3, 0, 3], [0, 0, 3]]}
        other = {"kind": "floor", "corners": [[3, 0, 0], [6, 0, 0], [6, 0, 3], [3, 0, 3]]}
        seen = lambda points: np.column_stack([np.full(len(points), 3), np.zeros(len(points), dtype=int)])
        (fv, ff, _), _ = plane_fill.floor_fill(np.zeros((0, 3)), small, [small, other], backing=True, seen_past=seen)
        centres = fv[ff].mean(axis=1)
        in_other = (centres[:, 0] > 3.0 + 1e-6) & (centres[:, 2] > 0.05) & (centres[:, 2] < 2.95)
        self.assertFalse(in_other.any())

    def ceiling_hole(self, through, hit):
        room = {"kind": "floor", "corners": [[0, 0, 0], [3, 0, 0], [3, 0, 3], [0, 0, 3]]}
        hole = lambda u, v: (u > 1.1) & (u < 1.9) & (v > 1.1) & (v < 1.9)
        ceiling = plane_points(np.array([0, 2.5, 0]), X, Z, 3, 3, skip=hole)
        seen = lambda points: np.column_stack([np.full(len(points), through), np.full(len(points), hit)])
        (cv, cf, _), count = plane_fill.ceiling_fill(ceiling, room, [room], seen)
        return cv, cf, count

    def test_a_hole_in_the_ceiling_that_photos_saw_is_filled_at_the_ceiling_facing_down(self):
        cv, cf, count = self.ceiling_hole(0, 3)
        self.assertGreater(count, 0)
        centres = cv[cf].mean(axis=1)
        in_hole = (centres[:, 0] > 0.95) & (centres[:, 0] < 2.05) & (centres[:, 2] > 0.95) & (centres[:, 2] < 2.05)
        at_edge = (centres[:, [0, 2]].min(axis=1) < 0.05) | (centres[:, [0, 2]].max(axis=1) > 2.95)
        self.assertTrue((in_hole | at_edge).all())
        hole_cells = (np.abs(centres[:, 0] - 1.5) < 0.3) & (np.abs(centres[:, 2] - 1.5) < 0.3)
        self.assertTrue(hole_cells.any())
        self.assertTrue((np.abs(cv[:, 1] - (2.5 + plane_fill.BACKING)) < 0.03).all())
        p = cv[cf]
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        self.assertTrue((normal[:, 1] < 0).all())

    def test_a_hole_in_the_ceiling_that_photos_saw_through_stays_open(self):
        _, cf, count = self.ceiling_hole(3, 0)
        self.assertEqual(count, 0)
        self.assertEqual(len(cf), 0)

    def test_the_ceiling_fill_stays_out_of_another_rooms_ceiling(self):
        room = {"kind": "floor", "corners": [[0, 0, 0], [3, 0, 0], [3, 0, 3], [0, 0, 3]]}
        other = {"kind": "floor", "corners": [[3, 0, 0], [6, 0, 0], [6, 0, 3], [3, 0, 3]]}
        ceiling = plane_points(np.array([0, 2.5, 0]), X, Z, 6, 3, skip=lambda u, v: (u > 2.6) & (u < 3.4))
        seen = lambda points: np.column_stack([np.zeros(len(points), dtype=int), np.full(len(points), 3)])
        (cv, cf, _), _ = plane_fill.ceiling_fill(ceiling, room, [room, other], seen)
        centres = cv[cf].mean(axis=1)
        self.assertTrue(len(centres) > 0)
        in_other = (centres[:, 0] > 3.0 + 1e-6) & (centres[:, 2] > 0.05) & (centres[:, 2] < 2.95)
        self.assertFalse(in_other.any())

    def test_a_room_mark_sits_at_the_middle_of_the_floor_not_the_mean_of_its_corners(self):
        corners = [[0, 0, 0], [6, 0, 0], [6, 0, 1], [1, 0, 1], [1, 0, 6], [0, 0, 6]]
        mark = plane_fill.room_marks([{"kind": "floor", "corners": corners}])[0]
        point = np.array([[mark["center"][0], mark["center"][2]]])
        polygon = np.array([[c[0], c[2]] for c in corners], dtype=np.float64)
        self.assertTrue(plane_fill.inside_polygon(point, polygon)[0], mark["center"])

    def test_a_room_mark_of_a_rectangle_is_its_centre(self):
        mark = plane_fill.room_marks([{"kind": "floor", "corners": [[0, -1, 0], [4, -1, 0], [4, -1, 3], [2, -1, 3], [0, -1, 3]]}])[0]
        self.assertEqual(mark["center"], [2.0, -1.0, 1.5])


if __name__ == "__main__":
    unittest.main()
