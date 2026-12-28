import json
import os


def from_manifest(manifest):
    stats = manifest.get("stats") if isinstance(manifest, dict) else None
    events = stats.get("pose_reset_events") if isinstance(stats, dict) else None
    resets = []
    for event in events or []:
        if not isinstance(event, dict):
            continue
        try:
            reset = {
                "room": int(event.get("room", 0)),
                "first": int(event["room_first_keyframe"]),
                "after": int(event["first_keyframe_after"]),
            }
        except (KeyError, TypeError, ValueError):
            continue
        depth_first, depth_after = event.get("room_first_depth_frame"), event.get("first_depth_frame_after")
        if isinstance(depth_first, int) and isinstance(depth_after, int):
            reset["depth_first"], reset["depth_after"] = depth_first, depth_after
        resets.append(reset)
    return resets


def from_folder(capture):
    path = os.path.join(capture, "capture.json")
    if not os.path.exists(path):
        return []
    try:
        with open(path, encoding="utf-8") as handle:
            return from_manifest(json.load(handle))
    except (OSError, ValueError):
        return []


def latest_per_room(resets):
    latest = {}
    for reset in resets:
        known = latest.get(reset["room"])
        if known is not None and known["after"] >= reset["after"]:
            continue
        latest[reset["room"]] = reset
    return list(latest.values())


def restart_keyframes(resets):
    return {reset["after"] for reset in latest_per_room(resets)}


def keyframes_after(frames, resets):
    cuts = [(reset["first"], reset["after"]) for reset in latest_per_room(resets)]
    kept = [frame for frame in frames if not any(first <= frame["index"] < after for first, after in cuts)]
    return kept, len(frames) - len(kept)


def depth_after(records, resets, keyframe_times):
    index_cuts = []
    time_cuts = []
    for reset in latest_per_room(resets):
        if "depth_first" in reset:
            if reset["depth_after"] > reset["depth_first"]:
                index_cuts.append((reset["depth_first"], reset["depth_after"]))
            continue
        start = min((time for index, time in keyframe_times if index >= reset["first"]), default=None)
        end = min((time for index, time in keyframe_times if index >= reset["after"]), default=None)
        if start is not None and end is not None and end > start:
            time_cuts.append((start, end))
    kept = []
    for record in records:
        index = record.get("index")
        stamp = record.get("timestamp")
        if record.get("keyframe"):
            if isinstance(index, int) and any(reset["first"] <= index < reset["after"] for reset in latest_per_room(resets)):
                continue
        elif isinstance(index, int) and any(first <= index < after for first, after in index_cuts):
            continue
        if isinstance(stamp, (int, float)) and any(start <= stamp < end for start, end in time_cuts):
            continue
        kept.append(record)
    return kept, len(records) - len(kept)
