import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import traceback
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import photo_model

HERE = os.path.dirname(os.path.abspath(__file__))
PAGE = os.path.join(HERE, "photo_model_app.html")
VENDOR = os.path.normpath(os.path.join(HERE, "..", "..", "public", "tour", "vendor", "three"))
MAX_UPLOAD_BYTES = 4 * 1024 * 1024 * 1024
LOG_LINES = 40
TYPES = {".js": "text/javascript", ".html": "text/html; charset=utf-8", ".glb": "model/gltf-binary", ".json": "application/json"}


def safe_stem(filename):
    stem = os.path.splitext(os.path.basename(filename or ""))[0]
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", stem).strip("._")[:80]
    return stem or "capture"


class Job:
    def __init__(self, root):
        self.root = root
        self.lock = threading.Lock()
        self.state = "idle"
        self.name = None
        self.lines = []
        self.report = None
        self.error = None
        self.glb = None
        self.started = None
        self.finished = None
        self.uploaded = 0
        self.total = 0

    def snapshot(self):
        with self.lock:
            now = self.finished or time.time()
            return {
                "state": self.state,
                "name": self.name,
                "lines": self.lines[-LOG_LINES:],
                "report": self.report,
                "error": self.error,
                "seconds": round(now - self.started) if self.started else 0,
                "uploaded_bytes": self.uploaded,
                "total_bytes": self.total,
                "folder": self.root,
            }

    def busy(self):
        with self.lock:
            return self.state in ("uploading", "running")

    def begin_upload(self, name, total):
        with self.lock:
            if self.state in ("uploading", "running"):
                return False
            self.state, self.name, self.total, self.uploaded = "uploading", name, total, 0
            self.lines, self.report, self.error, self.glb = [], None, None, None
            self.started, self.finished = time.time(), None
            return True

    def log(self, line):
        with self.lock:
            self.lines.append(str(line))

    def fail(self, message):
        with self.lock:
            self.state, self.error, self.finished = "failed", message, time.time()

    def run(self, zip_path):
        with self.lock:
            self.state = "running"
        try:
            report = photo_model.build(zip_path, log=self.log)
        except (OSError, ValueError) as error:
            self.fail(str(error))
            return
        except Exception as error:
            self.log(traceback.format_exc())
            self.fail(f"the build stopped on an unexpected error: {error}")
            return
        with self.lock:
            self.state, self.report, self.glb, self.finished = "done", report, report["glb"], time.time()


def open_folder(path):
    try:
        if hasattr(os, "startfile"):
            os.startfile(path)
            return True
        opener = "open" if sys.platform == "darwin" else "xdg-open"
        subprocess.Popen([opener, path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True
    except OSError:
        return False


def make_handler(job, port):
    allowed_hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def send(self, status, body, kind="application/json"):
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def send_file(self, path):
            kind = TYPES.get(os.path.splitext(path)[1].lower(), "application/octet-stream")
            size = os.path.getsize(path)
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            with open(path, "rb") as handle:
                shutil.copyfileobj(handle, self.wfile, 1024 * 1024)

        def trusted(self, write):
            if self.headers.get("Host") not in allowed_hosts:
                self.send(403, {"error": "open this page at http://127.0.0.1:%d" % port})
                return False
            if write and self.headers.get("X-Photo-Model") != "1":
                self.send(403, {"error": "this request did not come from the Photo model page"})
                return False
            return True

        def do_GET(self):
            if not self.trusted(False):
                return
            path = urlparse(self.path).path
            if path == "/":
                self.send_file(PAGE)
            elif path == "/status":
                self.send(200, job.snapshot())
            elif path == "/model.glb":
                glb = job.snapshot()["state"] == "done" and job.glb
                if glb and os.path.isfile(glb):
                    self.send_file(glb)
                else:
                    self.send(404, {"error": "no Photo model is ready yet"})
            elif path.startswith("/vendor/"):
                name = path[len("/vendor/"):]
                if name in os.listdir(VENDOR) and os.path.isfile(os.path.join(VENDOR, name)):
                    self.send_file(os.path.join(VENDOR, name))
                else:
                    self.send(404, {"error": "not found"})
            else:
                self.send(404, {"error": "not found"})

        def do_POST(self):
            if not self.trusted(True):
                return
            url = urlparse(self.path)
            if url.path == "/upload":
                self.upload(parse_qs(url.query).get("name", [""])[0])
            elif url.path == "/open-folder":
                if open_folder(job.root):
                    self.send(200, {"opened": job.root})
                else:
                    self.send(200, {"opened": None, "folder": job.root})
            else:
                self.send(404, {"error": "not found"})

        def upload(self, filename):
            length = self.headers.get("Content-Length", "")
            if not length.isdigit() or int(length) <= 0:
                self.send(411, {"error": "the upload has no size"})
                return
            total = int(length)
            if total > MAX_UPLOAD_BYTES:
                self.send(413, {"error": "the zip is larger than 4 GB"})
                return
            if not filename.lower().endswith(".zip"):
                self.send(422, {"error": "drop the .zip that the app exported"})
                return
            stem = safe_stem(filename)
            if not job.begin_upload(stem, total):
                self.send(409, {"error": "a Photo model is already being built, wait for it to finish"})
                return
            os.makedirs(job.root, exist_ok=True)
            target = os.path.join(job.root, stem + ".zip")
            part = target + ".part"
            remaining = total
            try:
                with open(part, "wb") as sink:
                    while remaining > 0:
                        chunk = self.rfile.read(min(remaining, 1024 * 1024))
                        if not chunk:
                            break
                        sink.write(chunk)
                        remaining -= len(chunk)
                        with job.lock:
                            job.uploaded = total - remaining
                if remaining:
                    raise OSError(f"the upload stopped after {total - remaining} of {total} bytes")
                os.replace(part, target)
            except OSError as error:
                if os.path.exists(part):
                    os.remove(part)
                job.fail(str(error))
                self.send(400, {"error": str(error)})
                return
            threading.Thread(target=job.run, args=(target,), daemon=True).start()
            self.send(202, {"accepted": stem})

    return Handler


def main(argv=None):
    parser = argparse.ArgumentParser(description="Page on this PC to build the Photo model from a capture zip: drop the zip, wait, look at the result.")
    parser.add_argument("--folder", default=os.path.join(os.path.expanduser("~"), "VuuroPhotoModels"), help="where the zips, unpacked captures and Photo models go")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--no-browser", action="store_true", help="do not open the page in the browser")
    args = parser.parse_args(argv)
    if not os.path.isdir(VENDOR):
        print(f"error: the 3D viewer files are missing at {VENDOR}", file=sys.stderr)
        return 1
    job = Job(os.path.abspath(args.folder))
    try:
        server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(job, args.port))
    except OSError as error:
        print(f"error: port {args.port} is not free ({error}); start with --port and another number", file=sys.stderr)
        return 1
    url = f"http://127.0.0.1:{args.port}/"
    print(f"Photo model page: {url}  (files go to {job.root}; close this window to stop)")
    if not args.no_browser:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
