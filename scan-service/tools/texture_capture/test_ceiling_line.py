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

    def shelf_under_the_ceiling(self, with_ceiling_above):
        cv, cf = ceiling_faces(2.4)
        if not with_ceiling_above:
            centre = cv[cf].mean(axis=1)
            cf = cf[~((centre[:, 0] > 0.8) & (centre[:, 0] < 1.6) & (centre[:, 2] > 1.4) & (centre[:, 2] < 2.2))]
        xs = np.arange(0.8, 1.61, 0.1)
        zs = np.arange(1.4, 2.21, 0.1)
        sv = np.array([[x, 1.2, z] for x in xs for z in zs])
        width = len(zs)
        sf = []
        for i in range(len(xs) - 1):
            for j in range(width - 1):
                a = i * width + j
                sf.extend([[a, a + 1, a + width], [a + 1, a + width + 1, a + width]])
        wv, wf = wall(2.3, x0=0.8, x1=1.6, z=2.0)
        vertices = np.concatenate([cv, sv, wv])
        shelf = np.array(sf) + len(cv)
        wall_faces = wf + len(cv) + len(sv)
        faces = np.concatenate([cf, shelf, wall_faces])
        ceiling = np.concatenate([cf, shelf])
        mask = ceiling_line.above_ceiling_faces(vertices, faces, ceiling)
        return mask[len(cf) + len(shelf):], vertices[wall_faces].mean(axis=1)

    def test_a_shelf_under_the_ceiling_does_not_hide_the_wall_above_it(self):
        for with_ceiling_above in (True, False):
            hidden, centres = self.shelf_under_the_ceiling(with_ceiling_above)
            self.assertFalse(hidden[(centres[:, 1] > 1.3) & (centres[:, 1] < 2.0)].any(), with_ceiling_above)

    def test_a_sloped_ceiling_keeps_its_low_side(self):
        xs = np.arange(0.0, 4.01, 0.1)
        vertices, faces = [], []
        for i in range(len(xs) - 1):
            for j in range(len(xs) - 1):
                base = len(vertices)
                quad = [[xs[i], xs[j]], [xs[i], xs[j + 1]], [xs[i + 1], xs[j]], [xs[i + 1], xs[j + 1]]]
                vertices.extend([[x, 1.2 + 0.3 * z, z] for x, z in quad])
                faces.extend([[base, base + 1, base + 2], [base + 3, base + 2, base + 1]])
        cv, cf = np.array(vertices), np.array(faces)
        height = ceiling_line.ceiling_field(cv[np.unique(cf)])
        z = np.array([0.15, 1.05, 2.05, 3.85])
        self.assertTrue(np.allclose(height(np.full(4, 2.0), z), 1.2 + 0.3 * z, atol=0.08))


if __name__ == "__main__":
    unittest.main()
