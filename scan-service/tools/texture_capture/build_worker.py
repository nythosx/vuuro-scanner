import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import local_build

STATE_FILE = "auto-build.json"
ZIP_FILE = "capture.zip"
META_FILE = "capture.json"
LOCK_NAME = ".build-worker.lock"
LOCK_STALE_SECONDS = 6 * 3600
MAX_ATTEMPTS = 2
DOWNLOAD_BLOCK = 1024 * 1024


def read_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            value = json.load(handle)
    except (OSError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def write_json(path, value):
    part = path + ".part"
    with open(part, "w", encoding="utf-8") as handle:
        json.dump(value, handle)
    os.replace(part, path)


def pid_alive(pid):
    if pid <= 0:
        return False
    if os.name == "nt":
        import ctypes
        handle = ctypes.windll.kernel32.OpenProcess(0x1000, False, pid)
        if not handle:
            return False
        code = ctypes.c_ulong()
        ok = ctypes.windll.kernel32.GetExitCodeProcess(handle, ctypes.byref(code))
        ctypes.windll.kernel32.CloseHandle(handle)
        return bool(ok) and code.value == 259
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def lock_owner_alive(lock_path):
    try:
        with open(lock_path, encoding="utf-8") as handle:
            pid = int(handle.read().split()[0])
    except (OSError, ValueError, IndexError):
        return True
    return pid_alive(pid)


def acquire(lock_path):
    for _ in range(2):
        try:
            handle = os.open(lock_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            try:
                age = time.time() - os.path.getmtime(lock_path)
            except OSError:
                continue
            if age < LOCK_STALE_SECONDS and lock_owner_alive(lock_path):
                return False
            try:
                os.remove(lock_path)
            except OSError:
                return False
            continue
        with os.fdopen(handle, "w") as out:
            out.write(f"{os.getpid()} {int(time.time())}")
        return True
    return False


def release(lock_path):
    try:
        os.remove(lock_path)
    except OSError:
        pass


def capture_sha(session_dir, meta):
    value = meta.get("sha256") if isinstance(meta, dict) else None
    if isinstance(value, str) and len(value) == 64:
        return value
    digest = hashlib.sha256()
    with open(os.path.join(session_dir, ZIP_FILE), "rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def pending(captures_root, only=None, tried=()):
    found = []
    try:
        names = sorted(os.listdir(captures_root))
    except OSError:
        return found
    for name in names:
        if only and name != only:
            continue
        session_dir = os.path.join(captures_root, name)
        zip_path = os.path.join(session_dir, ZIP_FILE)
        if not os.path.isfile(zip_path):
            continue
        meta = read_json(os.path.join(session_dir, META_FILE)) or {}
        try:
            sha = capture_sha(session_dir, meta)
        except OSError:
            continue
        if (name, sha) in tried:
            continue
        state = read_json(os.path.join(session_dir, STATE_FILE)) or {}
        if state.get("sha256") == sha:
            if state.get("state") == "done":
                continue
            if int(state.get("attempts") or 0) >= MAX_ATTEMPTS and not only:
                continue
        found.append((name, session_dir, zip_path, sha, int(state.get("attempts") or 0) if state.get("sha256") == sha else 0))
    found.sort(key=lambda item: os.path.getmtime(item[2]))
    return found


def build_one(item, builds_root, server, log):
    name, session_dir, zip_path, sha, attempts = item
    state_path = os.path.join(session_dir, STATE_FILE)
    state = {"state": "running", "sha256": sha, "attempts": attempts + 1, "started": time.time(), "finished": None, "error": None}
    write_json(state_path, state)
    folder = os.path.join(builds_root, name)
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    log(f"building the 3D model for scan {name} from {os.path.getsize(zip_path)} bytes")
    try:
        status = local_build.Status(folder)
        local_build.run(zip_path, folder, server, 0, status=status, log=log, options={"session_id": name})
        final = status.data
        state["state"] = "done" if final.get("state") == "done" else "failed"
        state["error"] = final.get("error")
    except Exception as error:
        state["state"] = "failed"
        state["error"] = f"{type(error).__name__}: {error}"
    finally:
        state["finished"] = time.time()
        write_json(state_path, state)
        shutil.rmtree(folder, ignore_errors=True)
    log(f"scan {name}: {state['state']}" + (f", {state['error']}" if state["error"] else ""))
    return state["state"] == "done"


def run_queue(data_root, server, only=None, log=print):
    captures_root = os.path.join(data_root, "lidar-capture")
    builds_root = os.path.join(data_root, "auto-builds")
    os.makedirs(builds_root, exist_ok=True)
    lock_path = os.path.join(builds_root, LOCK_NAME)
    built = 0
    tried = set()
    while True:
        if not acquire(lock_path):
            return built
        try:
            queue = pending(captures_root, only, tried)
            for item in queue:
                tried.add((item[0], item[3]))
                if build_one(item, builds_root, server, log):
                    built += 1
        finally:
            release(lock_path)
        if only or not pending(captures_root, None, tried):
            return built


def safe_name(name):
    return isinstance(name, str) and 0 < len(name) <= 64 and re.fullmatch(r"[A-Za-z0-9\-]+", name) is not None


def remote_pending(server, only=None, tried=()):
    query = "?session=" + urllib.parse.quote(only, safe="") if only else ""
    _, body = local_build.call("GET", f"{server}/admin/auto-builds{query}", None, None, local_build.admin_headers(), timeout=60)
    items = body.get("pending") if isinstance(body, dict) else None
    found = []
    for item in items if isinstance(items, list) else []:
        if not isinstance(item, dict):
            continue
        name, sha = item.get("session_id"), item.get("sha256")
        if not safe_name(name) or not isinstance(sha, str) or re.fullmatch(r"[0-9a-f]{64}", sha) is None:
            continue
        if (name, sha) in tried:
            continue
        found.append((name, sha, int(item.get("bytes") or 0)))
    return found


def report(server, name, sha, state, error=None, log=print):
    body = {"state": state, "sha256": sha}
    if error:
        body["error"] = str(error)[:500]
    try:
        local_build.call("POST", f"{server}/admin/auto-builds/{name}/state", body, None, local_build.admin_headers(), timeout=60)
    except ValueError as failure:
        log(f"could not report {state} for scan {name}: {failure}")
        return False
    return True


def download(server, name, sha, path):
    request = urllib.request.Request(f"{server}/scan-sessions/{name}/export/lidar-capture.zip", headers=local_build.admin_headers())
    digest = hashlib.sha256()
    try:
        with urllib.request.urlopen(request, timeout=300) as response, open(path, "wb") as out:
            for block in iter(lambda: response.read(DOWNLOAD_BLOCK), b""):
                digest.update(block)
                out.write(block)
    except urllib.error.HTTPError as failure:
        raise ValueError(f"the Scan Service answered HTTP {failure.code} for the capture of scan {name}")
    except urllib.error.URLError as failure:
        raise ValueError(f"could not download the capture of scan {name}: {failure.reason}")
    if digest.hexdigest() != sha:
        raise ValueError(f"the downloaded capture of scan {name} does not match its sha256")


def build_one_remote(item, work_root, server, log):
    name, sha, size = item
    if not report(server, name, sha, "running", log=log):
        return False
    folder = os.path.join(work_root, name)
    state, error = "failed", None
    try:
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(folder, exist_ok=True)
        zip_path = os.path.join(folder, ZIP_FILE)
        log(f"downloading the capture of scan {name} ({size} bytes)")
        download(server, name, sha, zip_path)
        log(f"building the 3D model for scan {name}")
        status = local_build.Status(folder)
        local_build.run(zip_path, folder, server, 0, status=status, log=log, options={"session_id": name})
        state = "done" if status.data.get("state") == "done" else "failed"
        error = status.data.get("error")
    except Exception as failure:
        error = f"{type(failure).__name__}: {failure}"
    finally:
        shutil.rmtree(folder, ignore_errors=True)
        report(server, name, sha, state, error if state == "failed" else None, log)
    log(f"scan {name}: {state}" + (f", {error}" if state == "failed" and error else ""))
    return state == "done"


def run_remote(server, work_root, only=None, log=print):
    os.makedirs(work_root, exist_ok=True)
    lock_path = os.path.join(work_root, LOCK_NAME)
    built = 0
    tried = set()
    while True:
        if not acquire(lock_path):
            return built
        try:
            try:
                queue = remote_pending(server, only, tried)
            except ValueError as failure:
                log(f"could not read the build queue: {failure}")
                return built
            for item in queue:
                tried.add((item[0], item[1]))
                if build_one_remote(item, work_root, server, log):
                    built += 1
        finally:
            release(lock_path)
        if only or not queue:
            return built


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build the 3D model for every uploaded LiDAR capture that has none yet, one at a time, and put it on its scan.")
    parser.add_argument("--data", help="the scan-service data folder, when the worker runs on the same computer as the Scan Service")
    parser.add_argument("--server", default="http://127.0.0.1:8089")
    parser.add_argument("--session", help="build only this scan, also when an earlier build failed")
    parser.add_argument("--remote", action="store_true", help="run on a separate build computer: read the queue from --server, download each capture and upload the model back")
    parser.add_argument("--work", default=os.path.join(tempfile.gettempdir(), "vuuro-build-worker"), help="folder for the downloaded capture and the build files in remote mode")
    parser.add_argument("--watch", type=int, default=0, help="in remote mode, check the queue again every this many seconds instead of stopping")
    args = parser.parse_args(argv)
    server = args.server.rstrip("/")
    if not args.remote:
        if not args.data:
            parser.error("--data is required unless --remote is given")
        run_queue(os.path.abspath(args.data), server, args.session)
        return 0
    if not os.environ.get("SCAN_SERVICE_ADMIN_API_KEY"):
        parser.error("remote mode needs SCAN_SERVICE_ADMIN_API_KEY in the environment")
    if args.watch < 0 or (args.watch and args.session):
        parser.error("--watch must be positive and cannot be combined with --session")
    while True:
        try:
            run_remote(server, os.path.abspath(args.work), args.session)
        except Exception as failure:
            if not args.watch:
                raise
            print(f"the build worker hit an error and checks the queue again in {args.watch} s: {type(failure).__name__}: {failure}", flush=True)
        if not args.watch:
            return 0
        time.sleep(args.watch)


if __name__ == "__main__":
    sys.exit(main())
