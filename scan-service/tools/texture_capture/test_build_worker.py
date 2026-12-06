import json
import os
import tempfile
import unittest
from unittest import mock

import build_worker


def make_capture(root, name, sha="a" * 64, state=None):
    folder = os.path.join(root, "lidar-capture", name)
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "capture.zip"), "wb") as handle:
        handle.write(b"zip")
    with open(os.path.join(folder, "capture.json"), "w") as handle:
        json.dump({"sha256": sha}, handle)
    if state is not None:
        with open(os.path.join(folder, "auto-build.json"), "w") as handle:
            json.dump(state, handle)
    return folder


class PendingTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.captures = os.path.join(self.root, "lidar-capture")

    def tearDown(self):
        self.tmp.cleanup()

    def names(self, **kwargs):
        return [item[0] for item in build_worker.pending(self.captures, **kwargs)]

    def test_new_capture_is_pending(self):
        make_capture(self.root, "s1")
        self.assertEqual(self.names(), ["s1"])

    def test_done_capture_is_skipped(self):
        make_capture(self.root, "s1", state={"state": "done", "sha256": "a" * 64, "attempts": 1})
        self.assertEqual(self.names(), [])

    def test_changed_capture_is_built_again(self):
        make_capture(self.root, "s1", sha="b" * 64, state={"state": "done", "sha256": "a" * 64, "attempts": 1})
        self.assertEqual(self.names(), ["s1"])

    def test_failed_capture_is_retried_until_the_attempt_limit(self):
        make_capture(self.root, "s1", state={"state": "failed", "sha256": "a" * 64, "attempts": 1})
        make_capture(self.root, "s2", state={"state": "failed", "sha256": "a" * 64, "attempts": build_worker.MAX_ATTEMPTS})
        self.assertEqual(self.names(), ["s1"])

    def test_one_session_can_be_forced_after_the_limit(self):
        make_capture(self.root, "s2", state={"state": "failed", "sha256": "a" * 64, "attempts": build_worker.MAX_ATTEMPTS})
        self.assertEqual(self.names(only="s2"), ["s2"])

    def test_a_capture_tried_in_this_run_is_not_offered_again(self):
        make_capture(self.root, "s1")
        self.assertEqual(self.names(tried={("s1", "a" * 64)}), [])

    def test_folder_without_zip_is_ignored(self):
        os.makedirs(os.path.join(self.captures, "empty"))
        self.assertEqual(self.names(), [])


class LockTest(unittest.TestCase):
    def test_second_worker_does_not_start_while_the_first_runs(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, "lock")
            self.assertTrue(build_worker.acquire(lock))
            self.assertFalse(build_worker.acquire(lock))
            build_worker.release(lock)
            self.assertTrue(build_worker.acquire(lock))

    def test_a_stale_lock_is_taken_over(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, "lock")
            self.assertTrue(build_worker.acquire(lock))
            old = os.path.getmtime(lock) - build_worker.LOCK_STALE_SECONDS - 10
            os.utime(lock, (old, old))
            self.assertTrue(build_worker.acquire(lock))


class DeadOwnerTest(unittest.TestCase):
    def test_a_lock_whose_process_is_gone_is_taken_over_at_once(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, "lock")
            with open(lock, "w") as handle:
                handle.write("999999 1")
            with mock.patch.object(build_worker, "pid_alive", return_value=False):
                self.assertTrue(build_worker.acquire(lock))

    def test_a_lock_of_a_running_process_is_respected(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, "lock")
            self.assertTrue(build_worker.acquire(lock))
            self.assertTrue(build_worker.pid_alive(os.getpid()))
            self.assertFalse(build_worker.acquire(lock))

    def test_an_unreadable_lock_is_not_taken_over_early(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, "lock")
            with open(lock, "w") as handle:
                handle.write("")
            self.assertFalse(build_worker.acquire(lock))


class QueueTest(unittest.TestCase):
    def test_builds_each_capture_once_and_records_the_result(self):
        with tempfile.TemporaryDirectory() as root:
            make_capture(root, "ok")
            make_capture(root, "bad", sha="c" * 64)

            def fake_run(zip_path, folder, server, max_frames, status=None, log=print, options=None):
                if options["session_id"] == "bad":
                    status.fail("no floor in the zip")
                else:
                    status.done("http://tour")

            with mock.patch.object(build_worker.local_build, "run", fake_run):
                built = build_worker.run_queue(root, "http://127.0.0.1:1", log=lambda text: None)
            self.assertEqual(built, 1)
            ok = json.load(open(os.path.join(root, "lidar-capture", "ok", "auto-build.json")))
            bad = json.load(open(os.path.join(root, "lidar-capture", "bad", "auto-build.json")))
            self.assertEqual(ok["state"], "done")
            self.assertEqual(bad["state"], "failed")
            self.assertEqual(bad["error"], "no floor in the zip")
            self.assertFalse(os.path.exists(os.path.join(root, "auto-builds", "ok")))
            self.assertFalse(os.path.exists(os.path.join(root, "auto-builds", ".build-worker.lock")))

    def test_a_crash_in_the_build_is_recorded_and_the_folder_removed(self):
        with tempfile.TemporaryDirectory() as root:
            make_capture(root, "boom")

            def fake_run(zip_path, folder, server, max_frames, status=None, log=print, options=None):
                raise RuntimeError("out of memory")

            with mock.patch.object(build_worker.local_build, "run", fake_run):
                built = build_worker.run_queue(root, "http://127.0.0.1:1", log=lambda text: None)
            self.assertEqual(built, 0)
            state = json.load(open(os.path.join(root, "lidar-capture", "boom", "auto-build.json")))
            self.assertEqual(state["state"], "failed")
            self.assertIn("out of memory", state["error"])
            self.assertFalse(os.path.exists(os.path.join(root, "auto-builds", "boom")))
            self.assertFalse(os.path.exists(os.path.join(root, "auto-builds", ".build-worker.lock")))

    def test_the_server_address_reaches_the_build(self):
        with tempfile.TemporaryDirectory() as root:
            make_capture(root, "s1")
            seen = {}

            def fake_run(zip_path, folder, server, max_frames, status=None, log=print, options=None):
                seen["server"] = server
                seen["options"] = options
                status.done("")

            with mock.patch.object(build_worker.local_build, "run", fake_run):
                build_worker.run_queue(root, "http://127.0.0.1:8089", log=lambda text: None)
            self.assertEqual(seen["server"], "http://127.0.0.1:8089")
            self.assertEqual(seen["options"], {"session_id": "s1"})


if __name__ == "__main__":
    unittest.main()
