import argparse
import json
import os
import posixpath
import shutil
import struct
import sys
import zipfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import texture_capture
import tsdf_mesh

MAX_GLB_BYTES = 120 * 1024 * 1024
MAX_JSON_BYTES = 8 * 1024 * 1024
WANTED_FILES = ("capture.json", "roomplan_boxes.json")
WANTED_FOLDERS = ("mesh/", "frames/", "depth_frames/")
MANIFEST = "unpacked.json"
UNPACK_REPORT_EVERY = 200
FUSED_FOLDER = "mesh_photo"
FUSED_VERSION = "1"
FUSED_MIN_DEPTH_ONLY_FRAMES = 150
FUSED_MAX_LEFT_OUT_SHARE = 0.05


class CaptureZipError(ValueError):
    pass


def safe_name(name):
    if name.startswith("/") or "\\" in name or ":" in name:
        return False
    parts = name.split("/")
    return ".." not in parts and "" not in parts[:-1]


def capture_prefix(names):
    found = []
    for name in names:
        if posixpath.basename(name) != "anchors.json" or not name.endswith("mesh/anchors.json"):
            continue
        prefix = name[: -len("mesh/anchors.json")]
        if prefix and (not prefix.endswith("/") or prefix.count("/") > 1):
            continue
        if prefix + "capture.json" in names:
            found.append(prefix)
    if not found:
        raise CaptureZipError("the zip has no capture: it needs capture.json and mesh/anchors.json in its top folder (export the capture from the app with Export capture files)")
    if len(found) > 1:
        raise CaptureZipError("the zip holds more than one capture: " + ", ".join(p.rstrip("/") or "(top)" for p in found))
    return found[0]


def wanted(relative):
    return relative in WANTED_FILES or any(relative.startswith(f) and len(relative) > len(f) for f in WANTED_FOLDERS)


def read_manifest(path):
    try:
        with open(path, encoding="utf-8") as handle:
            manifest = json.load(handle)
    except (OSError, ValueError):
        return {}
    return manifest if isinstance(manifest, dict) else {}


def remove_leftovers(folder, unpacked):
    removed = 0
    for top in WANTED_FILES + tuple(f.rstrip("/") for f in WANTED_FOLDERS):
        path = os.path.join(folder, top)
        if os.path.isfile(path):
            candidates = [top]
        elif os.path.isdir(path):
            candidates = [os.path.relpath(os.path.join(root, name), folder).replace(os.sep, "/") for root, _, files in os.walk(path) for name in files]
        else:
            continue
        for relative in candidates:
            if relative not in unpacked:
                os.remove(os.path.join(folder, *relative.split("/")))
                removed += 1
    return removed


def extract_capture(zip_path, work, log=None):
    try:
        archive = zipfile.ZipFile(zip_path)
    except zipfile.BadZipFile:
        raise CaptureZipError(f"{os.path.basename(zip_path)} is not a zip file or is cut short; export the capture again from the app with Export capture files")
    with archive:
        infos = [i for i in archive.infolist() if not i.is_dir()]
        unsafe = [i.filename for i in infos if not safe_name(i.filename)]
        if unsafe:
            raise CaptureZipError("the zip has a file outside its folder: " + unsafe[0])
        names = {i.filename for i in infos}
        prefix = capture_prefix(names)
        capture_id = prefix.rstrip("/") or os.path.splitext(os.path.basename(zip_path))[0]
        folder = os.path.join(work, capture_id)
        manifest_path = os.path.join(folder, MANIFEST)
        manifest = read_manifest(manifest_path)
        unpacked = {}
        written = skipped = 0
        chosen = [(info, info.filename[len(prefix):]) for info in infos if info.filename.startswith(prefix) and wanted(info.filename[len(prefix):])]
        if log:
            log(f"unpacking {len(chosen)} files of {capture_id}")
        for done, (info, relative) in enumerate(chosen, 1):
            if log and done % UNPACK_REPORT_EVERY == 0:
                log(f"  unpacked {done} of {len(chosen)} files")
            stamp = [info.file_size, info.CRC]
            unpacked[relative] = stamp
            target = os.path.join(folder, *relative.split("/"))
            if manifest.get(relative) == stamp and os.path.isfile(target) and os.path.getsize(target) == info.file_size:
                skipped += 1
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            part = target + ".part"
            try:
                with archive.open(info) as source, open(part, "wb") as sink:
                    shutil.copyfileobj(source, sink, 1024 * 1024)
            except (zipfile.BadZipFile, zlib.error, EOFError) as error:
                if os.path.exists(part):
                    os.remove(part)
                raise CaptureZipError(f"{os.path.basename(zip_path)} is damaged at {relative} ({error}); copy the zip to this PC again or export it again from the app")
            os.replace(part, target)
            written += 1
    removed = remove_leftovers(folder, unpacked)
    if written or removed:
        for name in os.listdir(folder):
            if name.startswith("scores") and name.endswith(".npz"):
                os.remove(os.path.join(folder, name))
    with open(manifest_path, "w", encoding="utf-8") as handle:
        json.dump(unpacked, handle)
    if not os.path.isdir(os.path.join(folder, "frames")):
        raise CaptureZipError("the capture in the zip has no frames/ folder with photos")
    return folder, capture_id, written, skipped


