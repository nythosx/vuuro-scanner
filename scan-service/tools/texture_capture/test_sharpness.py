import os
import shutil
import tempfile
import unittest

import numpy as np
from PIL import Image, ImageFilter

import sharpness


def textured(seed=1, size=(640, 480)):
    rng = np.random.default_rng(seed)
    return Image.fromarray((rng.random((size[1], size[0])) * 255).astype(np.uint8))


class SharpnessTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-sharp-")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def save(self, image, name):
        path = os.path.join(self.root, name)
        image.save(path)
        return path

    def test_a_blurred_picture_measures_lower_than_the_same_picture_sharp(self):
        sharp = textured()
        sharp_path = self.save(sharp, "sharp.png")
        soft_path = self.save(sharp.filter(ImageFilter.GaussianBlur(3)), "soft.png")
        self.assertGreater(sharpness.energy(sharp_path), 20 * sharpness.energy(soft_path))

    def test_a_missing_or_broken_file_measures_nothing(self):
        self.assertIsNone(sharpness.energy(os.path.join(self.root, "nope.png")))
        broken = os.path.join(self.root, "broken.png")
        with open(broken, "wb") as handle:
            handle.write(b"not a picture")
        self.assertIsNone(sharpness.energy(broken))

    def test_relative_sharpness_compares_with_the_best_neighbour(self):
        shares = sharpness.relative([100.0, 100.0, 10.0, 100.0, 100.0])
        self.assertEqual(shares[0], 1.0)
        self.assertAlmostEqual(shares[2], 0.1)
        self.assertEqual(sharpness.relative([None, 5.0]), [None, None])
        self.assertEqual(sharpness.relative([5.0]), [None])

    def test_the_penalty_grows_as_the_picture_gets_softer(self):
        self.assertEqual(sharpness.penalty(None), 1.0)
        self.assertEqual(sharpness.penalty(1.0), 1.0)
        self.assertGreater(sharpness.penalty(0.3), sharpness.penalty(0.7))
        self.assertAlmostEqual(sharpness.penalty(0.0), 1.0 + sharpness.SHARP_WEIGHT ** 2)

    def posed(self, i, x, blur, sharp):
        pose = np.eye(4)
        pose[0, 3] = x
        return {"index": i, "pose": pose, "blur": blur, "sharp": sharp}

    def test_picking_prefers_sharp_photos_and_spreads_over_the_room(self):
        frames = [self.posed(0, 0.0, 14.0, 0.1), self.posed(1, 0.1, 2.0, 1.0), self.posed(2, 0.2, 14.0, 0.1), self.posed(3, 5.0, 14.0, 0.1), self.posed(4, 5.1, 3.0, 0.9), self.posed(5, 10.0, 2.0, 1.0)]
        chosen = sharpness.pick(frames, 3)
        self.assertEqual([f["index"] for f in chosen], [1, 4, 5])

    def test_picking_returns_everything_when_there_are_few_photos(self):
        frames = [self.posed(i, float(i), 3.0, 0.5) for i in range(4)]
        self.assertEqual(len(sharpness.pick(frames, 10)), 4)
        self.assertEqual(len(sharpness.pick(frames, 0)), 4)

    def test_photos_without_a_measure_score_in_the_middle(self):
        unknown = sharpness.quality({"blur": None, "sharp": None})
        self.assertGreater(sharpness.quality({"blur": 1.0, "sharp": 1.0}), unknown)
        self.assertLess(sharpness.quality({"blur": 20.0, "sharp": 0.0}), unknown)

    def frames(self, spec):
        return [{"index": i, "blur": blur, "sharp": sharp} for i, (blur, sharp) in enumerate(spec)]

    def test_only_frames_blurry_by_both_measures_are_dropped(self):
        spec = [(2.0, 1.0)] * 20 + [(20.0, 0.2), (20.0, 0.9), (3.0, 0.2), (20.0, None)]
        kept, dropped = sharpness.drop_blurry(self.frames(spec))
        self.assertEqual(dropped, 1)
        self.assertEqual(len(kept), len(spec) - 1)
        self.assertNotIn(20, [f["index"] for f in kept])

    def test_dropping_stops_at_the_share_and_the_minimum(self):
        spec = [(20.0, 0.1)] * 10
        kept, dropped = sharpness.drop_blurry(self.frames(spec))
        self.assertEqual(len(kept), 10)
        self.assertEqual(dropped, 0)
        spec = [(20.0, 0.1)] * 20 + [(1.0, 1.0)] * 10
        kept, dropped = sharpness.drop_blurry(self.frames(spec))
        self.assertEqual(dropped, 12)
        self.assertEqual(len(kept), 18)


if __name__ == "__main__":
    unittest.main()
