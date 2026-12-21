import argparse
import io
import json
import math
import os
import sys
import zipfile

import numpy as np

import sharpness

BLURRY_PX = 6.0
REFERENCE_WIDTH = 1920
HEAT_NAMES = {0: "nominal", 1: "fair", 2: "serious", 3: "critical"}


class Source:
    def __init__(self, path):
        self.path = path
        self.zip = zipfile.ZipFile(path) if zipfile.is_zipfile(path) else None
        self.root = self._root()

    def _root(self):
        if not self.zip:
            return self.path
        names = [n for n in self.zip.namelist() if n.endswith("capture.json")]
        if not names:
            raise ValueError("no capture.json in the zip")
        return min(names, key=len)[: -len("capture.json")]

    def names(self, folder):
        if self.zip:
            prefix = self.root + folder + "/"
            return sorted(n[len(prefix):] for n in self.zip.namelist() if n.startswith(prefix) and "/" not in n[len(prefix):])
        full = os.path.join(self.path, folder)
        return sorted(os.listdir(full)) if os.path.isdir(full) else []

    def read(self, relative):
        if self.zip:
            return self.zip.read(self.root + relative)
        with open(os.path.join(self.path, relative), "rb") as handle:
            return handle.read()

    def json(self, relative):
        return json.loads(self.read(relative).decode("utf-8"))


def median(values):
    values = [v for v in values if isinstance(v, (int, float)) and math.isfinite(v)]
    return float(np.median(values)) if values else None


def share(count, total):
    return f"{count}/{total} ({100 * count / total:.0f}%)" if total else "0/0"


def number(value, digits=1, unit=""):
    return "not logged" if value is None else f"{value:.{digits}f}{unit}"


def load_frames(source):
    frames = []
    for name in source.names("frames"):
        if name.endswith(".json"):
            try:
                frames.append(source.json("frames/" + name))
            except (ValueError, KeyError):
                continue
    return frames


def measured_sharpness(source, frames, limit):
    picked = frames if limit <= 0 or len(frames) <= limit else [frames[int(i)] for i in np.linspace(0, len(frames) - 1, limit)]
    out = []
    for meta in picked:
        image = meta.get("image")
        if not image:
            continue
        try:
            value = sharpness.energy(io.BytesIO(source.read("frames/" + image)))
        except KeyError:
            value = None
        if value is not None:
            out.append((meta, value))
    return out


