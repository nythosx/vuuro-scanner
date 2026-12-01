import os
import shutil
import tempfile
import unittest

import numpy as np

import tsdf_mesh
from test_texture_capture import CENTRE, HALF, write_capture


class TsdfMeshTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-tsdf-")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_the_depth_mesh_lies_on_the_walls_and_hides_the_ceiling(self):
        write_capture(self.root)
        out = os.path.join(self.root, "mesh_tsdf")
        report = tsdf_mesh.build(self.root, out, voxel=0.05, stride=1, log=lambda _: None)
        self.assertGreater(report["triangles"], 1000)
        vertices = np.fromfile(os.path.join(out, "anchor_0000.vertices"), dtype="<f4").reshape(-1, 3)
        faces = np.fromfile(os.path.join(out, "anchor_0000.faces"), dtype="<u4").reshape(-1, 3)
        classes = np.fromfile(os.path.join(out, "anchor_0000.classes"), dtype=np.uint8)
        gap = np.abs(np.abs(vertices - CENTRE) - HALF).min(axis=1)
        self.assertLess(np.percentile(gap, 95), 0.03)
        p = vertices[faces]
        normal = np.cross(p[:, 1] - p[:, 0], p[:, 2] - p[:, 0])
        centre = p.mean(axis=1)
        inward = ((CENTRE - centre) * normal).sum(axis=1) > 0
        self.assertGreater(inward.mean(), 0.95)
        top = centre[:, 1] > CENTRE[1] + HALF[1] - 0.05
        self.assertGreater((classes[top] == tsdf_mesh.CEILING_CLASS).mean(), 0.9)
        self.assertLess((classes[~top] == tsdf_mesh.CEILING_CLASS).mean(), 0.01)


if __name__ == "__main__":
    unittest.main()
