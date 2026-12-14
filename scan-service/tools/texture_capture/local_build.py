import argparse
import hashlib
import json
import math
import os
import shutil
import sys
import time
import traceback
import urllib.error
import urllib.request
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import highlights
import photo_model
import plan3d

CHUNK_BYTES = 4 * 1024 * 1024
STEPS = [
    ("session", "Read the capture and find or create the scan"),
    ("photo", "Build the Photo model"),
    ("plan", "Build the 3D plan"),
    ("upload", "Send the model and the plan"),
]


def rooms_from_boxes(boxes):
    if any("room" in box for box in boxes):
        groups = {}
        for box in boxes:
            groups.setdefault(box.get("room"), []).append(box)
        return [room for room in groups.values() if any(item.get("kind") == "floor" for item in room)]
    rooms = []
    current = []
    for box in boxes:
        starts_room = box.get("kind") in ("wall", "door", "window", "opening")
        if starts_room and any(item.get("kind") == "floor" for item in current):
            rooms.append(current)
            current = []
        current.append(box)
    if current:
        rooms.append(current)
    return [room for room in rooms if any(item.get("kind") == "floor" for item in room)]


def raw_capture_from_boxes(boxes, room_name="attic"):
    def position(box):
        transform = box["transform"]
        return [transform[12], transform[13], transform[14]]

    def yaw(box):
        transform = box["transform"]
        return round(math.degrees(math.atan2(-transform[2], transform[0])), 1)

    out = {
        "story": 0,
        "floors": [],
        "walls": [],
        "doors": [],
        "windows": [],
        "openings": [],
        "objects": [],
        "room_type": {"guess": room_name, "guess_source": "roomplan_section", "confirmed": room_name},
    }
    for number, box in enumerate(boxes, start=1):
        kind = box.get("kind")
        base = {
            "identifier": f"{kind}-{number:04d}",
            "category": box.get("category") or kind,
            "confidence": "high",
            "dimensions": [float(x) for x in box.get("dimensions", [0, 0, 0])],
        }
        has_pose = len(box.get("transform") or []) == 16
        if kind == "floor" and len(box.get("corners") or []) >= 3:
            base["polygonCorners"] = box["corners"]
            out["floors"].append(base)
        elif kind in ("wall", "door", "window", "opening") and has_pose:
            base.update({"polygonCorners": [], "position": position(box), "yawDeg": yaw(box), "transform": box["transform"]})
            out[kind + "s"].append(base)
        elif kind == "object" and has_pose:
            base.update({"position": position(box), "yawDeg": yaw(box), "transform": box["transform"]})
            out["objects"].append(base)
    return out


class Status:
    def __init__(self, folder):
        self.path = os.path.join(folder, "status.json")
        self.data = {
            "state": "running",
            "steps": [{"id": key, "label": label, "state": "waiting"} for key, label in STEPS],
            "detail": "",
            "error": None,
            "tour_url": None,
            "session_id": None,
            "started": time.time(),
            "finished": None,
        }
        self.save()

    def save(self):
        part = self.path + ".part"
        with open(part, "w", encoding="utf-8") as handle:
            json.dump(self.data, handle)
        os.replace(part, self.path)

    def step(self, key, state):
        for entry in self.data["steps"]:
            if entry["id"] == key:
                entry["state"] = state
        self.save()

    def detail(self, text):
        self.data["detail"] = str(text)[-300:]
        self.save()

    def fail(self, message):
        self.data["state"] = "failed"
        self.data["error"] = message
        self.data["finished"] = time.time()
        self.save()

    def done(self, tour_url):
        self.data["state"] = "done"
        self.data["tour_url"] = tour_url
        self.data["finished"] = time.time()
        self.save()


RATE_LIMIT_RETRIES = 3
RATE_LIMIT_WAIT_S = 30


