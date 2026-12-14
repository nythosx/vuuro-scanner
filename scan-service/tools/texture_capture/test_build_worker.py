import hashlib
import io
import json
import os
import tempfile
import unittest
from unittest import mock

import build_worker
import local_build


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


class FakeServer:
    def __init__(self, pending, refuse_running=(), queue_error=None):
        self.pending = list(pending)
        self.refuse_running = set(refuse_running)
        self.queue_error = queue_error
        self.reports = []

    def call(self, method, url, body=None, token=None, headers=None, timeout=300):
        if method == "GET" and "/admin/auto-builds" in url:
            if self.queue_error:
                raise ValueError(self.queue_error)
            done = {(name, sha) for name, sha, _ in self.reports}
            return 200, {"pending": [item for item in self.pending if (item["session_id"], item["sha256"]) not in done]}
        if method == "POST" and url.endswith("/state"):
            name = url.split("/admin/auto-builds/")[1].split("/")[0]
            if body["state"] == "running" and name in self.refuse_running:
                raise ValueError("the Scan Service answered HTTP 409")
            self.reports.append((name, body["sha256"], body["state"]))
            self.errors = getattr(self, "errors", {})
            self.errors[name] = body.get("error")
            return 200, {}
        raise AssertionError(f"unexpected call {method} {url}")


def write_download(server, name, sha, path):
    with open(path, "wb") as handle:
        handle.write(b"zip")


class RemoteTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.work = self.tmp.name
        self.env = mock.patch.dict(os.environ, {"SCAN_SERVICE_ADMIN_API_KEY": "test-key"})
        self.env.start()

    def tearDown(self):
        self.env.stop()
        self.tmp.cleanup()

    def run_remote(self, server, fake_run, download=write_download):
        with mock.patch.object(build_worker.local_build, "call", server.call), \
                mock.patch.object(build_worker.local_build, "run", fake_run), \
                mock.patch.object(build_worker, "download", download):
            return build_worker.run_remote("https://scan.example.com", self.work, log=lambda text: None)

    def test_builds_each_pending_capture_and_reports_the_result(self):
        server = FakeServer([{"session_id": "ok", "sha256": "a" * 64, "bytes": 3}, {"session_id": "bad", "sha256": "b" * 64, "bytes": 3}])
        seen = {}

        def fake_run(zip_path, folder, srv, max_frames, status=None, log=print, options=None):
            seen[options["session_id"]] = (os.path.isfile(zip_path), srv)
            if options["session_id"] == "bad":
                status.fail("no floor in the zip")
            else:
                status.done("http://tour")

        built = self.run_remote(server, fake_run)
        self.assertEqual(built, 1)
        self.assertEqual(server.reports, [("ok", "a" * 64, "running"), ("ok", "a" * 64, "done"), ("bad", "b" * 64, "running"), ("bad", "b" * 64, "failed")])
        self.assertEqual(server.errors["bad"], "no floor in the zip")
        self.assertIsNone(server.errors["ok"])
        self.assertEqual(seen["ok"], (True, "https://scan.example.com"))
        self.assertEqual(os.listdir(self.work), [])

    def test_a_crash_is_reported_and_the_folder_removed(self):
        server = FakeServer([{"session_id": "boom", "sha256": "a" * 64, "bytes": 3}])

        def fake_run(*args, **kwargs):
            raise RuntimeError("out of memory")

        self.assertEqual(self.run_remote(server, fake_run), 0)
        self.assertEqual(server.reports[-1], ("boom", "a" * 64, "failed"))
        self.assertIn("out of memory", server.errors["boom"])
        self.assertEqual(os.listdir(self.work), [])

    def test_a_failed_download_is_reported_without_a_build(self):
        server = FakeServer([{"session_id": "s1", "sha256": "a" * 64, "bytes": 3}])
        calls = []

        def broken_download(srv, name, sha, path):
            raise ValueError("the downloaded capture of scan s1 does not match its sha256")

        self.run_remote(server, lambda *a, **k: calls.append(1), broken_download)
        self.assertEqual(calls, [])
        self.assertEqual(server.reports[-1], ("s1", "a" * 64, "failed"))
        self.assertIn("sha256", server.errors["s1"])

    def test_a_capture_the_server_refuses_to_start_is_skipped(self):
        server = FakeServer([{"session_id": "old", "sha256": "a" * 64, "bytes": 3}], refuse_running={"old"})
        calls = []
        self.assertEqual(self.run_remote(server, lambda *a, **k: calls.append(1)), 0)
        self.assertEqual(calls, [])
        self.assertEqual(server.reports, [])

    def test_an_unreachable_queue_stops_without_a_build(self):
        server = FakeServer([], queue_error="could not reach the server")
        self.assertEqual(self.run_remote(server, lambda *a, **k: None), 0)
        self.assertFalse(os.path.exists(os.path.join(self.work, build_worker.LOCK_NAME)))

    def test_unsafe_scan_ids_from_the_server_are_ignored(self):
        server = FakeServer([{"session_id": "../etc", "sha256": "a" * 64}, {"session_id": "s1", "sha256": "short"}])
        with mock.patch.object(build_worker.local_build, "call", server.call):
            self.assertEqual(build_worker.remote_pending("https://scan.example.com"), [])


