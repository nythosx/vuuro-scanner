import json
import os
import shutil
import tempfile
import unittest

import pose_resets


def manifest(*events):
    return {"stats": {"pose_reset_events": list(events)}}


class PoseResetTests(unittest.TestCase):
    def test_the_frames_before_a_reset_are_left_out_even_when_they_are_the_longer_run(self):
        resets = pose_resets.from_manifest(manifest({"room": 1, "at_s": 40.0, "room_first_keyframe": 0, "first_keyframe_after": 30}))
        frames = [{"index": i} for i in range(40)]
        kept, dropped = pose_resets.keyframes_after(frames, resets)
        self.assertEqual([f["index"] for f in kept], list(range(30, 40)))
        self.assertEqual(dropped, 30)

    def test_only_the_latest_reset_of_a_room_counts_and_other_rooms_keep_their_frames(self):
        resets = pose_resets.from_manifest(manifest(
            {"room": 1, "room_first_keyframe": 0, "first_keyframe_after": 5},
            {"room": 1, "room_first_keyframe": 0, "first_keyframe_after": 12},
            {"room": 2, "room_first_keyframe": 20, "first_keyframe_after": 22},
        ))
        kept, _ = pose_resets.keyframes_after([{"index": i} for i in range(25)], resets)
        self.assertEqual([f["index"] for f in kept], [12, 13, 14, 15, 16, 17, 18, 19, 22, 23, 24])

    def test_the_jump_at_a_reset_does_not_split_the_rooms_but_a_later_jump_still_does(self):
        import texture_capture
        resets = pose_resets.from_manifest(manifest(
            {"room": 1, "room_first_keyframe": 0, "first_keyframe_after": 4},
            {"room": 2, "room_first_keyframe": 10, "first_keyframe_after": 10},
        ))
        frames = [{"index": i, "m_s": 0.0, "deg_s": 0.0} for i in range(30)]
        frames[4]["m_s"] = 50.0
        frames[10]["m_s"] = 50.0
        kept, _ = pose_resets.keyframes_after(frames, resets)
        steady, jumped = texture_capture.steady_frames(kept, pose_resets.restart_keyframes(resets))
        self.assertEqual((len(steady), jumped), (26, 0))
        kept[20]["m_s"] = 50.0
        steady, jumped = texture_capture.steady_frames(kept, pose_resets.restart_keyframes(resets))
        self.assertEqual([f["index"] for f in steady][0], 4)
        self.assertEqual(jumped, 6)

    def test_a_capture_without_resets_or_with_broken_events_gives_none(self):
        self.assertEqual(pose_resets.from_manifest({}), [])
        self.assertEqual(pose_resets.from_manifest(manifest({"room": 1}, "nope")), [])
        self.assertEqual(pose_resets.from_manifest({"stats": None}), [])

    def test_depth_frames_before_the_reset_are_left_out_by_index_when_the_app_wrote_it(self):
        resets = pose_resets.from_manifest(manifest({"room": 1, "room_first_keyframe": 0, "first_keyframe_after": 3, "room_first_depth_frame": 0, "first_depth_frame_after": 10}))
        records = [{"index": i, "keyframe": False, "timestamp": float(i)} for i in range(15)]
        records += [{"index": i, "keyframe": True, "timestamp": float(i) * 5} for i in range(5)]
        kept, dropped = pose_resets.depth_after(records, resets, [])
        self.assertEqual(sorted(r["index"] for r in kept if not r["keyframe"]), list(range(10, 15)))
        self.assertEqual(sorted(r["index"] for r in kept if r["keyframe"]), [3, 4])
        self.assertEqual(dropped, 13)

    def test_depth_frames_before_the_reset_are_left_out_by_time_for_older_captures(self):
        resets = pose_resets.from_manifest(manifest({"room": 1, "room_first_keyframe": 0, "first_keyframe_after": 2}))
        times = [(0, 100.0), (1, 101.0), (2, 102.0), (3, 103.0)]
        records = [{"index": i, "keyframe": False, "timestamp": 100.0 + i * 0.5} for i in range(8)]
        kept, _ = pose_resets.depth_after(records, resets, times)
        self.assertEqual([r["timestamp"] for r in kept], [102.0, 102.5, 103.0, 103.5])

    def test_the_resets_are_read_from_the_capture_folder(self):
        root = tempfile.mkdtemp(prefix="vuuro-resets-")
        try:
            self.assertEqual(pose_resets.from_folder(root), [])
            with open(os.path.join(root, "capture.json"), "w", encoding="utf-8") as handle:
                json.dump(manifest({"room": 1, "room_first_keyframe": 4, "first_keyframe_after": 9}), handle)
            self.assertEqual(pose_resets.from_folder(root), [{"room": 1, "first": 4, "after": 9}])
            with open(os.path.join(root, "capture.json"), "w", encoding="utf-8") as handle:
                handle.write("{broken")
            self.assertEqual(pose_resets.from_folder(root), [])
        finally:
            shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