def glb_problem(path):
    size = os.path.getsize(path)
    if size > MAX_GLB_BYTES:
        return f"it is {size // (1024 * 1024)} MB, over the {MAX_GLB_BYTES // (1024 * 1024)} MB the Scan Service takes"
    with open(path, "rb") as handle:
        header = handle.read(20)
        if len(header) < 20:
            return "it is too short"
        magic, version, length, json_length, json_type = struct.unpack("<5I", header)
        if magic != 0x46546C67:
            return "it is not a GLB file"
        if version != 2:
            return "it is not glTF 2.0"
        if length != size:
            return "its length field does not match the file size"
        if json_type != 0x4E4F534A or json_length <= 0 or json_length > MAX_JSON_BYTES or 20 + json_length > length:
            return "its JSON chunk is missing"
        try:
            gltf = json.loads(handle.read(json_length))
        except ValueError:
            return "its JSON chunk does not parse"
    if not isinstance(gltf, dict) or not gltf.get("meshes"):
        return "it has no meshes"
    if not isinstance(gltf.get("accessors"), list) or not isinstance(gltf.get("bufferViews"), list):
        return "it has no accessors"
    return None


def peak_memory_mb():
    if sys.platform == "win32":
        import ctypes
        from ctypes import wintypes

        class Counters(ctypes.Structure):
            _fields_ = [("cb", wintypes.DWORD), ("PageFaultCount", wintypes.DWORD), ("PeakWorkingSetSize", ctypes.c_size_t), ("WorkingSetSize", ctypes.c_size_t), ("QuotaPeakPagedPoolUsage", ctypes.c_size_t), ("QuotaPagedPoolUsage", ctypes.c_size_t), ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t), ("QuotaNonPagedPoolUsage", ctypes.c_size_t), ("PagefileUsage", ctypes.c_size_t), ("PeakPagefileUsage", ctypes.c_size_t)]

        counters = Counters()
        counters.cb = ctypes.sizeof(Counters)
        kernel32 = ctypes.windll.kernel32
        kernel32.GetCurrentProcess.restype = wintypes.HANDLE
        kernel32.K32GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.POINTER(Counters), wintypes.DWORD]
        if not kernel32.K32GetProcessMemoryInfo(kernel32.GetCurrentProcess(), ctypes.byref(counters), counters.cb):
            return None
        return round(counters.PeakWorkingSetSize / 1048576)
    import resource
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return round(peak / (1048576 if sys.platform == "darwin" else 1024))


def depth_stamp(folder):
    records = tsdf_mesh.depth_records(folder)
    sizes = []
    for record in records:
        try:
            sizes.append(f"{os.path.relpath(record['depth'], folder)}:{os.path.getsize(record['depth'])}")
        except OSError:
            sizes.append(os.path.relpath(record["depth"], folder))
    return records, f"{FUSED_VERSION}-{tsdf_mesh.VOXEL}-{zlib.crc32(chr(10).join(sorted(sizes)).encode('utf-8')):08x}"


def pose_reset_count(folder):
    try:
        with open(os.path.join(folder, "capture.json"), encoding="utf-8") as handle:
            manifest = json.load(handle)
    except (OSError, ValueError):
        return None
    stats = manifest.get("stats") if isinstance(manifest, dict) else None
    if not isinstance(stats, dict):
        return 0
    events = stats.get("pose_reset_events")
    count = stats.get("pose_resets")
    return max(count if isinstance(count, int) else 0, len(events) if isinstance(events, list) else 0)


def fused_mesh(folder, log):
    resets = pose_reset_count(folder)
    if resets is None:
        log("depth mesh not used: capture.json could not be read")
        return None, None
    if resets:
        log(f"depth mesh not used: the phone reset its position during the capture ({resets} resets), so the depth frames do not all line up")
        return None, None
    records, stamp = depth_stamp(folder)
    depth_only = sum(1 for record in records if not record["keyframe"])
    if depth_only < FUSED_MIN_DEPTH_ONLY_FRAMES:
        log(f"depth mesh not used: {depth_only} depth frames between photos, needs {FUSED_MIN_DEPTH_ONLY_FRAMES}")
        return None, None
    target = os.path.join(folder, FUSED_FOLDER)
    index_path = os.path.join(target, "anchors.json")
    report = None
    try:
        with open(index_path, encoding="utf-8") as handle:
            index = json.load(handle)
        if isinstance(index, dict) and isinstance(index.get("report"), dict) and index["report"].get("stamp") == stamp:
            report = index["report"]
    except (OSError, ValueError):
        report = None
    if report is None:
        if os.path.isdir(target):
            shutil.rmtree(target)
        log("building the depth mesh from the LiDAR depth frames")
        try:
            report = tsdf_mesh.build(folder, target, log=log)
        except (ValueError, OSError, MemoryError) as error:
            log(f"depth mesh not used: {error}")
            return None, None
        report["stamp"] = stamp
        with open(index_path, encoding="utf-8") as handle:
            index = json.load(handle)
        index["report"] = report
        with open(index_path, "w", encoding="utf-8") as handle:
            json.dump(index, handle, indent=2)
    left_out = int(report.get("depth_frames_left_out", 0))
    total = int(report.get("depth_frames", 0)) + left_out
    if left_out > FUSED_MAX_LEFT_OUT_SHARE * total:
        log(f"depth mesh not used: {left_out} of {total} depth frames were left out after the phone reset its position")
        return None, report
    return target, report