class DownloadTest(unittest.TestCase):
    class Response(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *args):
            self.close()

    def test_download_checks_the_sha256(self):
        payload = b"capture bytes"
        good = hashlib.sha256(payload).hexdigest()
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ, {"SCAN_SERVICE_ADMIN_API_KEY": "test-key"}):
            path = os.path.join(folder, "capture.zip")
            with mock.patch.object(build_worker.urllib.request, "urlopen", lambda request, timeout: self.Response(payload)):
                build_worker.download("https://scan.example.com", "s1", good, path)
                with open(path, "rb") as handle:
                    self.assertEqual(handle.read(), payload)
                with self.assertRaises(ValueError):
                    build_worker.download("https://scan.example.com", "s1", "0" * 64, path)

    def test_download_sends_the_admin_key(self):
        seen = {}

        def fake_open(request, timeout):
            seen["key"] = request.get_header("X-admin-api-key")
            seen["url"] = request.full_url
            return self.Response(b"")

        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ, {"SCAN_SERVICE_ADMIN_API_KEY": "test-key"}):
            with mock.patch.object(build_worker.urllib.request, "urlopen", fake_open):
                build_worker.download("https://scan.example.com", "s1", hashlib.sha256(b"").hexdigest(), os.path.join(folder, "c.zip"))
        self.assertEqual(seen, {"key": "test-key", "url": "https://scan.example.com/scan-sessions/s1/export/lidar-capture.zip"})


class MainTest(unittest.TestCase):
    def test_remote_mode_needs_the_admin_key(self):
        with mock.patch.dict(os.environ, {}, clear=True), self.assertRaises(SystemExit):
            build_worker.main(["--remote", "--server", "https://scan.example.com"])

    def test_watch_mode_keeps_running_after_an_error(self):
        class Stop(Exception):
            pass

        runs = []

        def flaky(*args):
            runs.append(args)
            if len(runs) == 1:
                raise ConnectionResetError("the connection was reset")
            return 0

        sleeps = []

        def sleep(seconds):
            sleeps.append(seconds)
            if len(sleeps) == 2:
                raise Stop()

        with mock.patch.dict(os.environ, {"SCAN_SERVICE_ADMIN_API_KEY": "test-key"}), mock.patch.object(build_worker, "run_remote", side_effect=flaky), mock.patch.object(build_worker.time, "sleep", side_effect=sleep), mock.patch("builtins.print"):
            with self.assertRaises(Stop):
                build_worker.main(["--remote", "--server", "https://scan.example.com", "--watch", "30"])
        self.assertEqual(len(runs), 2)
        self.assertEqual(sleeps, [30, 30])

    def test_without_watch_an_error_is_not_hidden(self):
        with mock.patch.dict(os.environ, {"SCAN_SERVICE_ADMIN_API_KEY": "test-key"}), mock.patch.object(build_worker, "run_remote", side_effect=ConnectionResetError("reset")):
            with self.assertRaises(ConnectionResetError):
                build_worker.main(["--remote", "--server", "https://scan.example.com"])

    def test_local_mode_needs_the_data_folder(self):
        with self.assertRaises(SystemExit):
            build_worker.main([])


