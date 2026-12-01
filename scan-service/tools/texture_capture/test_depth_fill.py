import unittest

import numpy as np

import depth_fill as df


def look_at(eye, target):
    forward = target - eye
    forward = forward / np.linalg.norm(forward)
    right = np.cross(forward, [0, 1, 0])
    right = right / np.linalg.norm(right)
    up = np.cross(right, forward)
    pose = np.eye(4)
    pose[:3, 0], pose[:3, 1], pose[:3, 2], pose[:3, 3] = right, up, -forward, eye
    return pose


def rod_frame(eye, radius, width=96, height=72, rod=True):
    pose = look_at(np.array(eye, dtype=float), np.array([0.0, 0.6, 0.0]))
    frame = {"pose": pose, "view": np.linalg.inv(pose), "fx": 80.0, "fy": 80.0, "cx": width / 2, "cy": height / 2, "width": width, "height": height}
    rows, cols = np.mgrid[0:height, 0:width]
    direction_local = np.stack([(cols + 0.5 - frame["cx"]) / frame["fx"], -(rows + 0.5 - frame["cy"]) / frame["fy"], -np.ones_like(cols, dtype=float)], axis=-1)
    direction = direction_local @ pose[:3, :3].T
    origin = pose[:3, 3]
    depth = np.zeros((height, width), dtype=np.float32)
    dx, dz = direction[..., 0], direction[..., 2]
    a = dx ** 2 + dz ** 2
    b = 2 * (origin[0] * dx + origin[2] * dz)
    c = origin[0] ** 2 + origin[2] ** 2 - radius ** 2
    disc = b ** 2 - 4 * a * c
    hit = (disc >= 0) & rod
    t = np.where(hit, (-b - np.sqrt(np.maximum(disc, 0))) / (2 * np.maximum(a, 1e-12)), 0)
    y = origin[1] + t * direction[..., 1]
    hit &= (t > 0) & (y > 0.1) & (y < 1.1)
    floor_t = np.where(direction[..., 1] < 0, -origin[1] / np.minimum(direction[..., 1], -1e-9), np.inf)
    depth[:] = np.where(np.isfinite(floor_t), np.minimum(floor_t, 6.0), 6.0)
    depth[hit] = t[hit]
    frame["depth"] = depth
    return frame


class DepthFillTests(unittest.TestCase):
    def test_a_thin_rod_missing_from_the_mesh_is_built_from_depth(self):
        frames = [rod_frame((1.2 * np.cos(a), 1.0, 1.2 * np.sin(a)), 0.02) for a in np.linspace(0, 2 * np.pi, 12, endpoint=False)]
        floor = np.stack(np.meshgrid(np.arange(-2, 2, 0.02), [0.0], np.arange(-2, 2, 0.02)), -1).reshape(-1, 3)
        vertices, faces, report = df.depth_fill(frames, floor)
        self.assertGreater(report["depth_faces_added"], 50)
        centres = vertices[faces].mean(axis=1)
        radial = np.hypot(centres[:, 0], centres[:, 2])
        self.assertLess(np.percentile(radial, 95), 0.05)
        self.assertGreater(centres[:, 1].max() - centres[:, 1].min(), 0.6)
        normals = np.cross(vertices[faces[:, 1]] - vertices[faces[:, 0]], vertices[faces[:, 2]] - vertices[faces[:, 0]])
        outward = np.stack([centres[:, 0], np.zeros(len(centres)), centres[:, 2]], 1)
        self.assertGreater(((normals * outward).sum(axis=1) > 0).mean(), 0.9)

    def test_nothing_is_added_where_the_mesh_already_has_the_surface(self):
        frames = [rod_frame((1.2 * np.cos(a), 1.0, 1.2 * np.sin(a)), 0.02, rod=False) for a in np.linspace(0, 2 * np.pi, 12, endpoint=False)]
        floor = np.stack(np.meshgrid(np.arange(-3, 3, 0.02), [0.0], np.arange(-3, 3, 0.02)), -1).reshape(-1, 3)
        _, _, report = df.depth_fill(frames, floor)
        self.assertEqual(report["depth_faces_added"], 0)


if __name__ == "__main__":
    unittest.main()
