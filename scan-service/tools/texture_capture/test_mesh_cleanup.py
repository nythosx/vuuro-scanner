import unittest

import numpy as np

import mesh_cleanup as mc
import texture_capture as tc


def grid(nu, nv, origin, du, dv, skip=()):
    vertices = [origin + du * i + dv * j for j in range(nv + 1) for i in range(nu + 1)]
    faces = []
    for j in range(nv):
        for i in range(nu):
            if (i, j) in skip:
                continue
            a = j * (nu + 1) + i
            faces.extend([(a, a + 1, a + nu + 2), (a, a + nu + 2, a + nu + 1)])
    return np.array(vertices, dtype=np.float64), np.array(faces, dtype=np.int64)


def floor_box(level=0.0):
    return {"kind": "floor", "corners": [[-5, level, -5], [5, level, -5], [5, level, 5], [-5, level, 5]]}


def stairs_box(centre):
    transform = np.eye(4)
    transform[:3, 3] = centre
    return {"kind": "object", "category": "stairs", "transform": transform.T.reshape(-1).tolist(), "dimensions": [1.0, 1.0, 1.0]}


class MeshCleanupTests(unittest.TestCase):
    def test_pieces_under_the_floor_go_unless_they_are_in_the_stairs(self):
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 0, 1], [3, -1, 3], [3.2, -1, 3], [3, -1, 3.2], [-3, -1, -3], [-2.8, -1, -3], [-3, -1, -2.8]], dtype=np.float64)
        faces = np.array([[0, 2, 1], [3, 5, 4], [6, 8, 7]])
        keep = mc.below_floor_keep(vertices, faces, [floor_box(), stairs_box([3.1, -0.5, 3.1])])
        self.assertEqual(keep.tolist(), [True, True, False])

    def test_without_a_floor_nothing_is_left_out(self):
        vertices = np.array([[0, -3, 0], [1, -3, 0], [0, -3, 1]], dtype=np.float64)
        self.assertTrue(mc.below_floor_keep(vertices, np.array([[0, 2, 1]]), []).all())

    def test_a_small_hole_is_closed_with_the_same_facing(self):
        vertices, faces = grid(6, 6, np.zeros(3), np.array([0.04, 0, 0]), np.array([0, 0, 0.04]), skip={(2, 2), (2, 3), (3, 2)})
        classes = np.full(len(faces), 2, dtype=np.uint8)
        new_vertices, new_faces, new_classes, count = mc.fill_holes(vertices, faces, classes)
        self.assertEqual(count, 1)
        added = mc.face_normals(new_vertices, new_faces[len(faces):])
        existing = mc.face_normals(vertices, faces)[0]
        self.assertTrue((added @ existing > 0.99).all())
        self.assertTrue((new_classes[len(faces):] == 2).all())
        edges = np.sort(np.concatenate([new_faces[:, [0, 1]], new_faces[:, [1, 2]], new_faces[:, [2, 0]]]), axis=1)
        _, counts = np.unique(edges, axis=0, return_counts=True)
        self.assertEqual(int((counts == 1).sum()), 4 * 6)

    def test_a_small_loose_patch_is_not_capped(self):
        vertices, faces = grid(3, 3, np.zeros(3), np.array([0.04, 0, 0]), np.array([0, 0, 0.04]))
        _, new_faces, _, count = mc.fill_holes(vertices, faces, np.zeros(len(faces), dtype=np.uint8))
        self.assertEqual(count, 0)

    def test_the_outer_edge_and_a_wide_opening_stay_open(self):
        skip = {(i, j) for i in range(1, 19) for j in range(1, 19)}
        vertices, faces = grid(20, 20, np.zeros(3), np.array([0.04, 0, 0]), np.array([0, 0, 0.04]), skip=skip)
        _, new_faces, _, count = mc.fill_holes(vertices, faces, np.zeros(len(faces), dtype=np.uint8))
        self.assertEqual(count, 0)
        self.assertEqual(len(new_faces), len(faces))

    def test_the_ceiling_cut_follows_the_room_and_not_the_labels(self):
        wall_v, wall_f = grid(10, 10, np.array([0, 1.6, 0.0]), np.array([0.05, 0, 0]), np.array([0, 0.05, 0]))
        ceiling_v, ceiling_f = grid(10, 10, np.array([0, 2.1, 0.0]), np.array([0.05, 0, 0]), np.array([0, 0, 0.05]))
        ceiling_f = ceiling_f[:, ::-1]
        vertices = np.concatenate([wall_v, ceiling_v])
        faces = np.concatenate([wall_f, ceiling_f + len(wall_v)])
        classes = np.concatenate([np.full(len(wall_f), 1), np.full(len(ceiling_f), 3)]).astype(np.uint8)
        classes[[5, 17, 60]] = 3
        classes[len(wall_f) + 40] = 1
        src, dst = tc.edge_neighbours(faces)
        hidden = mc.hidden_faces(vertices, faces, classes, src, dst, 0.0)
        self.assertFalse(hidden[[5, 17, 60]].any())
        self.assertLessEqual(int(hidden[: len(wall_f)].sum()), 4)
        self.assertTrue(hidden[len(wall_f):].all())

    def test_teeth_at_the_top_of_a_wall_are_cut(self):
        vertices, faces = grid(10, 4, np.array([0, 1.6, 0.0]), np.array([0.05, 0, 0]), np.array([0, 0.05, 0]))
        tooth = np.array([[0.2, 1.8, 0], [0.25, 1.8, 0], [0.225, 1.9, 0]])
        top = np.argmin(np.linalg.norm(vertices - tooth[0], axis=1)), np.argmin(np.linalg.norm(vertices - tooth[1], axis=1))
        vertices = np.concatenate([vertices, tooth[2:]])
        faces = np.concatenate([faces, [[top[0], top[1], len(vertices) - 1]]])
        classes = np.ones(len(faces), dtype=np.uint8)
        src, dst = tc.edge_neighbours(faces)
        hidden = mc.hidden_faces(vertices, faces, classes, src, dst, 0.0)
        self.assertTrue(hidden[-1])
        self.assertLess(hidden.sum(), 8)

    def test_a_zigzag_edge_comes_out_straighter_and_inner_points_stay(self):
        vertices, faces = grid(20, 4, np.zeros(3), np.array([0.04, 0, 0]), np.array([0, 0.04, 0]))
        top = np.isclose(vertices[:, 1], 0.16)
        vertices[top, 1] += np.where(np.arange(top.sum()) % 2 == 0, 0.03, -0.03)
        inner = (vertices[:, 1] > 0.01) & (vertices[:, 1] < 0.1) & (vertices[:, 0] > 0.01) & (vertices[:, 0] < 0.79)
        smoothed, moved = mc.smooth_edges(vertices, faces)
        middle = top & (vertices[:, 0] > 0.1) & (vertices[:, 0] < 0.7)
        self.assertGreater(moved, 0)
        self.assertLess(np.ptp(smoothed[middle, 1]), 0.25 * np.ptp(vertices[middle, 1]))
        self.assertTrue(np.allclose(smoothed[inner], vertices[inner]))
        self.assertTrue(np.allclose(smoothed[:, 2], 0))

    def test_a_corner_moves_at_most_a_few_centimetres_and_fill_points_stay(self):
        vertices, faces = grid(10, 10, np.zeros(3), np.array([0.1, 0, 0]), np.array([0, 0.1, 0]))
        smoothed, _ = mc.smooth_edges(vertices, faces)
        self.assertLessEqual(np.linalg.norm(smoothed - vertices, axis=1).max(), mc.EDGE_MAX_MOVE + 1e-9)
        fixed, moved = mc.smooth_edges(vertices, faces, movable=np.zeros(len(vertices), dtype=bool))
        self.assertEqual(moved, 0)
        self.assertTrue(np.allclose(fixed, vertices))

    def test_only_the_points_at_the_ceiling_cut_move(self):
        vertices, faces = grid(20, 4, np.zeros(3), np.array([0.04, 0, 0]), np.array([0, 0.04, 0]))
        top = np.isclose(vertices[:, 1], 0.16)
        vertices[top, 1] += np.where(np.arange(top.sum()) % 2 == 0, 0.02, -0.02)
        bottom = np.isclose(vertices[:, 1], 0)
        vertices[bottom, 1] += np.where(np.arange(bottom.sum()) % 2 == 0, 0.02, -0.02)
        smoothed, _ = mc.smooth_edges(vertices, faces, movable=vertices[:, 1] > 0.1)
        self.assertTrue(np.allclose(smoothed[vertices[:, 1] < 0.1], vertices[vertices[:, 1] < 0.1]))
        self.assertFalse(np.allclose(smoothed[top], vertices[top]))

    def test_colour_without_a_photo_blends_from_the_nearest_photo_parts(self):
        known = np.array([[0, 0, 0], [1, 0, 0]], dtype=np.float64)
        normals = np.array([[0, 1, 0], [0, 1, 0]], dtype=np.float64)
        colours = np.array([[1, 0, 0], [0, 0, 1]], dtype=np.float64)
        corners = np.array([[[0, 0, 0], [0.5, 0, 0], [1, 0, 0]]], dtype=np.float64)
        result = mc.corner_colours(corners, np.array([[0, 1, 0]], dtype=np.float64), known, normals, colours, k=2)
        self.assertGreater(result[0, 0, 0], 0.95)
        self.assertGreater(result[0, 2, 2], 0.95)
        self.assertAlmostEqual(result[0, 1, 0], 0.5, places=2)

    def test_a_bumpy_table_top_is_laid_flat_but_a_cup_on_it_and_a_tilted_part_are_not(self):
        rng = np.random.default_rng(1)
        top, faces = grid(20, 16, np.array([0.0, 0.75, 0.0]), np.array([0.05, 0, 0]), np.array([0, 0, 0.05]))
        faces = faces[:, ::-1]
        top[:, 1] += rng.uniform(-0.01, 0.01, len(top))
        cup, cup_faces = grid(4, 4, np.array([0.4, 0.75, 0.3]), np.array([0.02, 0, 0]), np.array([0, 0.02, 0]))
        vertices = np.concatenate([top, cup])
        all_faces = np.concatenate([faces, cup_faces + len(top)])
        table = {"kind": "object", "category": "table", "dimensions": [1.0, 0.75, 0.8], "transform": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.5, 0.375, 0.4, 1]}
        snapped_vertices, snapped = mc.snap_flat(vertices, all_faces, [table])
        self.assertGreater(snapped[:len(top)].mean(), 0.9)
        self.assertLess(np.ptp(snapped_vertices[:len(top)][snapped[:len(top)], 1]), 1e-9)
        self.assertAlmostEqual(float(snapped_vertices[:len(top)][snapped[:len(top)], 1][0]), 0.75, delta=0.005)
        cup_moved = np.abs(snapped_vertices[len(top):] - cup).max()
        self.assertLess(cup_moved, 1e-12)
        src, dst = tc.edge_neighbours(all_faces)
        weights = mc.seam_weights(all_faces, snapped, src, dst)
        self.assertEqual(weights.max(), mc.FLAT_SEAM_WEIGHT)
        self.assertEqual(weights.min(), 1.0)
        cup_faces_too = mc.seam_weights(all_faces, snapped, src, dst, mc.in_furniture(vertices[all_faces].mean(axis=1), [table]))
        self.assertEqual(cup_faces_too.min(), mc.FLAT_SEAM_WEIGHT)

    def test_wall_triangles_on_a_clean_plane_are_replaced_and_off_plane_ones_stay(self):
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0], [5, 0, 0.3], [6, 0, 0.3], [5, 1, 0.3]], dtype=float)
        faces = np.array([[0, 1, 2], [3, 4, 5]])
        classes = np.array([1, 1], dtype=np.uint8)
        fill_vertices = np.array([[0, 0, 0.02], [1, 0, 0.02], [0, 1, 0.02], [10, 0, 0], [11, 0, 0], [10, 1, 0]], dtype=float)
        fill_faces = np.array([[0, 1, 2], [3, 4, 5]])
        fill_classes = np.array([1, 1], dtype=np.uint8)
        fill_behind = np.array([True, True])
        dropped, reached = mc.covered_wall_faces(vertices, faces, classes, fill_vertices, fill_faces, fill_classes, fill_behind)
        self.assertEqual(dropped.tolist(), [True, False])
        self.assertEqual(reached.tolist(), [True, False])

    def test_a_wall_triangle_turned_away_from_the_plane_stays(self):
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 0, 1]], dtype=float)
        fill_vertices = np.array([[0, 0, 0.01], [1, 0, 0.01], [0, 1, 0.01]], dtype=float)
        dropped, reached = mc.covered_wall_faces(vertices, np.array([[0, 1, 2]]), np.array([1], dtype=np.uint8), fill_vertices, np.array([[0, 1, 2]]), np.array([1], dtype=np.uint8), np.array([True]))
        self.assertFalse(dropped.any())
        self.assertFalse(reached.any())

    def test_nothing_is_replaced_without_planes_or_wall_triangles(self):
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0]], dtype=float)
        faces = np.array([[0, 1, 2]])
        dropped, reached = mc.covered_wall_faces(vertices, faces, np.array([0], dtype=np.uint8), vertices, faces, np.array([1], dtype=np.uint8), np.array([True]))
        self.assertFalse(dropped.any())
        self.assertFalse(reached.any())

    def test_a_stronger_seam_keeps_one_photo_across_a_flat_patch(self):
        count = 10
        slots = np.full((count, tc.MAX_LABELS), -1)
        costs = np.full((count, tc.MAX_LABELS), np.inf)
        for face in range(count):
            slots[face, :2] = [0, 1]
            costs[face, :2] = [1.25, 1.0] if face % 3 == 0 else [1.0, 1.25]
        src = np.array([f for f in range(count - 1)] + [f + 1 for f in range(count - 1)])
        dst = np.array([f + 1 for f in range(count - 1)] + [f for f in range(count - 1)])
        weak = tc.solve_labels(slots, costs, src, dst, seam=0.01)
        strong = tc.solve_labels(slots, costs, src, dst, seam=0.01, weights=np.full(len(src), 100.0))
        self.assertGreater(len(set(weak.tolist())), 1)
        self.assertEqual(len(set(strong.tolist())), 1)