def call(method, url, body=None, token=None, headers=None, timeout=300, wait=time.sleep):
    request_headers = {"Content-Type": "application/json"} if isinstance(body, (dict, list)) else {}
    if token:
        request_headers["X-Scan-Access-Token"] = token
    request_headers.update(headers or {})
    data = json.dumps(body).encode("utf-8") if isinstance(body, (dict, list)) else body
    for attempt in range(RATE_LIMIT_RETRIES + 1):
        request = urllib.request.Request(url, data=data, method=method, headers=request_headers)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                raw = response.read().decode("utf-8")
                return response.status, json.loads(raw) if raw else {}
        except urllib.error.HTTPError as error:
            detail = error.read().decode("utf-8", "replace")[:300]
            if error.code == 429 and attempt < RATE_LIMIT_RETRIES:
                print(f"the Scan Service is busy (HTTP 429) for {method} {url}, waiting {RATE_LIMIT_WAIT_S} s", flush=True)
                wait(RATE_LIMIT_WAIT_S)
                continue
            raise ValueError(f"the Scan Service answered HTTP {error.code} for {method} {url}: {detail}")
        except urllib.error.URLError as error:
            raise ValueError(f"could not reach {url}: {error.reason}")


def upload_model(base, session_id, auth, glb_path, progress=lambda done, total: None):
    total = os.path.getsize(glb_path)
    digest = hashlib.sha256()
    with open(glb_path, "rb") as handle:
        offset = 0
        while offset < total:
            chunk = handle.read(CHUNK_BYTES)
            digest.update(chunk)
            call("POST", f"{base}/scan-sessions/{session_id}/lidar-model/chunks", chunk, None, dict(auth, **{"Content-Type": "application/octet-stream", "X-Upload-Offset": str(offset), "X-Upload-Total": str(total)}))
            offset += len(chunk)
            progress(offset, total)
    call("POST", f"{base}/scan-sessions/{session_id}/lidar-model/complete", {"total_bytes": total, "sha256": digest.hexdigest()}, None, auth)


def upload_plan(base, session_id, auth, glb_path):
    with open(glb_path, "rb") as handle:
        data = handle.read()
    call("POST", f"{base}/scan-sessions/{session_id}/lidar-plan", data, None, dict(auth, **{"Content-Type": "model/gltf-binary"}))


def upload_highlights(base, session_id, auth, zip_path):
    with open(zip_path, "rb") as handle:
        data = handle.read()
    call("POST", f"{base}/scan-sessions/{session_id}/lidar-highlights", data, None, dict(auth, **{"Content-Type": "application/zip"}))


def read_options(path):
    if not path:
        return {}
    with open(path, encoding="utf-8") as handle:
        options = json.load(handle)
    if not isinstance(options, dict):
        raise ValueError("the build options are not a JSON object")
    return options


def admin_headers():
    key = os.environ.get("SCAN_SERVICE_ADMIN_API_KEY", "")
    if not key:
        raise ValueError("this server has no admin key set, so the build cannot add the model to an existing scan")
    return {"X-Admin-Api-Key": key}


def capture_session_id(zip_path):
    with zipfile.ZipFile(zip_path) as archive:
        names = {info.filename for info in archive.infolist() if not info.is_dir()}
        prefix = photo_model.capture_prefix(names)
        capture = json.loads(archive.read(prefix + "capture.json"))
    session_id = capture.get("session_id") if isinstance(capture, dict) else None
    return session_id.strip().lower() if isinstance(session_id, str) and session_id.strip() else None


def find_or_create(base, options, name, boxes, zip_path=None):
    session_id = options.get("session_id")
    from_zip = False
    if not session_id and options.get("from_zip"):
        session_id = capture_session_id(zip_path)
        if not session_id:
            raise ValueError("this capture zip does not say which scan it belongs to (it was exported by an older app). Fill in the scan ID, or choose Make a new scan")
        from_zip = True
    if session_id:
        auth = admin_headers()
        try:
            _, session = call("GET", f"{base}/scan-sessions/{session_id}", None, None, auth)
        except ValueError as error:
            if "HTTP 404" in str(error) or "HTTP 401" in str(error):
                if from_zip:
                    raise ValueError(f"this capture was made for scan {session_id}, which is not on this server. Fill in the ID of a scan on this server, or choose Make a new scan")
                raise ValueError(f"there is no scan with the ID {session_id} on this server, or this server did not accept its own admin key")
            raise
        return str(session.get("id") or session_id), auth, False
    identity = dict(options.get("new") or {})
    if not identity:
        identity = {"property_id": "local-build", "unit_id": name[:60], "organisation_id": "local", "purpose": "listing", "floor": "Ground floor"}
    body = {"occupied": False}
    body.update(identity)
    app_key = os.environ.get("SCAN_SERVICE_APP_KEY", "")
    _, session = call("POST", f"{base}/scan-sessions", body, None, {"X-Scan-App-Key": app_key} if app_key else None)
    session_id, token = str(session["id"]), str(session["access_token"])
    auth = {"X-Scan-Access-Token": token}
    for room in rooms_from_boxes(boxes) or [boxes]:
        call("POST", f"{base}/scan-sessions/{session_id}/capture", {"raw_capture": raw_capture_from_boxes(room)}, None, auth)
    return session_id, auth, True


