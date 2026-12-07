import math

import numpy as np
from PIL import Image

MEASURE_WIDTH = 960
NEIGHBOURS = 3
SHARP_WEIGHT = 1.5
HARD_BLUR_PX = 12.0
HARD_SHARP_BELOW = 0.6
MAX_DROP_SHARE = 0.4
MIN_KEEP = 12


def energy(path):
    try:
        with Image.open(path) as image:
            gray = image.convert("L")
            height = max(3, round(gray.height * MEASURE_WIDTH / max(gray.width, 1)))
            small = np.asarray(gray.resize((MEASURE_WIDTH, height), Image.BILINEAR), dtype=np.float32)
    except (OSError, ValueError):
        return None
    laplace = small[1:-1, 1:-1] * 4 - small[:-2, 1:-1] - small[2:, 1:-1] - small[1:-1, :-2] - small[1:-1, 2:]
    value = float(laplace.var())
    return value if np.isfinite(value) else None


def relative(energies, neighbours=NEIGHBOURS):
    out = []
    for i, value in enumerate(energies):
        around = [energies[j] for j in range(max(0, i - neighbours), min(len(energies), i + neighbours + 1)) if j != i and energies[j] is not None]
        if value is None or not around or max(around) <= 0:
            out.append(None)
        else:
            out.append(float(min(1.0, value / max(around))))
    return out


def annotate(frames):
    shares = relative([energy(frame["image"]) for frame in frames])
    for frame, share in zip(frames, shares):
        frame["sharp"] = share
    return frames


def penalty(share):
    if share is None:
        return 1.0
    return 1.0 + ((1.0 - min(1.0, max(0.0, share))) * SHARP_WEIGHT) ** 2


def drop_blurry(frames, max_share=MAX_DROP_SHARE, minimum=MIN_KEEP):
    bad = [f for f in frames if isinstance(f.get("blur"), (int, float)) and f["blur"] > HARD_BLUR_PX and f.get("sharp") is not None and f["sharp"] < HARD_SHARP_BELOW]
    bad.sort(key=lambda f: (f["sharp"], -f["blur"]))
    room = min(int(len(frames) * max_share), len(frames) - minimum)
    dropped = {id(f) for f in bad[:max(0, room)]}
    return [f for f in frames if id(f) not in dropped], len(dropped)


METRES_SCALE = 1.2
DEGREES_SCALE = 45.0
WORST_BLUR_PX = 12.0


def quality(frame):
    share = frame.get("sharp")
    blur = frame.get("blur")
    sharp_part = 0.5 if share is None else float(share)
    blur_part = 0.5 if not isinstance(blur, (int, float)) or not math.isfinite(blur) else 1.0 - min(max(float(blur), 0.0), WORST_BLUR_PX) / WORST_BLUR_PX
    return 0.1 + 0.6 * sharp_part + 0.3 * blur_part


def apart(a, b):
    position_a, position_b = a["pose"][:3, 3], b["pose"][:3, 3]
    metres = math.hypot(float(position_a[0] - position_b[0]), float(position_a[2] - position_b[2]))
    forward_a, forward_b = -a["pose"][:3, 2], -b["pose"][:3, 2]
    heading_a = math.atan2(float(forward_a[0]), float(forward_a[2]))
    heading_b = math.atan2(float(forward_b[0]), float(forward_b[2]))
    turn = abs((math.degrees(heading_a - heading_b) + 180.0) % 360.0 - 180.0)
    return math.hypot(metres / METRES_SCALE, turn / DEGREES_SCALE)


def pick(frames, count):
    if count <= 0 or len(frames) <= count:
        return list(frames)
    scores = {f["index"]: quality(f) for f in frames}
    chosen = [max(frames, key=lambda f: scores[f["index"]])]
    nearest = {f["index"]: apart(f, chosen[0]) for f in frames}
    while len(chosen) < count:
        best = max((f for f in frames if f not in chosen), key=lambda f: nearest[f["index"]] * (0.3 + scores[f["index"]]))
        chosen.append(best)
        for f in frames:
            nearest[f["index"]] = min(nearest[f["index"]], apart(f, best))
    chosen.sort(key=lambda f: f["index"])
    return chosen