def default_paths(zip_path):
    base = os.path.splitext(os.path.abspath(zip_path))[0]
    return base + "-photo-model.glb", base + "-pc"


def build(zip_path, out=None, work=None, max_frames=0, colour="views", fill_planes=True, free_space=True, log=print, clean=True, structure_planes=False, seam_cost=texture_capture.SEAM_COST, depth_holes=True, drop_unmatched=True, depth_mesh=True):
    default_out, default_work = default_paths(zip_path)
    out = os.path.abspath(out or default_out)
    work = os.path.abspath(work or default_work)
    os.makedirs(work, exist_ok=True)
    folder, capture_id, written, skipped = extract_capture(zip_path, work, log)
    log(f"capture {capture_id}: {written} files unpacked, {skipped} already there")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    part = out + ".part"
    mesh_folder, fused_report = fused_mesh(folder, log) if depth_mesh else (None, None)
    fused_tag = "-fused-" + fused_report["stamp"] if mesh_folder else ""
    cache = os.path.join(folder, f"scores-{texture_capture.SCORE_VERSION}{fused_tag}{'-fill' if fill_planes else ''}{'-clean-ceil' if clean else ''}{'-struct' if structure_planes else ''}{'-holes' if depth_holes else ''}{'-matched' if drop_unmatched else ''}{'-' + str(max_frames) if max_frames else ''}.npz")
    try:
        report = texture_capture.texture_capture(folder, part, max_frames, log=log, cache=cache, colour=colour, free_space=free_space, fill_planes=fill_planes, clean=clean, structure_planes=structure_planes, seam_cost=seam_cost, depth_holes=depth_holes, drop_unmatched=drop_unmatched, mesh_folder=mesh_folder, fused=mesh_folder is not None)
        problem = glb_problem(part)
        if problem is not None:
            raise CaptureZipError("the Photo model came out unusable: " + problem)
        os.replace(part, out)
    finally:
        if os.path.exists(part):
            os.remove(part)
    report["depth_mesh"] = {"used": mesh_folder is not None, **(fused_report or {})}
    report.update({"capture": capture_id, "glb": out, "glb_bytes": os.path.getsize(out), "peak_memory_mb": peak_memory_mb()})
    with open(os.path.splitext(out)[0] + ".json", "w", encoding="utf-8") as handle:
        json.dump(report, handle, indent=2)
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description="Build the PC Photo model from a capture zip exported by the app, in one step.")
    parser.add_argument("zip", help="capture zip from the app (Export capture files)")
    parser.add_argument("--out", help="output .glb, default <zip name>-photo-model.glb next to the zip")
    parser.add_argument("--work", help="folder for the unpacked capture and the photo scores, default <zip name>-pc next to the zip")
    parser.add_argument("--max-frames", type=int, default=0, help="use at most this many photos, spread over the capture")
    parser.add_argument("--colour", choices=["views", "seams"], default="views")
    parser.add_argument("--no-fill-planes", action="store_true", help="leave the floor and wall holes open")
    parser.add_argument("--raw", action="store_true", help="keep the mesh as scanned: no clean-up under the floor, at the ceiling or in small holes")
    parser.add_argument("--structure-planes", action="store_true", help="draw the walls from the clean RoomPlan planes and leave out the scanned wall triangles that lie on them")
    parser.add_argument("--no-free-space", action="store_true", help="keep triangles that the depth sees through in many photos")
    parser.add_argument("--no-depth-holes", action="store_true", help="leave holes open where the depth saw a surface that the phone mesh left out")
    parser.add_argument("--scanned-mesh", action="store_true", help="texture the phone mesh even when the capture has enough LiDAR depth frames for the depth mesh")
    parser.add_argument("--keep-unmatched", action="store_true", help="keep photos whose depth does not match the mesh from where the phone says it was")
    parser.add_argument("--seam-cost", type=float, default=texture_capture.SEAM_COST, help="higher keeps the photo of a neighbour more often, so there are fewer and larger photo patches")
    args = parser.parse_args(argv)
    if not os.path.isfile(args.zip):
        print(f"error: {args.zip} does not exist", file=sys.stderr)
        return 1
    try:
        report = build(args.zip, args.out, args.work, args.max_frames, args.colour, not args.no_fill_planes, not args.no_free_space, clean=not args.raw, structure_planes=args.structure_planes, seam_cost=args.seam_cost, depth_holes=not args.no_depth_holes, drop_unmatched=not args.keep_unmatched, depth_mesh=not args.scanned_mesh)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    print(f"Photo model written to {report['glb']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
