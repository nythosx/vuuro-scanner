import io
import json
import math
import os
import tempfile
import unittest
import zipfile

import numpy as np
from PIL import Image

import highlights


def pose(x, z, yaw_deg, pitch_deg=0.0, roll_turns=0):
    yaw = math.radians(yaw_deg)
    pitch = math.radians(pitch_deg)
    forward = np.array([math.sin(yaw) * math.cos(pitch), math.sin(pitch), -math.cos(yaw) * math.cos(pitch)])
    up_hint = np.array([0.0, 1.0, 0.0])
    right = np.cross(forward, up_hint)
    right /= np.linalg.norm(right)
    up = np.cross(right, forward)
    for _ in range(roll_turns % 4):
        right, up = up, -right
    matrix = np.eye(4)
    matrix[:3, 0] = right
    matrix[:3, 1] = up
    matrix[:3, 2] = -forward
    matrix[:3, 3] = [x, 1.4, z]
    return matrix.T.reshape(-1).tolist()


def jpeg(color=(120, 120, 120), size=(64, 48)):
    buffer = io.BytesIO()
    Image.new("RGB", size, color).save(buffer, "JPEG")
    return buffer.getvalue()


def make_zip(path, metas, images=None):
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("CAP/capture.json", "{}")
        archive.writestr("CAP/mesh/anchors.json", "[]")
        for meta in metas:
            name = "%06d" % meta["index"]
            meta = dict(meta, image=name + ".jpg", image_width=64, image_height=48)
            archive.writestr("CAP/frames/" + name + ".json", json.dumps(meta))
            archive.writestr("CAP/frames/" + name + ".jpg", (images or {}).get(meta["index"], jpeg()))


def walk(count, step=0.2, blur=5.0, **extra):
    metas = []
    for i in range(count):
        metas.append(dict({
            "index": i,
            "camera_transform": pose(i * step, 0.0, (i * 7) % 360),
            "blur_px_estimate": blur,
            "motion_deg_per_s": 5.0,
            "motion_m_per_s": 0.1,
            "tracking": "normal",
        }, **extra))
    return metas


class SelectTest(unittest.TestCase):
    def frames(self, metas):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "c.zip")
            make_zip(path, metas)
            return highlights.read_frames(path)

    def test_the_count_follows_the_walked_distance_inside_the_limits(self):
        short = highlights.wanted(self.frames(walk(20, step=0.1)))
        long = highlights.wanted(self.frames(walk(400, step=0.5)))
        self.assertEqual(short, highlights.MIN_COUNT)
        self.assertEqual(long, highlights.MAX_COUNT)

    def test_blurry_and_lost_tracking_frames_are_left_out(self):
        metas = walk(60, step=0.3)
        for meta in metas[:20]:
            meta["blur_px_estimate"] = 40.0
        for meta in metas[20:30]:
            meta["tracking"] = "limited"
        for meta in metas[30:40]:
            meta["motion_deg_per_s"] = 200.0
        chosen = highlights.select(self.frames(metas), count=15)
        self.assertTrue(all(frame["index"] >= 40 for frame in chosen))

    def test_the_picked_frames_are_spread_over_the_walk(self):
        chosen = highlights.select(self.frames(walk(120, step=0.25)), count=12)
        indexes = [frame["index"] for frame in chosen]
        self.assertEqual(len(indexes), 12)
        self.assertLess(min(indexes), 20)
        self.assertGreater(max(indexes), 100)
        gaps = [b - a for a, b in zip(indexes, indexes[1:])]
        self.assertLess(max(gaps), 40)

    def test_steep_ceiling_and_floor_shots_lose_to_level_ones(self):
        metas = walk(40, step=0.3)
        for meta in metas:
            meta["camera_transform"] = pose(meta["index"] * 0.3, 0.0, 90.0, pitch_deg=80.0 if meta["index"] % 2 == 0 else 0.0)
        chosen = highlights.select(self.frames(metas), count=10)
        self.assertTrue(all(frame["index"] % 2 == 1 for frame in chosen))

    def test_a_short_capture_gives_every_usable_frame_and_does_not_fail(self):
        chosen = highlights.select(self.frames(walk(3)))
        self.assertEqual(len(chosen), 3)

    def test_rank_one_is_the_first_pick_and_the_list_stays_in_capture_order(self):
        chosen = highlights.select(self.frames(walk(60, step=0.3)), count=10)
        self.assertEqual(sorted(f["rank"] for f in chosen), list(range(1, 11)))
        self.assertEqual([f["index"] for f in chosen], sorted(f["index"] for f in chosen))

    def test_no_frames_gives_nothing(self):
        self.assertEqual(highlights.select([]), [])

    def test_frames_after_a_tracking_jump_are_left_out(self):
        metas = walk(30, step=0.3)
        metas[25]["motion_m_per_s"] = 9.7
        indexes = [f["index"] for f in self.frames(metas)]
        self.assertEqual(indexes, list(range(25)))

    def test_missing_measurements_do_not_break_the_pick(self):
        metas = walk(30, step=0.3)
        for meta in metas:
            del meta["blur_px_estimate"]
            del meta["motion_deg_per_s"]
            del meta["motion_m_per_s"]
            del meta["tracking"]
        self.assertGreaterEqual(len(highlights.select(self.frames(metas), count=10)), 8)


