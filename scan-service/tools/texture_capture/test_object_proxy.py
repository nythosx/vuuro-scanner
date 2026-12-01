import unittest

import numpy as np

import object_proxy


def transform(x, y, z):
    return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]


def grid(x0, x1, z0, z1, y, step):
    xs = np.arange(x0, x1 + 1e-9, step)
    zs = np.arange(z0, z1 + 1e-9, step)
    vertices, faces = [], []
    for i in range(len(xs) - 1):
        for j in range(len(zs) - 1):
            base = len(vertices)
            vertices.extend([[xs[i], y, zs[j]], [xs[i], y, zs[j + 1]], [xs[i + 1], y, zs[j]], [xs[i + 1], y, zs[j + 1]]])
            faces.extend([[base, base + 1, base + 2], [base + 3, base + 2, base + 1]])
    return np.array(vertices), np.array(faces)


def side(x0, x1, z0, z1, y0, y1, step):
    vertices, faces = [], []
    ys = np.arange(y0, y1 + 1e-9, step)
    for y_low, y_high in zip(ys[:-1], ys[1:]):
        base = len(vertices)
        vertices.extend([[x0, y_low, z0], [x1, y_low, z1], [x0, y_high, z0], [x1, y_high, z1]])
        faces.extend([[base, base + 1, base + 2], [base + 3, base + 2, base + 1]])
    return np.array(vertices), np.array(faces)


def merge(parts):
    vertices, faces = [], []
    for v, f in parts:
        faces.append(f + sum(len(x) for x in vertices))
        vertices.append(v)
    return np.concatenate(vertices), np.concatenate(faces)


def table_scene():
    parts = [grid(-3, 3, -3, 3, 0.0, 0.25)]
    rng = np.random.default_rng(1)
    top_v, top_f = grid(-0.6, 0.6, -0.4, 0.4, 0.75, 0.05)
    top_v[:, 1] += rng.normal(0, 0.003, len(top_v))
    parts.append((top_v, top_f))
    for x in (-0.55, 0.55):
        for z in (-0.35, 0.35):
            for dx, dz in ((0.025, 0), (-0.025, 0)):
                parts.append(side(x + dx, x + dx, z - 0.025, z + 0.025, 0.0, 0.71, 0.03))
            for dz2 in (0.025, -0.025):
                parts.append(side(x - 0.025, x + 0.025, z + dz2, z + dz2, 0.0, 0.71, 0.03))
    clutter_v, clutter_f = grid(-0.2, 0.2, -0.1, 0.1, 0.85, 0.05)
    parts.append((clutter_v, clutter_f))
    vertices, faces = merge(parts)
    boxes = [
        {"kind": "floor", "category": "floor", "corners": [[-3, 0, -3], [3, 0, -3], [3, 0, 3], [-3, 0, 3]], "transform": transform(0, 0, 0), "dimensions": [6, 0, 6]},
        {"kind": "object", "category": "table", "transform": transform(0, 0.375, 0), "dimensions": [1.2, 0.75, 0.8]},
    ]
    return vertices, faces, boxes