def report(path, measure=0):
    source = Source(path)
    capture = source.json("capture.json")
    frames = load_frames(source)
    lines = []
    add = lines.append
    name = os.path.basename(os.path.normpath(path))
    add(f"Capture {name}")
    add(f"  device {capture.get('device', '?')}, iOS {capture.get('system_version', '?')}, {number(capture.get('duration_s'), 0, ' s')} long")
    config = capture.get("config_after") or {}
    if "video_width" in config:
        add(f"  camera {config.get('video_width')}x{config.get('video_height')} at {config.get('video_fps')} fps, 4K possible {config.get('four_k_available')}, high resolution recommended {config.get('high_res_recommended')}")
    else:
        add("  camera format not logged (app before the new logs)")
    stats = capture.get("stats") or {}
    add(f"  {stats.get('frames', 0)} photos ({stats.get('frame_bytes', 0) / 1e6:.0f} MB), {stats.get('depth_only_frames', 0)} depth-only ({(stats.get('depth_only_bytes') or 0) / 1e6:.0f} MB), mesh {(stats.get('mesh_bytes') or 0) / 1e6:.0f} MB")
    add(f"  high resolution {stats.get('high_res_frames', 0) or 0} photos, {(stats.get('high_res_bytes') or 0) / 1e6:.0f} MB")
    add(f"  hottest {HEAT_NAMES.get(stats.get('worst_thermal_state', 0), '?')}, lowest free memory {stats.get('lowest_free_memory_mb', '?')} MB, write failures {stats.get('write_failures', 0)}, skipped busy frames {stats.get('skipped_busy_frames', 0)}")

    normal = [f for f in frames if not f.get("high_res")]
    high = [f for f in frames if f.get("high_res")]
    blur = [f.get("blur_px_estimate") for f in normal]
    known_blur = [b for b in blur if isinstance(b, (int, float))]
    exposure = [1000 * f["exposure_s"] for f in normal if isinstance(f.get("exposure_s"), (int, float))]
    motion = [f.get("motion_deg_per_s") for f in normal]
    light = [f.get("light_lumens") for f in normal]
    distance = [f.get("subject_distance_m") for f in normal]
    add("")
    add("Photos")
    add(f"  blurry above {BLURRY_PX:.0f} px: {share(sum(1 for b in known_blur if b > BLURRY_PX), len(known_blur))}, median blur {number(median(blur), 1, ' px')}")
    add(f"  median exposure {number(median(exposure), 1, ' ms')}, median turn {number(median(motion), 0, ' deg/s')}")
    add(f"  median light {number(median(light), 0, ' lm')}, median subject distance {number(median(distance), 2, ' m')}")
    ends = {}
    for f in normal:
        if f.get("hold_end"):
            ends[f["hold_end"]] = ends.get(f["hold_end"], 0) + 1
    if ends:
        add(f"  waits ended: {', '.join(f'{k} {v}' for k, v in sorted(ends.items()))}; sharper frame from the wait used {sum(1 for f in normal if f.get('from_held'))}")
    if high:
        high_blur = [f["blur_px_estimate"] * REFERENCE_WIDTH / f["image_width"] for f in high if isinstance(f.get("blur_px_estimate"), (int, float)) and f.get("image_width")]
        add(f"  high resolution: {len(high)} at {high[0].get('image_width')}x{high[0].get('image_height')}, median blur {number(median(high_blur), 1, ' px')} at 1920 wide")

    if measure:
        picked = measured_sharpness(source, normal, measure)
        if picked:
            values = np.array([v for _, v in picked])
            estimate = np.array([m.get("blur_px_estimate") or 0 for m, _ in picked], dtype=float)
            add(f"  measured sharpness on {len(picked)} photos: median {np.median(values):.1f}, sharpest {values.max():.1f}, blurriest {values.min():.1f}")
            if len(picked) > 3 and estimate.std() > 0 and values.std() > 0:
                add(f"  estimate vs measured agreement (should be negative): {np.corrcoef(estimate, values)[0, 1]:.2f}")
            order = np.argsort(values)
            add(f"  blurriest: {', '.join(picked[i][0].get('image', '?') for i in order[:3])}")
            add(f"  sharpest: {', '.join(picked[i][0].get('image', '?') for i in order[-3:])}")

    for room in capture.get("room_reports") or []:
        add("")
        add(f"Room {room.get('room')}: {room.get('keyframes', 0)} photos in {number(room.get('duration_s'), 0, ' s')}")
        add(f"  median blur {number(room.get('median_blur_px'), 1, ' px')}, exposure {number(room.get('median_exposure_ms'), 1, ' ms')}, light {number(room.get('median_light_lumens'), 0, ' lm')}, distance {number(room.get('median_subject_distance_m'), 2, ' m')}")
        if room.get("held_keyframes") is not None:
            add(f"  waited {room.get('held_keyframes')}, still blurry after the wait {room.get('held_still_blurry')}, sharper frame used {room.get('held_sharper_kept', 'not logged')}, wait ends {room.get('hold_ends', 'not logged')}, hold still note {room.get('hold_note_shown', 'not logged')}")
        if room.get("high_res_taken") is not None:
            add(f"  high resolution {room.get('high_res_taken')} taken, {room.get('high_res_failed')} failed, skipped {room.get('high_res_skipped')}")
        if room.get("worst_thermal_state") is not None:
            add(f"  hottest {HEAT_NAMES.get(room.get('worst_thermal_state'), '?')}, {room.get('seconds_warm')} s warm, {room.get('seconds_hot')} s hot, {room.get('seconds_eased')} s with less work, CPU average {room.get('average_cpu_percent')}% peak {room.get('peak_cpu_percent')}%")
        if room.get("work_s") is not None:
            work = room.get("work_s") or {}
            ours = sum(value for key, value in work.items() if key != "mesh_copy")
            parts = ", ".join(f"{key} {value} s" for key, value in sorted(work.items()))
            add(f"  our work {ours:.1f} s of {number(room.get('cpu_s'), 0, ' s')} CPU ({parts}), smoothed depth off {room.get('smoothed_depth_dropped_s', 0)} s")

    events = stats.get("thermal_events") or []
    if events:
        add("")
        add("Heat changes")
        for e in events:
            add(f"  {e.get('at_s', 0):.0f} s: {HEAT_NAMES.get(e.get('state'), '?')}, CPU {e.get('cpu_percent')}%, battery {e.get('battery_percent')}%, charging {e.get('charging')}, Low Power Mode {e.get('low_power_mode')}, {e.get('keyframes')} photos, {e.get('depth_only_frames')} depth frames, {e.get('high_res_frames')} high resolution, less work {e.get('eased')}")

    add("")
    add("Reading")
    for line in reading(normal, known_blur, exposure, motion, light, distance, stats, events):
        add("  - " + line)
    return "\n".join(lines)


def reading(normal, blur, exposure, motion, light, distance, stats, events):
    out = []
    if blur and sum(1 for b in blur if b > BLURRY_PX) > len(blur) / 2:
        exp, turn = median(exposure), median(motion)
        if exp is not None and exp >= 14:
            out.append(f"most photos are blurry and exposure is long ({exp:.1f} ms): the room is dim or Shorter exposure is off")
        if turn is not None and turn >= 20:
            out.append(f"most photos are blurry and the phone turns fast ({turn:.0f} deg/s at the median)")
    lit = median(light)
    if lit is not None and lit < 500:
        out.append(f"the room is dim ({lit:.0f} lm median), which makes exposure longer")
    far = median(distance)
    if far is not None and far > 2.5:
        out.append(f"photos are taken far from the surface ({far:.1f} m median), which leaves few pixels per centimetre")
    if events and any(e.get("charging") for e in events):
        out.append("the phone was charging when it got hot")
    if events and any((e.get("cpu_percent") or 0) > 250 for e in events):
        out.append("the app used a lot of CPU when the heat changed")
    if (stats.get("skipped_busy_frames") or 0) > 20:
        out.append(f"{stats.get('skipped_busy_frames')} frames were skipped because the writer was busy")
    if not out:
        out.append("nothing stands out")
    return out


def main(argv=None):
    parser = argparse.ArgumentParser(description="Summarise a LiDAR capture folder or zip: blur, light, distance, waits, high resolution photos and heat.")
    parser.add_argument("capture", help="capture folder (with capture.json) or capture zip")
    parser.add_argument("--measure", type=int, default=0, help="also measure real sharpness on this many photos (0 = off)")
    args = parser.parse_args(argv)
    print(report(args.capture, args.measure))
    return 0


if __name__ == "__main__":
    sys.exit(main())