class UprightTest(unittest.TestCase):
    def test_a_sideways_frame_is_turned_upright(self):
        for turns in range(4):
            meta = {"camera_transform": pose(0, 0, 0, roll_turns=turns)}
            _, right, up, _ = highlights.frame_geometry(meta)
            needed = highlights.turns_needed(right, up)
            self.assertEqual(needed, {0: 0, 1: 1, 2: 2, 3: 3}[turns], turns)

    def test_turning_makes_the_scene_up_point_up_in_the_picture(self):
        image = Image.new("RGB", (40, 20), (0, 0, 0))
        image.putpixel((0, 0), (255, 0, 0))
        for turns, corner in ((1, (0, 39)), (2, (39, 19)), (3, (19, 0))):
            turned = highlights.upright(image, turns)
            self.assertEqual(turned.getpixel(corner), (255, 0, 0), turns)

    def test_a_camera_looking_straight_down_is_left_alone(self):
        meta = {"camera_transform": pose(0, 0, 0, pitch_deg=89.9)}
        _, right, up, _ = highlights.frame_geometry(meta)
        self.assertIn(highlights.turns_needed(right, up), (0, 1, 2, 3))


class BuildTest(unittest.TestCase):
    def test_build_writes_a_zip_with_a_list_and_small_upright_pictures(self):
        with tempfile.TemporaryDirectory() as folder:
            source = os.path.join(folder, "c.zip")
            big = io.BytesIO()
            Image.new("RGB", (3000, 2000), (10, 200, 10)).save(big, "JPEG")
            make_zip(source, walk(80, step=0.3), images={i: big.getvalue() for i in range(80)})
            out = os.path.join(folder, "h.zip")
            photos = highlights.build(source, out, log=lambda text: None)
            with zipfile.ZipFile(out) as archive:
                manifest = json.loads(archive.read("highlights.json"))
                self.assertEqual(len(manifest["photos"]), len(photos))
                self.assertEqual(manifest["of"], 80)
                self.assertEqual(sorted(p["rank"] for p in manifest["photos"]), list(range(1, len(photos) + 1)))
                first = manifest["photos"][0]
                self.assertRegex(first["file"], r"^highlight-\d{3}\.jpg$")
                self.assertEqual(len(first["position_m"]), 3)
                self.assertEqual(len(first["forward"]), 2)
                picture = Image.open(io.BytesIO(archive.read(first["file"])))
                self.assertLessEqual(max(picture.size), highlights.LONG_SIDE_PX)
                self.assertEqual(list(picture.size), [first["width"], first["height"]])

    def test_build_refuses_a_capture_without_pictures(self):
        with tempfile.TemporaryDirectory() as folder:
            source = os.path.join(folder, "c.zip")
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("CAP/capture.json", "{}")
                archive.writestr("CAP/mesh/anchors.json", "[]")
            with self.assertRaises(ValueError):
                highlights.build(source, os.path.join(folder, "h.zip"), log=lambda text: None)


if __name__ == "__main__":
    unittest.main()