class RateLimitTest(unittest.TestCase):
    def busy(self):
        return local_build.urllib.error.HTTPError("http://x/y", 429, "busy", {}, io.BytesIO(b"{}"))

    def ok(self):
        response = mock.MagicMock()
        response.__enter__.return_value = response
        response.status = 200
        response.read.return_value = b'{"received_bytes": 4}'
        return response

    def test_a_busy_answer_is_retried_after_a_wait(self):
        waits = []
        with mock.patch.object(local_build.urllib.request, "urlopen", side_effect=[self.busy(), self.ok()]):
            status, body = local_build.call("POST", "http://x/y", b"data", wait=waits.append)
        self.assertEqual(status, 200)
        self.assertEqual(body, {"received_bytes": 4})
        self.assertEqual(waits, [local_build.RATE_LIMIT_WAIT_S])

    def test_it_gives_up_after_the_last_retry(self):
        waits = []
        answers = [self.busy() for _ in range(local_build.RATE_LIMIT_RETRIES + 1)]
        with mock.patch.object(local_build.urllib.request, "urlopen", side_effect=answers):
            with self.assertRaises(ValueError):
                local_build.call("POST", "http://x/y", b"data", wait=waits.append)
        self.assertEqual(len(waits), local_build.RATE_LIMIT_RETRIES)

    def test_other_errors_are_not_retried(self):
        waits = []
        error = local_build.urllib.error.HTTPError("http://x/y", 500, "boom", {}, io.BytesIO(b"{}"))
        with mock.patch.object(local_build.urllib.request, "urlopen", side_effect=[error]):
            with self.assertRaises(ValueError):
                local_build.call("POST", "http://x/y", b"data", wait=waits.append)
        self.assertEqual(waits, [])



class RoomsFromBoxesTests(unittest.TestCase):
    def test_a_capture_of_two_rooms_is_sent_as_two_rooms(self):
        boxes = [
            {"kind": "door"}, {"kind": "wall"}, {"kind": "floor"}, {"kind": "object"},
            {"kind": "wall"}, {"kind": "floor"}, {"kind": "object"},
        ]
        rooms = local_build.rooms_from_boxes(boxes)
        self.assertEqual([[box["kind"] for box in room] for room in rooms], [["door", "wall", "floor", "object"], ["wall", "floor", "object"]])

    def test_a_single_room_stays_one_room(self):
        boxes = [{"kind": "wall"}, {"kind": "wall"}, {"kind": "floor"}, {"kind": "object"}]
        self.assertEqual(len(local_build.rooms_from_boxes(boxes)), 1)

    def test_boxes_without_a_floor_are_not_a_room(self):
        self.assertEqual(local_build.rooms_from_boxes([{"kind": "wall"}]), [])

    def test_a_room_without_a_floor_does_not_join_the_next_room(self):
        boxes = [
            {"kind": "wall", "room": 0}, {"kind": "door", "room": 0},
            {"kind": "wall", "room": 1}, {"kind": "floor", "room": 1},
        ]
        rooms = local_build.rooms_from_boxes(boxes)
        self.assertEqual([[(box["kind"], box["room"]) for box in room] for room in rooms], [[("wall", 1), ("floor", 1)]])

    def test_numbered_rooms_stay_apart_even_when_a_floor_comes_first(self):
        boxes = [{"kind": "floor", "room": 0}, {"kind": "wall", "room": 0}, {"kind": "floor", "room": 1}, {"kind": "object", "room": 1}]
        self.assertEqual([len(room) for room in local_build.rooms_from_boxes(boxes)], [2, 2])

if __name__ == "__main__":
    unittest.main()
