import functools
import json
import os
import shutil
import tempfile
import unittest
import zipfile
from unittest import mock

import photo_model
from test_texture_capture import read_glb, write_capture


def zip_folder(folder, zip_path, prefix, extra=()):
    with zipfile.ZipFile(zip_path, "w") as archive:
        for root, _, files in os.walk(folder):
            for name in files:
                full = os.path.join(root, name)
                archive.write(full, prefix + os.path.relpath(full, folder).replace(os.sep, "/"))
        for name, data in extra:
            archive.writestr(name, data)


class PhotoModelImportTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-photo-model-")
        self.capture = os.path.join(self.root, "capture")
        os.makedirs(self.capture)
        write_capture(self.capture, frames=4)
        with open(os.path.join(self.capture, "capture.json"), "w") as handle:
            json.dump({"device": "test"}, handle)

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_the_exported_zip_becomes_a_photo_model_in_one_step(self):
        zip_path = os.path.join(self.root, "lidar-test.zip")
        zip_folder(self.capture, zip_path, "20261117-TEST/", [("20261117-TEST/depth_frames/000001.depth", b"\0" * 64)])
        report = photo_model.build(zip_path, log=lambda _: None)
        out = os.path.join(self.root, "lidar-test-photo-model.glb")
        self.assertEqual(report["glb"], out)
        self.assertEqual(report["capture"], "20261117-TEST")
        self.assertIsNone(photo_model.glb_problem(out))
        gltf, _ = read_glb(out)
        self.assertTrue(gltf["images"])
        self.assertFalse(os.path.exists(out + ".part"))
        unpacked = os.path.join(self.root, "lidar-test-pc", "20261117-TEST")
        self.assertTrue(os.path.isfile(os.path.join(unpacked, "mesh", "anchors.json")))
        self.assertTrue(os.path.isfile(os.path.join(unpacked, "depth_frames", "000001.depth")))
        self.assertFalse(report["depth_mesh"]["used"])
        with open(os.path.join(self.root, "lidar-test-photo-model.json")) as handle:
            self.assertEqual(json.load(handle)["triangles"], report["triangles"])

    def test_the_depth_mesh_is_textured_when_the_capture_has_enough_depth_frames(self):
        zip_path = os.path.join(self.root, "lidar-test.zip")
        zip_folder(self.capture, zip_path, "")
        coarse = functools.partial(photo_model.tsdf_mesh.build, voxel=0.05, stride=1)
        with mock.patch.object(photo_model, "FUSED_MIN_DEPTH_ONLY_FRAMES", 0), mock.patch.object(photo_model.tsdf_mesh, "build", coarse):
            report = photo_model.build(zip_path, log=lambda _: None)
            self.assertTrue(report["depth_mesh"]["used"])
            self.assertGreater(report["depth_mesh"]["triangles"], 0)
            self.assertIsNone(photo_model.glb_problem(report["glb"]))
            again = []
            photo_model.build(zip_path, log=again.append)
            self.assertFalse(any("building the depth mesh" in line for line in again))

    def test_the_scanned_mesh_is_kept_when_a_reset_left_out_many_depth_frames(self):
        folder = os.path.join(self.root, "fused")
        shutil.copytree(self.capture, folder)

        def fake_build(capture, out, log=None):
            os.makedirs(out)
            with open(os.path.join(out, "anchors.json"), "w") as handle:
                json.dump({"anchors": []}, handle)
            return {"depth_frames": 90, "depth_frames_left_out": left_out, "triangles": 10}

        with mock.patch.object(photo_model, "FUSED_MIN_DEPTH_ONLY_FRAMES", 0), mock.patch.object(photo_model.tsdf_mesh, "build", fake_build):
            left_out = 20
            self.assertIsNone(photo_model.fused_mesh(folder, lambda _: None)[0])
            shutil.rmtree(os.path.join(folder, photo_model.FUSED_FOLDER))
            left_out = 2
            self.assertIsNotNone(photo_model.fused_mesh(folder, lambda _: None)[0])

    def test_the_scanned_mesh_is_kept_when_the_phone_reset_its_position(self):
        with open(os.path.join(self.capture, "capture.json"), "w") as handle:
            json.dump({"device": "test", "stats": {"pose_resets": 1}}, handle)
        with mock.patch.object(photo_model, "FUSED_MIN_DEPTH_ONLY_FRAMES", 0):
            self.assertEqual(photo_model.fused_mesh(self.capture, lambda _: None), (None, None))

    def test_a_second_run_reuses_the_unpacked_files(self):
        zip_path = os.path.join(self.root, "lidar-test.zip")
        zip_folder(self.capture, zip_path, "")
        work = os.path.join(self.root, "work")
        first, second = [], []
        photo_model.build(zip_path, work=work, log=first.append)
        photo_model.build(zip_path, work=work, log=second.append)
        summary = lambda lines: next(line for line in lines if "already there" in line)
        self.assertIn(" 0 already there", summary(first))
        self.assertIn(" 0 files unpacked", summary(second))
        self.assertTrue(first[0].startswith("unpacking "))

    def test_a_new_export_of_the_same_capture_replaces_the_old_files(self):
        zip_path = os.path.join(self.root, "lidar-test.zip")
        zip_folder(self.capture, zip_path, "cap/")
        work = os.path.join(self.root, "work")
        photo_model.extract_capture(zip_path, work)
        folder = os.path.join(work, "cap")
        with open(os.path.join(folder, "frames", "frame_9999a.json"), "w") as handle:
            handle.write("{}")
        open(os.path.join(folder, "scores-fill.npz"), "wb").close()
        capture_json = os.path.join(self.capture, "capture.json")
        with open(capture_json, "w") as handle:
            json.dump({"device": "tset"}, handle)
        zip_folder(self.capture, zip_path, "cap/")
        _, _, written, _ = photo_model.extract_capture(zip_path, work)
        self.assertEqual(written, 1)
        with open(os.path.join(folder, "capture.json")) as handle:
            self.assertEqual(json.load(handle)["device"], "tset")
        self.assertFalse(os.path.exists(os.path.join(folder, "frames", "frame_9999a.json")))
        self.assertFalse(os.path.exists(os.path.join(folder, "scores-fill.npz")))

    def test_a_folder_name_that_only_ends_like_mesh_is_not_a_capture(self):
        with self.assertRaisesRegex(ValueError, "no capture"):
            photo_model.capture_prefix({"xmesh/anchors.json", "xcapture.json"})
        self.assertEqual(photo_model.capture_prefix({"mesh/anchors.json", "capture.json"}), "")
        with self.assertRaisesRegex(ValueError, "more than one"):
            photo_model.capture_prefix({"a/mesh/anchors.json", "a/capture.json", "b/mesh/anchors.json", "b/capture.json"})

    def test_a_damaged_file_in_the_zip_is_named(self):
        zip_path = os.path.join(self.root, "damaged.zip")
        zip_folder(self.capture, zip_path, "cap/")
        with zipfile.ZipFile(zip_path) as archive:
            info = archive.getinfo("cap/capture.json")
        with open(zip_path, "r+b") as handle:
            handle.seek(info.header_offset + 30 + len(info.filename.encode()) + len(info.extra))
            handle.write(b"XXXX")
        with self.assertRaisesRegex(ValueError, "damaged at capture.json"):
            photo_model.extract_capture(zip_path, os.path.join(self.root, "work"))

    def test_a_zip_without_a_capture_is_turned_down(self):
        zip_path = os.path.join(self.root, "other.zip")
        with zipfile.ZipFile(zip_path, "w") as archive:
            archive.writestr("notes.txt", "hello")
        with self.assertRaisesRegex(ValueError, "no capture"):
            photo_model.build(zip_path, log=lambda _: None)

    def test_a_file_outside_the_folder_is_turned_down(self):
        zip_path = os.path.join(self.root, "bad.zip")
        zip_folder(self.capture, zip_path, "cap/", [("cap/../../escape.txt", b"x")])
        with self.assertRaisesRegex(ValueError, "outside its folder"):
            photo_model.build(zip_path, log=lambda _: None)
        self.assertFalse(os.path.exists(os.path.join(os.path.dirname(self.root), "escape.txt")))

    def test_a_file_that_is_not_a_zip_is_turned_down(self):
        path = os.path.join(self.root, "broken.zip")
        with open(path, "wb") as handle:
            handle.write(b"not a zip")
        with self.assertRaisesRegex(ValueError, "not a zip"):
            photo_model.build(path, log=lambda _: None)

    def test_a_broken_glb_is_named(self):
        path = os.path.join(self.root, "x.glb")
        with open(path, "wb") as handle:
            handle.write(b"glTF" + b"\0" * 30)
        self.assertEqual(photo_model.glb_problem(path), "it is not glTF 2.0")


if __name__ == "__main__":
    unittest.main()
