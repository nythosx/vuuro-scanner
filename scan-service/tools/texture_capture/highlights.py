import io
import json
import math
import os
import zipfile

import numpy as np
from PIL import Image

import photo_model
import pose_resets
import texture_capture

MIN_COUNT = 8
MAX_COUNT = 40
METRES_PER_PHOTO = 2.5
MAX_MOTION_DEG_S = 60.0
MAX_MOTION_M_S = 0.5
KEEP_SHARPEST_SHARE = 0.4
STEEP_LOOK = 0.7
METRES_SCALE = 1.2
DEGREES_SCALE = 45.0
MIN_SPREAD = 0.6
LONG_SIDE_PX = 1600
JPEG_QUALITY = 80
FILE_PATTERN = "highlight-%03d.jpg"
MANIFEST = "highlights.json"


def column_major(values):
    return np.array(values, dtype=np.float64).reshape(4, 4).T


def frame_geometry(meta):
    pose = column_major(meta["camera_transform"])
    right = pose[:3, 0]
    up = pose[:3, 1]
    forward = -pose[:3, 2]
    return pose[:3, 3], right, up, forward


def turns_needed(right, up):
    side = float(right[1])
    top = float(up[1])
    if abs(side) < 0.2 and abs(top) < 0.2:
        return 0
    if abs(top) >= abs(side):
        return 0 if top > 0 else 2
    return 3 if side < 0 else 1


def upright(image, turns):
    if turns == 1:
        return image.transpose(Image.ROTATE_90)
    if turns == 2:
        return image.transpose(Image.ROTATE_180)
    if turns == 3:
        return image.transpose(Image.ROTATE_270)
    return image


def read_frames(zip_path):
    frames = []
    with zipfile.ZipFile(zip_path) as archive:
        names = {item.filename for item in archive.infolist() if not item.is_dir()}
        prefix = photo_model.capture_prefix(names)
        for name in sorted(n for n in names if n.startswith(prefix + "frames/") and n.endswith(".json")):
            try:
                meta = json.loads(archive.read(name))
                if len(meta.get("camera_transform") or []) != 16 or not meta.get("image"):
                    continue
                if prefix + "frames/" + meta["image"] not in names:
                    continue
                position, right, up, forward = frame_geometry(meta)
            except (ValueError, KeyError, TypeError):
                continue
            blur = meta.get("blur_px_estimate")
            frames.append({
                "index": int(meta.get("index", len(frames))),
                "image": prefix + "frames/" + meta["image"],
                "position": position,
                "forward": forward,
                "turns": turns_needed(right, up),
                "blur": float(blur) if isinstance(blur, (int, float)) else None,
                "deg_s": float(meta.get("motion_deg_per_s") or 0.0),
                "m_s": float(meta.get("motion_m_per_s") or 0.0),
                "tracking": meta.get("tracking"),
                "width": int(meta.get("image_width") or 0),
                "height": int(meta.get("image_height") or 0),
            })
        resets = []
        if prefix + "capture.json" in names:
            try:
                resets = pose_resets.from_manifest(json.loads(archive.read(prefix + "capture.json")))
            except ValueError:
                resets = []
    frames.sort(key=lambda f: f["index"])
    if resets:
        frames = pose_resets.keyframes_after(frames, resets)[0]
    return texture_capture.steady_frames(frames, pose_resets.restart_keyframes(resets))[0]


def path_length(frames):
    total = 0.0
    for before, after in zip(frames, frames[1:]):
        total += float(np.linalg.norm(after["position"] - before["position"]))
    return total


def level_only(frames):
    level = [f for f in frames if abs(float(f["forward"][1])) <= STEEP_LOOK]
    return level if len(level) >= MIN_COUNT else frames