class ObjectProxyTests(unittest.TestCase):
    def test_a_cuboid_has_outward_normals_and_no_floor_face(self):
        frame = (np.array([0.0, 0.5, 0.0]), np.array([1.0, 0, 0]), np.array([0, 1.0, 0]), np.array([0, 0, 1.0]), np.array([0.5, 0.5, 0.5]))
        corners, faces = object_proxy.cuboid(frame, np.array([-0.5, -0.5, -0.5]), np.array([0.5, 0.5, 0.5]), 0.0)
        self.assertEqual(len(faces), 10)
        middle = corners.mean(axis=0)
        for tri in faces:
            p = corners[tri]
            normal = np.cross(p[1] - p[0], p[2] - p[0])
            self.assertGreater(float(np.dot(normal, p.mean(axis=0) - middle)), 0.0)

    def test_a_raised_cuboid_keeps_its_bottom(self):
        frame = (np.array([0.0, 1.5, 0.0]), np.array([1.0, 0, 0]), np.array([0, 1.0, 0]), np.array([0, 0, 1.0]), np.array([0.5, 0.5, 0.5]))
        _, faces = object_proxy.cuboid(frame, np.array([-0.5, -0.5, -0.5]), np.array([0.5, 0.5, 0.5]), 0.0)
        self.assertEqual(len(faces), 12)

    def test_a_bumpy_table_with_clutter_becomes_a_flat_slab_on_its_legs(self):
        vertices, faces, boxes = table_scene()
        classes = np.zeros(len(faces), dtype=np.int64)
        behind = np.zeros(len(faces), dtype=bool)
        new_vertices, new_faces, new_classes, new_behind, report = object_proxy.regularise(vertices, faces, classes, behind, boxes)
        self.assertEqual(report["proxy_objects"][0]["category"], "table")
        self.assertEqual(report["proxy_objects"][0]["parts"], 5)
        proxy = new_classes == object_proxy.PROXY_CLASS
        self.assertEqual(int(proxy.sum()), report["proxy_faces_added"])
        self.assertEqual(len(new_classes), len(new_faces))
        self.assertEqual(len(new_behind), len(new_faces))
        centroids = new_vertices[new_faces].mean(axis=1)
        original = ~proxy
        in_footprint = (np.abs(centroids[:, 0]) < 0.6) & (np.abs(centroids[:, 2]) < 0.4)
        self.assertFalse(bool((original & in_footprint & (centroids[:, 1] > 0.5)).any()))
        top = new_vertices[new_faces[proxy]][:, :, 1]
        self.assertAlmostEqual(float(top.max()), 0.75, delta=0.02)
        floor = original & (np.abs(centroids[:, 1]) < 0.01)
        self.assertGreater(int(floor.sum()), 100)

    def test_a_table_without_vertical_legs_keeps_the_mesh_below_the_top(self):
        vertices, faces, boxes = table_scene()
        keep = np.ones(len(faces), dtype=bool)
        centroids = vertices[faces].mean(axis=1)
        legs = (centroids[:, 1] > 0.02) & (centroids[:, 1] < 0.7)
        keep &= ~legs
        classes = np.zeros(int(keep.sum()), dtype=np.int64)
        _, new_faces, _, _, report = object_proxy.regularise(vertices, faces[keep], classes, np.zeros(len(classes), dtype=bool), boxes)
        self.assertEqual(report["proxy_objects"][0]["parts"], 1)

    def test_a_television_is_replaced_by_one_see_through_slab(self):
        vertices, faces = merge([grid(-3, 3, -3, 3, 0.0, 0.25), side(-0.5, 0.5, 0.0, 0.0, 0.6, 1.2, 0.03), side(-0.5, 0.5, 0.04, 0.04, 0.6, 1.2, 0.03)])
        boxes = [
            {"kind": "floor", "category": "floor", "corners": [[-3, 0, -3], [3, 0, -3], [3, 0, 3], [-3, 0, 3]], "transform": transform(0, 0, 0), "dimensions": [6, 0, 6]},
            {"kind": "object", "category": "television", "transform": transform(0, 0.9, 0.02), "dimensions": [1.0, 0.6, 0.06]},
        ]
        classes = np.zeros(len(faces), dtype=np.int64)
        _, new_faces, new_classes, _, report = object_proxy.regularise(vertices, faces, classes, np.zeros(len(faces), dtype=bool), boxes, solid=object_proxy.SOLID)
        self.assertEqual(report["proxy_objects"][0]["parts"], 1)
        self.assertEqual(int((new_classes == object_proxy.SEE_THROUGH_CLASS).sum()), 12)

    def test_storage_and_television_keep_the_scanned_mesh_by_default(self):
        vertices, faces = merge([grid(-3, 3, -3, 3, 0.0, 0.25), side(-0.5, 0.5, 0.0, 0.0, 0.6, 1.2, 0.03)])
        boxes = [{"kind": "object", "category": "storage", "transform": transform(0, 0.9, 0.0), "dimensions": [1.0, 0.6, 0.3]}]
        classes = np.zeros(len(faces), dtype=np.int64)
        out = object_proxy.regularise(vertices, faces, classes, np.zeros(len(faces), dtype=bool), boxes)
        self.assertEqual(out[4]["proxy_objects"], [])
        self.assertEqual(len(out[1]), len(faces))

    def test_nothing_changes_without_object_boxes(self):
        vertices, faces = grid(-1, 1, -1, 1, 0.0, 0.25)
        classes = np.zeros(len(faces), dtype=np.int64)
        out = object_proxy.regularise(vertices, faces, classes, np.zeros(len(faces), dtype=bool), [])
        self.assertEqual(len(out[1]), len(faces))
        self.assertEqual(out[4]["proxy_objects"], [])


if __name__ == "__main__":
    unittest.main()
