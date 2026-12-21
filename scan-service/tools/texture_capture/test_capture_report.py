import json
import os
import shutil
import tempfile
import unittest
import zipfile

import capture_report


def write_capture(root, new_logs):
    os.makedirs(os.path.join(root, "frames"))
    stats = {"frames": 3, "frame_bytes": 3_000_000, "worst_thermal_state": 2}
    room = {"room": 1, "keyframes": 3, "duration_s": 60, "median_blur_px": 9, "median_exposure_ms": 16.7, "held_keyframes": 2, "held_still_blurry": 1}
    config = {"scene_depth": True, "smoothed_scene_depth": True, "scene_reconstruction": "mesh"}
    if new_logs:
        config.update({"video_width": 1920, "video_height": 1440, "video_fps": 60, "four_k_available": True, "high_res_recommended": True})
        stats.update({"high_res_frames": 1, "high_res_bytes": 2_500_000, "thermal_events": [{"at_s": 300, "state": 2, "cpu_percent": 280, "battery_percent": 55, "charging": True, "low_power_mode": False, "keyframes": 2, "depth_only_frames": 10, "high_res_frames": 1, "eased": True}]})
        room.update({"hold_ends": {"timed_out": 1, "steady": 1}, "high_res_taken": 1, "high_res_failed": 0, "high_res_skipped": {"hot": 2}, "worst_thermal_state": 2, "seconds_warm": 40, "seconds_hot": 10, "seconds_eased": 10, "average_cpu_percent": 150, "peak_cpu_percent": 280, "cpu_s": 90, "work_s": {"main_loop": 4.0, "mesh_copy": 1.5, "photos": 6.0}, "smoothed_depth_dropped_s": 10})
    with open(os.path.join(root, "capture.json"), "w") as handle:
        json.dump({"device": "iPhone17,1", "system_version": "27.2", "duration_s": 60, "config_after": config, "stats": stats, "room_reports": [room]}, handle)
    frames = [
        {"index": 1, "image": "000001.jpg", "image_width": 1920, "image_height": 1440, "blur_px_estimate": 12, "exposure_s": 1 / 60, "motion_deg_per_s": 30, "light_lumens": 300, "subject_distance_m": 3.0, "hold_end": "timed_out"},
        {"index": 2, "image": "000002.jpg", "image_width": 1920, "image_height": 1440, "blur_px_estimate": 14, "exposure_s": 1 / 60, "motion_deg_per_s": 25, "light_lumens": 320, "subject_distance_m": 2.8, "hold_end": "steady", "from_held": True},
        {"index": 3, "image": "000003.jpg", "image_width": 4032, "image_height": 3024, "blur_px_estimate": 8.4, "exposure_s": 1 / 60, "high_res": True},
    ]
    for frame in frames:
        if not new_logs:
            for key in ("light_lumens", "subject_distance_m", "hold_end", "from_held", "high_res"):
                frame.pop(key, None)
        with open(os.path.join(root, "frames", f"{frame['index']:06d}.json"), "w") as handle:
            json.dump(frame, handle)


class CaptureReportTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="vuuro-report-")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_new_logs_are_summarised_with_a_reading(self):
        folder = os.path.join(self.root, "capture")
        write_capture(folder, True)
        text = capture_report.report(folder)
        self.assertIn("camera 1920x1440 at 60 fps", text)
        self.assertIn("high resolution: 1 at 4032x3024, median blur 4.0 px at 1920 wide", text)
        self.assertIn("waits ended: steady 1, timed_out 1; sharper frame from the wait used 1", text)
        self.assertIn("300 s: serious, CPU 280%, battery 55%, charging True", text)
        self.assertIn("the phone was charging when it got hot", text)
        self.assertIn("our work 10.0 s of 90 s CPU (main_loop 4.0 s, mesh_copy 1.5 s, photos 6.0 s), smoothed depth off 10 s", text)
        self.assertIn("the room is dim (310 lm median)", text)
        self.assertIn("photos are taken far from the surface (2.9 m median)", text)

    def test_an_old_capture_in_a_zip_says_what_was_not_logged(self):
        folder = os.path.join(self.root, "20261201-OLD")
        write_capture(folder, False)
        path = os.path.join(self.root, "capture.zip")
        with zipfile.ZipFile(path, "w") as archive:
            for base, _, files in os.walk(folder):
                for name in files:
                    full = os.path.join(base, name)
                    archive.write(full, os.path.relpath(full, self.root))
        text = capture_report.report(path)
        self.assertIn("camera format not logged", text)
        self.assertIn("median light not logged", text)
        self.assertIn("blurry above 6 px: 3/3 (100%)", text)
        self.assertNotIn("Heat changes", text)


if __name__ == "__main__":
    unittest.main()