def usable(frames):
    good = [f for f in frames if f["tracking"] in (None, "normal") and f["deg_s"] <= MAX_MOTION_DEG_S and f["m_s"] <= MAX_MOTION_M_S]
    measured = sorted(f["blur"] for f in good if f["blur"] is not None)
    if measured:
        limit = measured[max(0, int(len(measured) * KEEP_SHARPEST_SHARE) - 1)]
        sharp = [f for f in good if f["blur"] is None or f["blur"] <= limit]
        if len(sharp) >= MIN_COUNT:
            return level_only(sharp)
    return level_only(good) if len(good) >= MIN_COUNT else list(frames)


def quality(frame, worst_blur):
    sharp = 1.0 - (min(frame["blur"], worst_blur) / worst_blur if frame["blur"] is not None and worst_blur > 0 else 0.5)
    level = 1.0 - 0.6 * min(abs(float(frame["forward"][1])) / STEEP_LOOK, 1.0)
    return 0.1 + 0.5 * sharp + 0.4 * level


def heading(frame):
    return math.atan2(float(frame["forward"][0]), float(frame["forward"][2]))


def apart(a, b):
    metres = math.hypot(float(a["position"][0] - b["position"][0]), float(a["position"][2] - b["position"][2]))
    turn = abs((math.degrees(heading(a) - heading(b)) + 180.0) % 360.0 - 180.0)
    return math.hypot(metres / METRES_SCALE, turn / DEGREES_SCALE)


def wanted(frames):
    return int(max(MIN_COUNT, min(MAX_COUNT, round(path_length(frames) / METRES_PER_PHOTO))))


def select(frames, count=None):
    if not frames:
        return []
    pool = usable(frames)
    count = min(count or wanted(frames), len(pool))
    blurs = [f["blur"] for f in pool if f["blur"] is not None]
    worst = max(blurs) if blurs else 1.0
    scores = {f["index"]: quality(f, worst) for f in pool}
    chosen = [max(pool, key=lambda f: scores[f["index"]])]
    nearest = {f["index"]: apart(f, chosen[0]) for f in pool}
    while len(chosen) < count:
        best = max((f for f in pool if f not in chosen), key=lambda f: nearest[f["index"]] * (0.5 + scores[f["index"]]), default=None)
        if best is None:
            break
        if nearest[best["index"]] < MIN_SPREAD and len(chosen) >= MIN_COUNT:
            break
        chosen.append(best)
        for f in pool:
            nearest[f["index"]] = min(nearest[f["index"]], apart(f, best))
    for rank, frame in enumerate(chosen, start=1):
        frame["rank"] = rank
    chosen.sort(key=lambda f: f["index"])
    return chosen


def encode(archive, frame):
    image = Image.open(io.BytesIO(archive.read(frame["image"]))).convert("RGB")
    image = upright(image, frame["turns"])
    scale = LONG_SIDE_PX / max(image.size)
    if scale < 1.0:
        image = image.resize((max(1, round(image.width * scale)), max(1, round(image.height * scale))), Image.LANCZOS)
    buffer = io.BytesIO()
    image.save(buffer, "JPEG", quality=JPEG_QUALITY, optimize=True)
    return buffer.getvalue(), image.size


def build(zip_path, out, count=None, log=print):
    frames = read_frames(zip_path)
    if not frames:
        raise ValueError("the capture has no frames with a picture")
    chosen = select(frames, count)
    photos = []
    with zipfile.ZipFile(zip_path) as source, zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as target:
        for number, frame in enumerate(chosen, start=1):
            data, size = encode(source, frame)
            name = FILE_PATTERN % number
            target.writestr(name, data)
            photos.append({
                "file": name,
                "index": frame["index"],
                "rank": frame["rank"],
                "position_m": [round(float(v), 3) for v in frame["position"]],
                "forward": [round(float(frame["forward"][0]), 3), round(float(frame["forward"][2]), 3)],
                "width": size[0],
                "height": size[1],
            })
        target.writestr(MANIFEST, json.dumps({"version": 1, "of": len(frames), "photos": photos}))
    log(f"picked {len(photos)} of {len(frames)} pictures for the Photos button")
    return photos