class FragmentTests(unittest.TestCase):
    def test_small_piece_is_dropped_by_area(self):
        big_v, big_f = grid(10, 10, np.array([0.0, 0.0, 0.0]), np.array([0.2, 0.0, 0.0]), np.array([0.0, 0.0, 0.2]))
        small_v, small_f = grid(1, 1, np.array([5.0, 0.0, 0.0]), np.array([0.2, 0.0, 0.0]), np.array([0.0, 0.0, 0.2]))
        vertices = np.vstack([big_v, small_v])
        faces = np.vstack([big_f, small_f + len(big_v)])
        src, dst = tc.edge_neighbours(faces)
        keep = mc.piece_area_keep(vertices, faces, src, dst)
        self.assertTrue(keep[:len(big_f)].all())
        self.assertFalse(keep[len(big_f):].any())

    def test_spur_strip_is_peeled_but_the_body_stays(self):
        body_v, body_f = grid(10, 10, np.array([0.0, 0.0, 0.0]), np.array([0.2, 0.0, 0.0]), np.array([0.0, 0.0, 0.2]))
        strip_v, strip_f = grid(4, 1, np.array([2.0, 0.0, 0.0]), np.array([0.0, 0.0, -0.2]), np.array([0.2, 0.0, 0.0]))
        vertices = np.vstack([body_v, strip_v])
        faces = np.vstack([body_f, strip_f + len(body_v)])
        src, dst = tc.edge_neighbours(faces)
        keep = mc.spur_keep(len(faces), src, dst)
        self.assertTrue(keep[:len(body_f)].sum() > len(body_f) * 0.8)

    def test_a_piece_cut_off_from_the_ceiling_is_held_and_a_loose_one_is_not(self):
        wall_v, wall_f = grid(2, 1, np.array([0.0, 2.2, 0.0]), np.array([0.2, 0.0, 0.0]), np.array([0.0, 0.2, 0.0]))
        loose_v, loose_f = grid(1, 1, np.array([3.0, 1.0, 0.0]), np.array([0.2, 0.0, 0.0]), np.array([0.0, 0.2, 0.0]))
        vertices = np.vstack([wall_v, loose_v])
        faces = np.vstack([wall_f, loose_f + len(wall_v)])
        src, dst = tc.edge_neighbours(faces)
        dropped = ~mc.piece_area_keep(vertices, faces, src, dst)
        self.assertTrue(dropped.all())
        ceiling_vertices = np.array([3, 4, 5])
        held = mc.cut_off_pieces(faces, dropped, src, dst, ceiling_vertices)
        self.assertTrue(held[:len(wall_f)].all())
        self.assertFalse(held[len(wall_f):].any())
        self.assertFalse(mc.cut_off_pieces(faces, np.zeros(len(faces), dtype=bool), src, dst, ceiling_vertices).any())

    def test_outward_wall_face_is_found_and_the_inward_one_kept(self):
        box = {"kind": "floor", "corners": [[0, 0, 0], [4, 0, 0], [4, 0, 4], [0, 0, 4]]}
        vertices = np.array([[0.05, 0, 1], [0.05, 0, 2], [0.05, 1, 1], [0.05, 1, 2]], dtype=np.float64)
        inward = np.array([[0, 1, 3], [0, 3, 2]])
        flipped = inward[:, ::-1].copy()
        classes = np.ones(2, dtype=np.int64)
        first = mc.outward_wall_faces(vertices, inward, classes, [box])
        second = mc.outward_wall_faces(vertices, flipped, classes, [box])
        self.assertTrue(first.all() != second.all())
        self.assertFalse(first.any() and second.any())


if __name__ == "__main__":
    unittest.main()