def run(zip_path, folder, server, max_frames=0, status=None, log=print, options=None):
    status = status or Status(folder)
    options = options or {}
    base = server.rstrip("/")
    work = os.path.join(folder, "work")
    created = None
    try:
        status.step("session", "running")
        boxes = plan3d.read_boxes(zip_path)
        if not any(box.get("kind") == "floor" for box in boxes):
            raise ValueError("this zip has no roomplan_boxes.json with a floor, so there is no plan to draw")
        name = os.path.splitext(os.path.basename(zip_path))[0]
        session_id, auth, is_new = find_or_create(base, options, name, boxes, zip_path)
        if is_new:
            created = (session_id, auth)
        status.data["session_id"] = session_id
        status.step("session", "done")

        status.step("photo", "running")
        photo_path = os.path.join(folder, "photo-model.glb")
        photo_model.build(zip_path, out=photo_path, work=work, max_frames=max_frames, log=status.detail)
        status.step("photo", "done")

        status.step("plan", "running")
        plan_path = os.path.join(folder, "3d-plan.glb")
        plan3d.build(zip_path, out=plan_path, work=os.path.join(folder, "plan-work"), log=status.detail)
        status.step("plan", "done")

        status.step("upload", "running")
        upload_model(base, session_id, auth, photo_path, lambda done, total: status.detail(f"model {done * 100 // total}%"))
        upload_plan(base, session_id, auth, plan_path)
        created = None
        try:
            highlights_path = os.path.join(folder, "highlights.zip")
            highlights.build(zip_path, highlights_path, log=status.detail)
            upload_highlights(base, session_id, auth, highlights_path)
        except Exception as highlight_error:
            status.detail(f"The model and the plan are on the scan, but its photos were not added: {highlight_error}")
        status.step("upload", "done")
        try:
            _, tour = call("GET", f"{base}/scan-sessions/{session_id}/tour.json", None, None, auth)
            tour_url = str(tour.get("viewer_url") or "")
        except ValueError as tour_error:
            tour_url = ""
            status.detail(f"The model and the plan are on the scan, but its tour link could not be read: {tour_error}")
        status.done(tour_url)
    except Exception as error:
        log(traceback.format_exc())
        if created is not None:
            try:
                call("DELETE", f"{base}/scan-sessions/{created[0]}", None, None, created[1])
                status.data["session_id"] = None
            except ValueError as cleanup_error:
                log(f"could not remove the new scan {created[0]}: {cleanup_error}")
        for entry in status.data["steps"]:
            if entry["state"] == "running":
                entry["state"] = "failed"
        status.fail(str(error))
        remove_build_files(folder, log)


def remove_build_files(folder, log):
    for name in ("capture.zip", "photo-model.glb", "3d-plan.glb"):
        try:
            os.remove(os.path.join(folder, name))
        except FileNotFoundError:
            pass
        except OSError as error:
            log(f"could not remove {name}: {error}")
    for name in ("work", "plan-work"):
        shutil.rmtree(os.path.join(folder, name), ignore_errors=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build the Photo model and the 3D plan from a capture zip and put them on a scan of a Scan Service.")
    parser.add_argument("zip")
    parser.add_argument("--folder", required=True, help="folder for the work files and status.json")
    parser.add_argument("--server", default="http://127.0.0.1:8089")
    parser.add_argument("--options", help="JSON file with session_id (add to that scan), from_zip (add to the scan named in the zip) or new (property_id, unit_id, organisation_id, purpose, floor) and max_frames")
    parser.add_argument("--max-frames", type=int, default=None, help="use at most this many photos for a quicker preview")
    args = parser.parse_args(argv)
    os.makedirs(args.folder, exist_ok=True)
    options = read_options(args.options)
    max_frames = args.max_frames if args.max_frames is not None else int(options.get("max_frames") or 0)
    run(os.path.abspath(args.zip), os.path.abspath(args.folder), args.server, max_frames, options=options)
    return 0


if __name__ == "__main__":
    sys.exit(main())
