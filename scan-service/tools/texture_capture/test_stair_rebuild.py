import unittest

import numpy as np

import stair_rebuild
import texture_capture as tc


def fit(blocked=()):
    return {"centre": np.array([2.0, 3.0]), "axis": np.array([0.0, 1.0]), "across": np.array([1.0, 0.0]), "length": 2.4, "width": 1.0, "drop": 2.4, "steps": 12, "direction": 1, "blocked": set(blocked)}


def normals(points, faces):
    n = np.cross(points[faces[:, 1]] - points[faces[:, 0]], points[faces[:, 2]] - points[faces[:, 0]])
    return n / np.linalg.norm(n, axis=1)[:, None]


class StairRebuildTests(unittest.TestCase):
    def test_steps_and_well_sides_are_one_piece_facing_into_the_stairwell(self):
        points, faces = stair_rebuild.stair_surfaces(fit(), 0.0)
        n = normals(points, faces)
        treads = n[:, 1] > 0.9
        self.assertEqual(int(treads.sum()), 12 * 10 * 2 * 2)
        self.assertFalse((n[:, 1] < -0.9).any())
        centres = points[faces].mean(axis=1)
        risers = (np.abs(n[:, 1]) < 0.1) & (np.abs(n[:, 2]) > 0.9)
        self.assertTrue((n[risers, 2] > 0).all())
        sides = (np.abs(n[:, 1]) < 0.1) & (np.abs(n[:, 0]) > 0.9)
        self.assertTrue((np.sign(n[sides, 0]) == -np.sign(centres[sides, 0] - 2.0)).all())
        self.assertGreaterEqual(points[:, 1].min(), -2.4 - 1e-9)
        self.assertLessEqual(points[:, 1].max(), 1e-9)
        self.assertLessEqual(np.abs(points[:, 0] - 2.0).max(), 0.5 + 1e-9)
        self.assertLessEqual(np.abs(points[:, 2] - 3.0).max(), 1.2 + 1e-9)
        src, dst = tc.edge_neighbours(faces)
        self.assertTrue(tc.small_piece_keep(len(faces), src, dst, minimum=len(faces)).all())

    def test_only_the_stairwell_below_the_floor_is_cut_and_the_railing_floor_and_far_walls_stay(self):
        points = np.array([
            [2.0, -1.0, 3.0],
            [2.55, -0.5, 3.0],
            [2.0, 0.0, 3.0],
            [2.56, 0.6, 3.0],
            [1.45, 0.9, 2.0],
            [2.0, 1.5, 3.0],
            [4.0, 0.5, 3.0],
            [2.0, -1.0, 6.0],
        ])
        self.assertEqual(stair_rebuild.cut_mask(points, fit(), 0.0).tolist(), [True, True, False, False, False, False, False, False])

    def test_a_capture_without_stairs_keeps_every_face(self):
        vertices = np.array([[0, 0, 0], [1, 0, 0], [0, 0, 1]], dtype=float)
        faces = np.array([[0, 1, 2]])
        result = stair_rebuild.rebuild(vertices, faces, np.zeros(1, dtype=np.uint8), [{"kind": "floor", "corners": [[0, 0, 0], [4, 0, 0], [4, 0, 4]]}])
        self.assertTrue(result["keep"].all())
        self.assertEqual(len(result["faces"]), 0)


if __name__ == "__main__":
    unittest.main()
