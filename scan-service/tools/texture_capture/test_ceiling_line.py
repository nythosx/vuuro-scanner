import unittest

import numpy as np

import ceiling_line


def ceiling_faces(height):
    xs = np.arange(0.0, 4.01, 0.1)
    vertices, faces = [], []
    for i in range(len(xs) - 1):
        for j in range(len(xs) - 1):
            base = len(vertices)
            vertices.extend([[xs[i], height, xs[j]], [xs[i], height, xs[j + 1]], [xs[i + 1], height, xs[j]], [xs[i + 1], height, xs[j + 1]]])
            faces.extend([[base, base + 1, base + 2], [base + 3, base + 2, base + 1]])
    return np.array(vertices), np.array(faces)


def wall(top, x0=1.0, x1=3.0, z=2.0):
    ys = np.arange(0.0, top + 1e-9, 0.2)
    xs = np.arange(x0, x1 + 1e-9, 0.2)
    vertices = [[x, y, z] for y in ys for x in xs]
    width = len(xs)
    faces = []
    for r in range(len(ys) - 1):
        for c in range(width - 1):
            a = r * width + c
            faces.extend([[a, a + 1, a + width], [a + 1, a + width + 1, a + width]])
    return np.array(vertices), np.array(faces)


class CeilingLineTests(unittest.TestCase):
    def scene(self, top):
        cv, cf = ceiling_faces(2.4)
        wv, wf = wall(top)
        vertices = np.concatenate([cv, wv])
        faces = np.concatenate([cf, wf + len(cv)])
        return vertices, faces, cf, len(cv)

    def test_a_wall_top_below_the_ceiling_is_raised_to_it(self):
        vertices, faces, ceiling, offset = self.scene(2.2)
        out, report = ceiling_line.trim(vertices, faces[len(ceiling):], ceiling)
        wall_vertices = out[offset:]
        self.assertAlmostEqual(float(wall_vertices[:, 1].max()), 2.4, places=6)
        self.assertGreater(report["ceiling_gap_points_raised"], 0)

    def test_a_piece_above_the_ceiling_is_moved_down_to_it(self):
        vertices, faces, ceiling, offset = self.scene(2.4)
        vertices[offset + 5, 1] = 2.9
        out, report = ceiling_line.trim(vertices, faces[len(ceiling):], ceiling)
        self.assertAlmostEqual(float(out[offset + 5, 1]), 2.4, places=6)
        self.assertEqual(report["ceiling_strays_moved"], 1)

    def test_a_wall_far_below_the_ceiling_is_not_stretched(self):
        vertices, faces, ceiling, offset = self.scene(1.2)
        out, _ = ceiling_line.trim(vertices, faces[len(ceiling):], ceiling)
        self.assertAlmostEqual(float(out[offset:, 1].max()), 1.2, places=6)

    def test_nothing_changes_without_a_ceiling(self):
        wv, wf = wall(2.0)
        out, report = ceiling_line.trim(wv, wf, np.zeros((0, 3), dtype=np.int64))
        self.assertTrue(np.array_equal(out, wv))
        self.assertEqual(report["ceiling_strays_moved"], 0)


    def test_flat_faces_just_under_the_ceiling_are_found(self):
        cv, cf = ceiling_faces(2.5)
        low = np.array([[1.0, 2.0, 1.0], [1.5, 2.0, 1.0], [1.0, 2.0, 1.5]])
        high = np.array([[1.0, 2.45, 1.0], [1.5, 2.45, 1.0], [1.0, 2.45, 1.5]])
        vertices = np.vstack([cv, low, high])
        a = len(cv)
        faces = np.vstack([cf, [[a, a + 1, a + 2]], [[a + 3, a + 4, a + 5]]])
        mask = ceiling_line.above_ceiling_faces(vertices, faces, cf)
        self.assertFalse(mask[len(cf)])
        self.assertTrue(mask[len(cf) + 1])


if __name__ == "__main__":
    unittest.main()
