import argparse
import hashlib
import json
import os
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import local_build

STATE_FILE = "auto-build.json"
ZIP_FILE = "capture.zip"
META_FILE = "capture.json"
LOCK_NAME = ".build-worker.lock"
LOCK_STALE_SECONDS = 6 * 3600
MAX_ATTEMPTS = 2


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


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build the 3D model for every uploaded LiDAR capture that has none yet, one at a time, and put it on its scan.")
    parser.add_argument("--data", required=True, help="the scan-service data folder")
    parser.add_argument("--server", default="http://127.0.0.1:8089")
    parser.add_argument("--session", help="build only this scan, also when an earlier build failed")
    args = parser.parse_args(argv)
    run_queue(os.path.abspath(args.data), args.server, args.session)
    return 0


if __name__ == "__main__":
    sys.exit(main())
