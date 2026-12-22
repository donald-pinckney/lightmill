#!/usr/bin/env python3
"""Which cameras work: every CC0 raw on raw.pixls.us, checked against the camera's own JPEG.

    tools/cameras/survey.py                 check every raw not checked yet (resumes)
    tools/cameras/survey.py --redo          check them all again (after a LibRaw upgrade,
                                            or a change to decoding or the default develop)
    tools/cameras/survey.py --only "X-E5"   only raws whose camera or mode contains this
                                            (again for more: --only "EOS R50" --only "ILCE-1 ")
    tools/cameras/survey.py --keep-raws DIR keep the raws it downloads, in DIR (a GitHub
                                            runner's, to look into a camera at home)
    tools/cameras/survey.py --jobs 2        raws checked at once (downloads are the slow part)
    tools/cameras/survey.py --shard 0/8     every 8th raw from the first, to split the work
                                            between machines (raw.pixls.us can be very slow
                                            from home; a GitHub runner downloads fast)
    tools/cameras/survey.py --doc           only rewrite docs/cameras.md from survey.json
    tools/cameras/survey.py --merge A.json B.json   take other runs' results (newer checks win)
    tools/cameras/survey.py --import DIR    a run's results and renders (a downloaded release):
                                            take them, judge again, rewrite the page

Each raw is downloaded, checked and deleted, so the disk never holds more than a few. Its
embedded JPEG (what the camera made of it) is the reference. Two renders are compared
with it: LibRaw's own development (`lightmill-cli libraw`) and Lightmill's, as the apps'
previews make it (`lightmill-cli develop --preview`). A raw is supported when Lightmill's
render has the JPEG's shape and content and its colors aren't cast or washed out;
otherwise the LibRaw render says whose problem it is. Brightness and contrast aren't
compared: the camera's picture style and Lightmill's defaults differ by design.

Results go to tools/cameras/survey.json (one entry per raw, by SHA-256) and
docs/cameras.md. Small copies of the three images stay in the work folder for a look
(--work, default ~/Library/Caches/Lightmill/camera-survey). Needs exiftool, numpy and
Pillow. Samples already in ~/Pictures/Lightmill CC0 Samples are used without
downloading.
"""
import argparse
import concurrent.futures as futures
import copy
import datetime
import glob
import hashlib
import json
import os
import platform
import re
import subprocess
import tarfile
import sys
import threading
import urllib.parse
import urllib.request

import numpy as np
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HERE = os.path.join(ROOT, "tools", "cameras")
RESULTS = os.path.join(HERE, "survey.json")
SAMPLES = os.path.expanduser("~/Pictures/Lightmill CC0 Samples")
CLI = os.environ.get("LIGHTMILL_CLI") or os.path.join(ROOT, "LightmillCore", ".build", "release", "lightmill-cli")
DARKTABLE = os.environ.get("DARKTABLE_CLI") or next(
    (p for p in ("/Applications/darktable.app/Contents/MacOS/darktable-cli", "/usr/bin/darktable-cli") if os.path.exists(p)), None)
REPOSITORY = "https://raw.pixls.us/json/getrepository.php"
SIZE = 800          # Lightmill's preview, long edge
COMPARE = 128       # long edge the comparison runs at
# Where a render stops counting as the JPEG's (see compare()).
LIMITS = {
    "aspect": 0.04,      # |log| of the aspect ratios
    "structure": 0.5,    # rank correlation of brightness, at least (a lens-corrected JPEG ~0.7, a moon on black ~0.54)
    "cast": 12.0,        # mean a*b* of what the camera left gray, in a brightness band, at most
    "slight cast": 7.0,  # above this, a slight cast: noted, not a failure
    "saturation": 0.45,  # median chroma ratio, at least
    "edge": 18.0,        # mean a*b* difference along an edge, beyond the interior's, at most
}
lock = threading.Lock()
darktable_turn = threading.Lock()


# raw.pixls.us

def repository():
    """Every raw on raw.pixls.us: make, model, mode, file id and name, SHA-256, licence."""
    with urllib.request.urlopen(REPOSITORY, timeout=300) as r:
        data = json.load(r)["data"]
    raws = []
    for row in data:
        make, model, mode, licence, added, link = row[0], row[1], row[2], row[5], row[6], row[7]
        file = re.search(r"getfile\.php/(\d+)/nice/([^']+)'", link)
        sha = re.search(r"sha256 Checksum'>([0-9a-f]{64})<", link)
        mb = re.search(r"\(([\d.]+)MB\)", link)
        if not (file and sha):
            continue
        raws.append({"make": make, "model": model, "mode": mode, "id": int(file.group(1)),
                     "file": file.group(2), "sha256": sha.group(1), "mb": float(mb.group(1)) if mb else None,
                     "cc0": "Creative Commons 0" in licence, "added": added})
    return raws


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


_local = None


def local_samples():
    """SHA-256 → path of the samples already on this machine."""
    global _local
    with lock:
        if _local is None:
            _local = {}
            if os.path.isdir(SAMPLES):
                for name in os.listdir(SAMPLES):
                    if not name.endswith(".txt"):
                        _local[sha256(os.path.join(SAMPLES, name))] = os.path.join(SAMPLES, name)
        return _local


def fetch(raw, folder):
    """A local copy of the raw: from the samples folder if it's there, else downloaded.
    Returns (path, downloaded)."""
    if raw["sha256"] in local_samples():
        return local_samples()[raw["sha256"]], False
    ext = os.path.splitext(raw["file"])[1]
    path = os.path.join(folder, raw["sha256"][:16] + ext)
    url = f"https://raw.pixls.us/getfile.php/{raw['id']}/nice/" + urllib.parse.quote(raw["file"])
    for attempt in range(3):
        try:
            with urllib.request.urlopen(url, timeout=300) as r, open(path + ".part", "wb") as f:
                while block := r.read(1 << 20):
                    f.write(block)
            if sha256(path + ".part") == raw["sha256"]:
                os.replace(path + ".part", path)
                return path, True
        except OSError:
            pass
    if os.path.exists(path + ".part"):
        os.remove(path + ".part")
    raise RuntimeError("download failed (or its SHA-256 didn't match)")


# The camera's JPEG

ROTATE = {3: Image.Transpose.ROTATE_180, 6: Image.Transpose.ROTATE_270, 8: Image.Transpose.ROTATE_90}


def camera_jpeg(path, out):
    """The largest JPEG the camera embedded, upright, saved to `out`. None when there's none
    at least 400 px on its long edge."""
    tags = ["JpgFromRaw", "PreviewImage", "OtherImage", "ThumbnailImage", "PreviewTIFF"]
    meta = subprocess.run(["exiftool", "-j", "-n", "-Orientation", path], capture_output=True, text=True).stdout
    orientation = json.loads(meta or "[{}]")[0].get("Orientation", 1)
    best = None
    for tag in tags:
        data = subprocess.run(["exiftool", "-b", f"-{tag}", path], capture_output=True).stdout
        if len(data) > 1000 and (best is None or len(data) > len(best)):
            best = data
    if best is None:
        return None
    tmp = out + ".embedded"
    open(tmp, "wb").write(best)
    try:
        image = Image.open(tmp)
        image.load()
    except Exception:
        return None
    finally:
        os.remove(tmp)
    if max(image.size) < 400:
        return None
    if isinstance(orientation, int) and orientation in ROTATE:
        image = image.transpose(ROTATE[orientation])
    image = image.convert("RGB")
    image.thumbnail((SIZE, SIZE))
    image.save(out, quality=90)
    return out


# Comparing

def lab(rgb):
    """sRGB (0–255) to CIELAB (D65)."""
    c = rgb / 255.0
    c = np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)
    m = np.array([[0.4124, 0.3576, 0.1805], [0.2126, 0.7152, 0.0722], [0.0193, 0.1192, 0.9505]])
    xyz = c @ m.T / np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)


def trim_bars(image):
    """Crops black or white bars a camera put around a preview of another shape."""
    a = np.asarray(image.convert("L"), dtype=np.float32)
    def flat(line):
        return line.std() < 3 and (line.mean() < 12 or line.mean() > 245)
    top, bottom, left, right = 0, a.shape[0], 0, a.shape[1]
    while top < bottom - 10 and flat(a[top]): top += 1
    while bottom > top + 10 and flat(a[bottom - 1]): bottom -= 1
    while left < right - 10 and flat(a[:, left]): left += 1
    while right > left + 10 and flat(a[:, right - 1]): right -= 1
    if (bottom - top) * (right - left) < 0.5 * a.size:
        return image
    return image.crop((left, top, right, bottom))


def ranks(v):
    r = np.empty(v.size)
    r[np.argsort(v, kind="stable")] = np.arange(v.size)
    return r


def compare(render_path, jpeg_path):
    """How a render differs from the camera's JPEG, and whether that's too much."""
    render, jpeg = Image.open(render_path).convert("RGB"), trim_bars(Image.open(jpeg_path).convert("RGB"))
    ra, ja = render.width / render.height, jpeg.width / jpeg.height
    aspect = abs(np.log(ra / ja))
    found = {"aspect": round(float(aspect), 3)}
    if aspect > LIMITS["aspect"] and abs(np.log(ra * ja)) < LIMITS["aspect"]:
        found["problems"] = ["rotated"]   # the JPEG turned a quarter
        return found
    if aspect > LIMITS["aspect"]:
        # A camera crop (16:9 from a 3:2 sensor, say): compare the middle of the render.
        if ra > ja:
            w = render.height * ja
            render = render.crop((round((render.width - w) / 2), 0, round((render.width + w) / 2), render.height))
        else:
            h = render.width / ja
            render = render.crop((0, round((render.height - h) / 2), render.width, round((render.height + h) / 2)))
    w, h = (COMPARE, max(8, round(COMPARE / ja))) if ja >= 1 else (max(8, round(COMPARE * ja)), COMPARE)
    r = lab(np.asarray(render.resize((w, h), Image.Resampling.BOX), dtype=np.float64))
    j = lab(np.asarray(jpeg.resize((w, h), Image.Resampling.BOX), dtype=np.float64))

    # Structure: the same scene, the same way up, the same framing.
    structure = np.corrcoef(ranks(r[..., 0].ravel()), ranks(j[..., 0].ravel()))[0, 1]
    found["structure"] = round(float(structure), 3) if np.isfinite(structure) else 0.0

    # Color: what the camera left gray should stay gray. Picture styles change how
    # colorful colors are, not whether grays are gray, so a cast shows in the grays:
    # the render's mean a*b* there, in each brightness band (shadows, middle, highlights).
    # Away from the edges, which have their own measure (a band there would read as a
    # cast).
    diff = r[..., 1:] - j[..., 1:]
    m = max(2, round(0.04 * min(w, h)))
    interior = np.zeros(diff.shape[:2], bool)
    interior[2 * m:-2 * m, 2 * m:-2 * m] = True
    gray = (np.hypot(j[..., 1], j[..., 2]) < 8) & interior
    casts = []
    for low, high in ((3, 35), (35, 70), (70, 98)):
        band = gray & (j[..., 0] >= low) & (j[..., 0] < high)
        if band.sum() > 0.03 * band.size:
            casts.append(float(np.linalg.norm(diff[band].mean(0))))
    found["cast"] = round(max(casts), 1) if casts else None
    chroma_j, chroma_r = np.hypot(j[..., 1], j[..., 2]), np.hypot(r[..., 1], r[..., 2])
    colorful = chroma_j > 12
    found["saturation"] = round(float(np.median(chroma_r[colorful] / chroma_j[colorful])), 2) if colorful.mean() > 0.05 else None
    # Edges: a band of wrong pixels along a side shows as a difference there that the
    # interior doesn't have.
    inner = float(np.linalg.norm(diff[m:-m, m:-m], axis=-1).mean())
    edges = [diff[:m], diff[-m:], diff[:, :m], diff[:, -m:]]
    found["edge"] = round(max(float(np.linalg.norm(e, axis=-1).mean()) for e in edges) - inner, 1)

    problems = []
    if aspect > LIMITS["aspect"]:
        # Not a problem in itself: the camera's JPEG may be cropped (a 16:9 setting, or a
        # 16:9 preview) where the raw keeps the whole sensor. Its middle must still match.
        found["note"] = f"the camera's JPEG is {jpeg.width / jpeg.height:.2f}:1, the render {ra:.2f}:1"
    if found["structure"] < LIMITS["structure"]:
        problems.append("garbled")
    if found["cast"] is not None and found["cast"] > LIMITS["cast"]:
        problems.append("color cast")
    elif found["cast"] is not None and found["cast"] > LIMITS["slight cast"]:
        found["slight"] = True   # a slight cast: noted, not a failure
    if found["saturation"] is not None and found["saturation"] < LIMITS["saturation"]:
        problems.append("washed out")
    if found["edge"] > LIMITS["edge"]:
        problems.append("band along an edge")
    found["problems"] = problems
    return found


# Checking one raw

def run(args):
    p = subprocess.run([CLI] + args, capture_output=True, text=True, timeout=600)
    return p.returncode, p.stdout + p.stderr


def check(raw, work, cameras, keep=None):
    folder = os.path.join(work, "renders")
    base = os.path.join(folder, raw["sha256"][:16])
    entry = {k: raw[k] for k in ("make", "model", "mode", "file", "id", "sha256")}
    entry["in_libraw_list"] = libraw_lists(raw, cameras)
    path, downloaded = fetch(raw, work)
    try:
        jpeg = camera_jpeg(path, base + ".camera.jpg")
        code, text = run(["libraw", path, base + ".libraw.png", "--half"])
        entry["libraw"] = {"ok": code == 0}
        if code == 0:
            entry["libraw"]["color_matrix"] = "none" not in re.search(r"colou?r matrix: (.*)", text).group(1)
            entry["libraw"]["size"] = [int(x) for x in re.search(r"— (\d+)×(\d+)", text).groups()]
            if not shrink(base + ".libraw.png"):
                entry["libraw"] = {"ok": False, "error": "an empty image"}
        else:
            entry["libraw"]["error"] = failure(text, code)
        entry["identity"] = identify(path)
        # A raw LibRaw opens is judged on LibRaw's develop, whatever the camera table says
        # (on a Mac the route sends cameras LibRaw gets wrong to Apple's decoder); one it
        # can't open goes by the route (on a Mac, Apple's decoder; on Linux, nothing).
        forced = ["--decoder", "libraw"] if "decoder" in entry["identity"] else []
        code, text = run(["develop", path, base + ".lightmill.png", "--preview", str(SIZE), "--max", str(SIZE)] + forced)
        entry["lightmill"] = {"ok": code == 0}
        if code == 0:
            decoder = re.search(r"with (.+?) in \d+ ms", text)
            entry["lightmill"]["decoder"] = decoder.group(1) if decoder else None
            if not shrink(base + ".lightmill.png"):
                # Apple's decoder "reads" some raws it can't, as nothing (#19).
                entry["lightmill"] = {"ok": False, "decoder": entry["lightmill"]["decoder"], "error": "an empty image"}
        else:
            entry["lightmill"]["error"] = failure(text, code)
        entry["darktable"] = darktable(path, base + ".darktable.jpg", work)
        entry["camera_jpeg"] = jpeg is not None
        judge(entry, base)
        # LibRaw gets it wrong: on a Mac, would Apple's decoder develop it (#71)?
        if entry["verdict"] == "libraw" and platform.system() == "Darwin":
            code, text = run(["develop", path, base + ".fallback.png", "--preview", str(SIZE), "--max", str(SIZE),
                              "--decoder", "coreimage"])
            entry["fallback"] = {"ok": code == 0, "decoder": "Core Image"}
            if code == 0 and not shrink(base + ".fallback.png"):
                entry["fallback"] = {"ok": False, "decoder": "Core Image", "error": "an empty image"}
            elif code != 0:
                entry["fallback"]["error"] = failure(text, code)
    finally:
        if downloaded and keep:
            os.makedirs(keep, exist_ok=True)
            # Without the characters GitHub's artifacts refuse (raw.pixls.us names have "3:2").
            name = re.sub(r'[":<>|*?\\/]', "-", f"{raw['sha256'][:8]} {raw['file']}")
            os.replace(path, os.path.join(keep, name))
        elif downloaded:
            os.remove(path)
    judge(entry, base)
    return entry


def identify(path):
    """What LibRaw makes of the raw from its headers (camera, decoder, layout), as import
    asks it: the camera table (CameraSupportTable.swift) is keyed by it."""
    code, text = run(["identify", path])
    line = next((l for l in text.splitlines() if l.startswith("{")), None)
    if code != 0 or not line:
        return {"error": failure(text, code)}
    found = json.loads(line)
    return {k: found[k] for k in ("make", "model", "decoder", "layout", "error") if k in found}


def identify_only(raw, work):
    """--identify: download the raw and record what LibRaw makes of it, nothing else."""
    path, downloaded = fetch(raw, work)
    try:
        return identify(path)
    finally:
        if downloaded:
            os.remove(path)


def failure(text, code):
    """lightmill-cli's error, without Swift's wrapping."""
    lines = text.strip().splitlines()
    if not lines:
        return f"exit {code}"
    # The error's own line (on Linux a backtrace follows it).
    line = next((l for l in lines if "Fatal error:" in l or l.startswith("error:")), lines[-1])
    return re.sub(r"^.*?(Fatal error: Error raised at top level: |Fatal error: |error: )", "", line)[:200]


def darktable(path, out, work):
    """darktable's render of the raw with its defaults (rawspeed decodes it, independently
    of LibRaw), in a configuration folder of its own so nobody's darktable is touched."""
    if not DARKTABLE:
        return {"ok": False, "error": "darktable-cli isn't installed"}
    config = os.path.join(work, "darktable", str(threading.get_ident()))
    os.makedirs(config, exist_ok=True)
    # One at a time, with darktable's smallest memory setting: three at once on 100 MP
    # raws ran a 16 GB runner out of memory (2026-12-15).
    with darktable_turn:
        try:
            p = subprocess.run([DARKTABLE, path, out, "--width", str(SIZE), "--height", str(SIZE), "--core",
                                "--configdir", config, "--library", ":memory:", "--conf", "resourcelevel=small"],
                               capture_output=True, text=True, timeout=600)
        except subprocess.TimeoutExpired:
            return {"ok": False, "error": "timed out"}
    if os.path.exists(out):
        return {"ok": True}
    errors = [l for l in (p.stdout + p.stderr).splitlines() if "rawspeed" in l or "error" in l.lower()]
    return {"ok": False, "error": re.sub(r"^\s*[\d.]+\s*", "", errors[0])[:200] if errors else f"exit {p.returncode}"}


def phocus(entry):
    """A .fff file, as Hasselblad's Phocus writes them (the cameras write .3FR): its embedded
    JPEG is an unprocessed preview, dark and green, not the camera's look. Every .fff sample
    measured against it came out cast and washed out, LibRaw's and darktable's renders
    alike, while the .3FR files of the same cameras were fine (2026-12-19, #56, #57). Its
    reference is darktable's render instead."""
    return entry["file"].lower().endswith(".fff")


def judge(entry, base):
    """Compares the kept renders with the reference, and decides. The reference is the
    camera's own JPEG, or darktable's render when the camera didn't keep one."""
    if "colour_matrix" in entry.get("libraw", {}):   # results from before the American spelling
        entry["libraw"]["color_matrix"] = entry["libraw"].pop("colour_matrix")
    if entry.get("camera_jpeg") and not phocus(entry):
        reference, entry["reference"] = base + ".camera.jpg", "camera"
    elif entry.get("darktable", {}).get("ok"):
        reference, entry["reference"] = base + ".darktable.jpg", "darktable"
    else:
        reference, entry["reference"] = None, None
    for which in ("libraw", "lightmill", "fallback", "darktable"):
        if which not in entry:
            continue
        for k in ("aspect", "structure", "cast", "saturation", "edge", "problems", "note", "slight"):
            entry[which].pop(k, None)
        if entry[which]["ok"] and reference and not (which == "darktable" and entry["reference"] == "darktable"):
            entry[which].update(compare(f"{base}.{which}.jpg", reference))
    # darktable's render has no camera crop, so a different shape from it is wrong
    # (non-square pixels not stretched, say).
    for which in ("libraw", "lightmill", "fallback"):
        if which not in entry:
            continue
        m = entry[which]
        if entry["reference"] == "darktable" and m.get("note") and "shape" not in m.get("problems", []):
            m["problems"] = m.get("problems", []) + ["shape"]
    entry["lightmill"].pop("vs_darktable", None)
    if entry["reference"] == "camera" and entry["lightmill"]["ok"] and entry.get("darktable", {}).get("ok"):
        entry["lightmill"]["vs_darktable"] = compare(base + ".lightmill.jpg", base + ".darktable.jpg")
    entry["verdict"], entry["reason"] = verdict(entry)


def shrink(png):
    """Keeps a render as a small JPEG (for the comparison and a look); returns its path,
    or None when the render is empty (0×0) or isn't an image at all."""
    try:
        image = Image.open(png)
        image.load()
    except (OSError, SyntaxError):
        image = None
    if image is None or 0 in image.size:
        os.remove(png)
        return None
    image = image.convert("RGB")
    image.thumbnail((SIZE, SIZE))
    out = png[:-4] + ".jpg"
    image.save(out, quality=92)
    os.remove(png)
    return out


def libraw_lists(raw, cameras):
    """Whether LibRaw's camera list names the camera ("Panasonic DC-FZ80 / FZ81 / FZ83"
    names the FZ83)."""
    def norm(s):
        return re.sub(r"[^a-z0-9]", "", s.lower())
    model = norm(raw["model"])
    roman = {"II": "2", "III": "3", "IV": "4", "V": "5", "VI": "6", "VII": "7"}
    for entry in cameras:
        entry = re.sub(r"\s*\([^)]*\)", "", entry)
        # Sony's "DSC-RX100 VII" is raw.pixls.us's "DSC-RX100M7".
        entry = re.sub(r"(?<!Mark) (II|III|IV|V|VI|VII)$", lambda m: "M" + roman[m.group(1)], entry)
        for name in entry.split(" / "):
            name = norm(name)
            if name.endswith(model) or (len(name) >= 4 and re.search(r"\d", name) and model.endswith(name)):
                return True
    return False


def verdict(e):
    """libraw_verdict, then Apple's decoder as the fallback: a raw LibRaw gets wrong that
    Apple's decoder develops well (checked on a Mac) is supported, by the fallback. Records
    why a raw is developed by Apple's decoder, if it is (`fallback_reason`): LibRaw can't
    open it, or gets it wrong. The survey keeps count of those, to bring them down."""
    v, reason = libraw_verdict(e)
    fb = e.get("fallback")
    e.pop("fallback_reason", None)
    if v == "libraw" and fb and fb.get("ok") and e.get("reference") and not fb.get("problems"):
        e["fallback_reason"] = "libraw-wrong"
        return "supported", f"developed by Apple's decoder: LibRaw gets it wrong ({reason})"
    if v == "libraw" and fb and fb.get("ok") and fb.get("problems"):
        reason += f"; Apple's decoder: {', '.join(fb['problems'])}"
    if v == "supported" and e.get("lightmill", {}).get("decoder") == "Core Image":
        e["fallback_reason"] = "libraw-cant-open"
    return v, reason


def libraw_verdict(e):
    """supported; lightmill (Lightmill's problem); libraw (LibRaw's); unreadable (LibRaw
    can't open it); or unchecked (nothing to compare with). With the reason. When
    Lightmill's render matches darktable's and both differ from the camera's JPEG the same
    way (a picture style, a phone's processing), the JPEG is the odd one: supported. A
    verdict set by eye, in survey.json's "overrides", wins."""
    lm, lr, dt = e["lightmill"], e["libraw"], e.get("darktable", {})
    if not lm["ok"] and lr.get("ok"):
        return "lightmill", f"Lightmill can't open it, though LibRaw can ({clean_error(lm.get('error'))})"
    if not lm["ok"]:
        return "unreadable", ("LibRaw doesn't know the camera" if not e["in_libraw_list"] else "LibRaw can't read this mode") \
            + f" ({clean_error(lr.get('error') or lm.get('error'))})" + ("; darktable can" if dt.get("ok") else "")
    if not e["reference"]:
        return "unchecked", "nothing to compare with: no JPEG of the camera's, and darktable can't read it"
    against = "" if e["reference"] == "camera" else \
        " (compared with darktable's render: " + ("a Phocus .fff's JPEG is an unprocessed preview)" if phocus(e) and e.get("camera_jpeg")
                                                   else "the raw has no JPEG of its own)")
    if not lm["problems"]:
        return "supported", ("read by Apple's decoder: LibRaw can't" if lm.get("decoder") == "Core Image" else "") + against
    what = ", ".join(lm["problems"])
    if lm.get("decoder") == "Core Image":
        return "unreadable", f"LibRaw can't read it; Apple's decoder: {what}"
    # The camera's JPEG may be turned or cropped differently from the raw: when LibRaw's
    # render differs from it the same way, Lightmill isn't wrong.
    framing = {"rotated", "shape"} & set(lm["problems"]) & set(lr.get("problems", []))
    if framing:
        lm = dict(lm, problems=[p for p in lm["problems"] if p not in framing])
        if not lm["problems"]:
            return "supported", f"the camera's JPEG is {'turned' if 'rotated' in framing else 'cropped'} differently from the raw" + against
        what = ", ".join(lm["problems"])
    if not lr.get("color_matrix", True) and set(lm["problems"]) <= {"color cast", "washed out", "band along an edge"}:
        return "libraw", f"{what}: LibRaw has no color matrix for the camera" + against
    # The camera's JPEG may be the odd one (a picture style): when Lightmill's render
    # matches darktable's, and darktable's has the same problem against the JPEG.
    vs_dt = lm.get("vs_darktable")
    if e["reference"] == "camera" and vs_dt is not None and not vs_dt["problems"] \
            and set(lm["problems"]) <= (set(dt.get("problems", [])) | ({"color cast"} if dt.get("slight") else set())) \
            & {"color cast", "washed out"}:
        return "supported", "the camera's JPEG has a look of its own: LibRaw's and darktable's renders agree with Lightmill's"
    if lr["ok"]:
        unlisted = "; LibRaw doesn't list the camera" if not e["in_libraw_list"] else ""
        if not e["in_libraw_list"] and {"color cast", "washed out"} & set(lr.get("problems", [])):
            # A camera LibRaw doesn't know, whose colors it gets wrong itself: LibRaw's.
            theirs = list(lm["problems"])
        else:
            theirs = [p for p in lm["problems"] if explains(lr, lm, p)]
        ours = [p for p in lm["problems"] if p not in theirs]
        if theirs and not ours:
            return "libraw", f"{what} (LibRaw's own render too{unlisted})" + against
        if theirs:
            return "lightmill", f"{', '.join(ours)} (Lightmill's); {', '.join(theirs)} (LibRaw's own render too{unlisted})" + against
    return "lightmill", what + against


def clean_error(text):
    """An error as lightmill-cli reported it, without Swift's wrapping."""
    text = re.sub(r"^.*?(Fatal error: )?Error raised at top level: ", "", text or "")
    quoted = re.search(r'Optional\("(.*)"\)', text)
    return (quoted.group(1).replace("\\'", "'") if quoted else text).strip()


def explains(libraw, lightmill, problem):
    """Whether LibRaw's own render has this problem of Lightmill's about as badly, so it's
    LibRaw's. (LibRaw's own development differs a little anyway; a slight cast of its own
    doesn't excuse a strong one in Lightmill's.)"""
    mine = libraw.get("problems", [])
    if problem in ("garbled", "band along an edge", "rotated", "shape"):
        return problem in mine or "garbled" in mine
    if problem == "color cast":
        cast = libraw.get("cast") or 0
        return cast > LIMITS["slight cast"] and cast >= 0.5 * (lightmill.get("cast") or 0)
    if problem == "washed out":
        return "washed out" in mine and (libraw.get("saturation") or 1) <= 2 * (lightmill.get("saturation") or 0)
    return False


def decided(e, overrides):
    o = overrides.get(e["sha256"])
    return (o["verdict"], o["reason"]) if o else (e["verdict"], e["reason"])


# Results

def load():
    if os.path.exists(RESULTS):
        return json.load(open(RESULTS))
    return {"about": "Every CC0 raw on raw.pixls.us, checked by tools/cameras/survey.py.", "raws": {}}


def save(results):
    with lock:
        tmp = RESULTS + ".tmp"
        json.dump(results, open(tmp, "w"), indent=1, sort_keys=True, ensure_ascii=False)
        open(tmp, "a").write("\n")
        os.replace(tmp, RESULTS)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--redo", action="store_true")
    ap.add_argument("--only", action="append", help="only raws whose camera or mode contains this (repeatable: any of them)")
    ap.add_argument("--keep-raws", metavar="DIR", help="keep the raws it downloads, in DIR, instead of deleting them")
    ap.add_argument("--jobs", type=int, default=2)
    ap.add_argument("--limit", type=int, help="check at most this many (for trying it out)")
    ap.add_argument("--samples", action="store_true", help="only the raws already in the samples folder")
    ap.add_argument("--only-verdict", help="only raws whose verdict so far is one of these, separated by commas"
                    " (to check them again elsewhere: a Mac, for Apple's decoder)")
    ap.add_argument("--shard", help="K/N: only every Nth raw, from the Kth (to split the work between machines)")
    ap.add_argument("--doc", action="store_true")
    ap.add_argument("--rejudge", action="store_true", help="compare the kept renders again (after changing the limits)")
    ap.add_argument("--merge", nargs="+", metavar="FILE", help="merge other runs' results (shards; a Mac's re-check) into these")
    ap.add_argument("--import", dest="import_dir", metavar="DIR",
                    help="a run's results and renders (a downloaded release): take them, judge again, rewrite the page")
    ap.add_argument("--identify", action="store_true",
                    help="only record what LibRaw makes of each raw (for the camera table), keeping its verdict")
    ap.add_argument("--work", default=os.path.expanduser("~/Library/Caches/Lightmill/camera-survey"))
    a = ap.parse_args()
    results = load()
    before = apple_decoded(results)
    if a.merge or a.import_dir:
        parts = list(a.merge or [])
        if a.import_dir:
            # A run's release: its results, and the renders to look at and judge again.
            for t in sorted(glob.glob(os.path.join(a.import_dir, "renders*.tar.gz"))):
                with tarfile.open(t) as tar:
                    tar.extractall(a.work, filter="data")
            parts.append(os.path.join(a.import_dir, "survey.json"))
        for part in parts:
            merge(results, json.load(open(part)))
        if not a.rejudge and not a.import_dir:
            save(results)
            return
        a.rejudge = True
    if a.rejudge:
        cameras = run(["libraw-cameras"])[1].splitlines() if os.path.exists(CLI) else None
        if cameras:
            results["libraw_cameras"] = cameras
        for entry in results["raws"].values():
            if entry.get("verdict") != "error":
                if cameras:
                    entry["in_libraw_list"] = libraw_lists(entry, cameras)
                try:
                    judge(copy.deepcopy(entry), os.path.join(a.work, "renders", entry["sha256"][:16]))
                except FileNotFoundError:
                    continue   # its renders aren't here: its verdict stays as it was
                judge(entry, os.path.join(a.work, "renders", entry["sha256"][:16]))
        save(results)
        write_doc(results)
        report_apple_decoded(before, apple_decoded(results))
        return
    if a.doc:
        if os.path.exists(CLI):
            results["libraw_cameras"] = run(["libraw-cameras"])[1].splitlines()
            save(results)
        write_doc(results)
        return
    os.makedirs(os.path.join(a.work, "renders"), exist_ok=True)
    if not os.environ.get("LIGHTMILL_CLI"):
        print("Building lightmill-cli", flush=True)
        subprocess.run(["swift", "build", "-c", "release", "--product", "lightmill-cli"],
                       cwd=os.path.join(ROOT, "LightmillCore"), check=True, capture_output=True)
    cameras = run(["libraw-cameras"])[1].splitlines()
    results["libraw_cameras"] = cameras
    results["libraw"] = libraw_version()
    if not a.identify:
        results.setdefault("tools", {})[platform.system()] = tool_versions()
    raws = [r for r in repository() if r["cc0"]]
    results["available"] = {"raws": len(raws), "cameras": len({(r["make"], r["model"]) for r in raws})}
    if a.only_verdict:
        wanted = set(a.only_verdict.split(","))
        raws = [r for r in raws if results["raws"].get(r["sha256"], {}).get("verdict") in wanted]
        a.redo = True
    if a.shard:
        k, n = (int(x) for x in a.shard.split("/"))
        raws = [r for i, r in enumerate(sorted(raws, key=lambda r: r["sha256"])) if i % n == k]
    if a.samples:
        raws = [r for r in raws if r["sha256"] in local_samples()]
    if a.only:
        raws = [r for r in raws if any(o.lower() in f"{r['make']} {r['model']} {r['mode']}".lower() for o in a.only)]
    if a.identify:
        todo = [r for r in raws if r["sha256"] in results["raws"]
                and (a.redo or "identity" not in results["raws"][r["sha256"]])]
        print(f"Identifying {len(todo)} raws", flush=True)

        def ident(raw):
            try:
                return raw, identify_only(raw, a.work)
            except Exception as e:  # noqa: BLE001
                return raw, {"error": str(e)[:200]}

        with futures.ThreadPoolExecutor(a.jobs) as pool:
            for n, (raw, identity) in enumerate(pool.map(ident, todo), 1):
                with lock:
                    entry = results["raws"][raw["sha256"]]
                    entry["identity"] = identity
                    entry["identified"] = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
                print(f"[{n}/{len(todo)}] {raw['make']} {raw['model']} — {raw['mode']}: "
                      + (identity.get("error") or f"{identity['decoder']} {identity['layout']}"), flush=True)
                if n % 50 == 0:
                    save(results)
        save(results)
        return

    def needed(r):
        e = results["raws"].get(r["sha256"])
        return a.redo or e is None or e.get("verdict") == "error" or (DARKTABLE and "darktable" not in e)
    todo = [r for r in raws if needed(r)]
    # One raw from every camera first, so each camera has an answer before any has all:
    # its smallest in a usual mode (odd crops often come from modified firmware, without
    # a JPEG of their own), and only cameras without an answer yet.
    def usual(r):
        return bool(re.search(r"\((3:2|4:3|1:1|5:4|16:9)\)\s*$", r["mode"])) and not re.search(r"(?i)\b[sm]raw|small|medium", r["mode"])
    answered = {(e["make"], e["model"]) for e in results["raws"].values() if e.get("verdict") not in ("error", "unchecked")}
    first = {}
    for r in todo:
        key = (r["make"], r["model"])
        if key not in answered and (key not in first or (not usual(first[key]), first[key]["mb"] or 0) > (not usual(r), r["mb"] or 0)):
            first[key] = r
    firsts = {r["sha256"] for r in first.values()}
    # Newest additions first (mostly the newest cameras, which matter to most people).
    todo.sort(key=lambda r: r["added"] or "", reverse=True)
    todo.sort(key=lambda r: r["sha256"] not in firsts)
    if a.limit:
        todo = todo[:a.limit]
    print(f"{len(raws)} CC0 raws from {len({(r['make'], r['model']) for r in raws})} cameras; checking {len(todo)}", flush=True)
    done = 0

    def one(raw):
        try:
            return check(raw, a.work, cameras, a.keep_raws)
        except Exception as e:  # noqa: BLE001 (a failed download shouldn't stop the rest)
            entry = {k: raw[k] for k in ("make", "model", "mode", "file", "id", "sha256")}
            entry["verdict"], entry["reason"] = "error", str(e)[:200]
            return entry

    with futures.ThreadPoolExecutor(a.jobs) as pool:
        for entry in pool.map(one, todo):
            done += 1
            entry["checked"] = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
            entry["platform"] = platform.system()
            with lock:
                results["raws"][entry["sha256"]] = entry
            print(f"[{done}/{len(todo)}] {entry['verdict']:<10} {entry['make']} {entry['model']} — {entry['mode']}"
                  + (f": {entry['reason']}" if entry["reason"] else ""), flush=True)
            if done % 10 == 0:
                save(results)
    save(results)
    write_doc(results)
    report_apple_decoded(before, apple_decoded(results))


def report_apple_decoded(before, after):
    """Says how many camera modes Apple's decoder develops, and which are new: the aim is
    fewer over time."""
    print(f"\nApple's decoder: {apple_decoded_line(after)} (was {len(before)} modes).", flush=True)
    added = sorted(set(after) - set(before))
    if added:
        print("  NEW, up from the last results:", flush=True)
        for make, model, mode in added:
            print(f"    {make} {model} — {mode}: {FALLBACK_REASONS[after[(make, model, mode)]]}", flush=True)
    for make, model, mode in sorted(set(before) - set(after)):
        print(f"  no longer needed: {make} {model} — {mode}", flush=True)


def merge(results, other):
    """Takes another run's results: for each raw, the newer check. A Mac without darktable
    keeps darktable's result from the run that had it."""
    for sha, new in other.get("raws", {}).items():
        old = results["raws"].get(sha)
        # An --identify run adds what LibRaw makes of the raw, without checking it again.
        if old and "identity" in new and new.get("identified", new.get("checked", "")) > old.get("identified", old.get("checked", "")):
            old["identity"] = new["identity"]
            if "identified" in new:
                old["identified"] = new["identified"]
        if old and old.get("checked", "") >= new.get("checked", ""):
            continue
        if old and new.get("verdict") == "error" and old.get("verdict") != "error":
            continue  # a check that crashed doesn't replace one that finished
        if old and new.get("darktable", {}).get("error") == "darktable-cli isn't installed" and old.get("darktable"):
            new = dict(new, darktable=old["darktable"])
        results["raws"][sha] = new
    for key in ("libraw", "available"):
        results[key] = other.get(key, results.get(key))
    results.setdefault("tools", {}).update(other.get("tools", {}))
    for key in ("overrides", "issues"):
        results.setdefault(key, {}).update(other.get(key, {}))


def tool_versions():
    """What this run used, so runs can be compared."""
    def first_line(args):
        try:
            return subprocess.run(args, capture_output=True, text=True, timeout=120).stdout.strip().splitlines()[0]
        except (OSError, IndexError, subprocess.TimeoutExpired):
            return None
    commit = first_line(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"])
    return {"lightmill": commit, "libraw": libraw_version(), "darktable": first_line([DARKTABLE, "--version"]) if DARKTABLE else None,
            "exiftool": first_line(["exiftool", "-ver"])}


def libraw_version():
    text = open(os.path.join(ROOT, "LightmillCore", "Sources", "CLibRaw", "LibRaw", "libraw", "libraw_version.h")).read()
    return ".".join(re.search(rf"#define LIBRAW_{k}_VERSION (\d+)", text).group(1) for k in ("MAJOR", "MINOR", "PATCH"))


PLAIN = {
    "garbled": "comes out scrambled or blank",
    "color cast": "a color cast",
    "washed out": "washed-out colors",
    "band along an edge": "a band of wrong color along an edge",
    "rotated": "turned the wrong way",
    "shape": "the wrong shape",
}


def plain(entry):
    """What's wrong with a raw, for people: what they'd see, and whose problem it is."""
    v = entry["verdict"]
    if entry.get("overridden"):
        return entry["reason"]
    if v == "doubtful":
        return "not sure yet: " + entry["reason"]
    if v == "unreadable":
        return "LibRaw can't open it" + ("" if entry.get("in_libraw_list") else " (it doesn't list the camera)")
    problems = entry.get("lightmill", {}).get("problems") or []
    seen = ", ".join(PLAIN.get(p, p) for p in problems)
    if v == "libraw":
        if not entry["libraw"].get("color_matrix", True):
            return f"{seen} (LibRaw has no color matrix for the camera)"
        return f"{seen} (LibRaw's own render too" + ("" if entry.get("in_libraw_list") else "; it doesn't list the camera") + ")"
    return f"{seen} (Lightmill's)"


# The camera page (lightmill.app/cameras): docs/cameras.json, one entry per camera.

# raw.pixls.us spells some makes several ways.
MAKES = {"autel robotics": "Autel", "blackmagic design": "Blackmagic", "gitup": "GitUp", "kandao": "KanDao",
         "minolta": "Minolta", "olympus": "Olympus", "parrot": "Parrot", "sjcam": "SJCAM", "asus": "ASUS",
         "bq": "BQ", "huawei": "Huawei", "moto g8plus": "Motorola", "motorola": "Motorola",
         "yi technology": "YI", "xiaoyi": "YI", "raspberrypi": "Raspberry Pi", "fujifilm": "Fujifilm"}
# Names people know a camera by that neither raw.pixls.us nor LibRaw gives: Canon's
# Rebel (America) and Kiss (Japan) names for the same cameras.
CANON = {"300D": "Digital Rebel, Kiss Digital", "350D": "Rebel XT, Kiss Digital N", "400D": "Rebel XTi, Kiss Digital X",
         "450D": "Rebel XSi, Kiss X2", "1000D": "Rebel XS, Kiss F", "500D": "Rebel T1i, Kiss X3",
         "550D": "Rebel T2i, Kiss X4", "600D": "Rebel T3i, Kiss X5", "1100D": "Rebel T3, Kiss X50",
         "650D": "Rebel T4i, Kiss X6i", "700D": "Rebel T5i, Kiss X7i", "100D": "Rebel SL1, Kiss X7",
         "1200D": "Rebel T5, Kiss X70", "750D": "Rebel T6i, Kiss X8i", "760D": "Rebel T6s, 8000D",
         "1300D": "Rebel T6, Kiss X80", "800D": "Rebel T7i, Kiss X9i", "77D": "9000D", "200D": "Rebel SL2, Kiss X9",
         "2000D": "Rebel T7, Kiss X90", "4000D": "Rebel T100, 3000D", "250D": "Rebel SL3, Kiss X10, 200D Mark II",
         "850D": "Rebel T8i, Kiss X10i", "M50": "Kiss M"}
ROMAN = {"2": "II", "3": "III", "4": "IV", "5": "V", "6": "VI", "7": "VII"}
# Short notes in LibRaw's list that aren't other names for the camera.
NOT_A_NAME = re.compile(r"(?i)hack|support|format|only|firmware|DNG\)")


def make_name(make):
    return MAKES.get(make.lower(), make)


def norm(s):
    """For telling names apart: the P25+ isn't the P25."""
    return re.sub(r"[^a-z0-9+]", "", s.lower())


def same(name):
    """For matching names: "K-3 Mark II", "K-3 II" and "K-3M2" are one camera."""
    romans = {"ii": "2", "iii": "3", "iv": "4", "v": "5", "vi": "6", "vii": "7"}
    name = re.sub(r"\b(?:mark\s*)?(ii|iii|iv|vi|vii|v)\b", lambda m: "m" + romans[m.group(1)], name.lower())
    return norm(name)


def model_name(make, model):
    """The model without the make repeated ("SIGMA DP2 Merrill", "SAMSUNG-SM-G930A")."""
    m = re.match(re.escape(make) + r"[\s-]+", model, re.I)
    return model[m.end():] if m else model


def libraw_entries(cameras):
    """LibRaw's camera list as (make, name, other names): "Sony ILCE-7M4 (A7 IV)" is
    ("Sony", "ILCE-7M4", ["A7 IV"]). CHDK firmware hacks and the DNG catch-all are left out."""
    out = []
    for entry in cameras or []:
        if "CHDK" in entry or entry.startswith("Adobe Digital Negative"):
            continue
        aliases = [a.strip() for a in re.findall(r"\(([^)]*)\)", entry) if not NOT_A_NAME.search(a)]
        name = re.sub(r"\s*\([^)]*\)", "", entry).strip()
        make, _, model = name.partition(" ")
        for two in ("Phase One", "OM Digital Solutions", "OM System", "Autel Robotics", "Blackmagic Design"):
            if name.startswith(two + " "):
                make, model = two, name[len(two) + 1:]
        out.append((make_name(make), model, aliases))
    return out


def everyday_names(make, model):
    """Other names for a camera, for searching: Sony's α numbers, Nikon's Z 6_3 as Z 6 III,
    Canon's Rebel and Kiss names."""
    names = []
    m = re.fullmatch(r"ILCE-(\d{4})A?", model)
    if make == "Sony" and m:
        names.append("a" + m.group(1))
    m = re.fullmatch(r"(Z ?\d+)_(\d)", model)
    if make == "Nikon" and m:
        names.append(f"{m.group(1)} {ROMAN.get(m.group(2), m.group(2))}")
    m = re.fullmatch(r"EOS (\w+)", model)
    if make == "Canon" and m and m.group(1) in CANON:
        names += CANON[m.group(1)].split(", ")
    return names


ISSUE_URL = "https://github.com/donald-pinckney/lightmill/issues/"


def camera_summary(results):
    """Every camera, with what someone choosing an editor needs: works; works with colors
    slightly different; some raw settings don't work yet; doesn't work yet; or probably
    works but not tested (LibRaw lists it, and there was no sample or nothing to compare
    it with). With why, in plain words, and the issue tracking it."""
    overrides, issues, notes = results.get("overrides", {}), results.get("issues", {}), results.get("issue_notes", {})
    listed = libraw_entries(results.get("libraw_cameras"))
    cameras = {}
    for e in results["raws"].values():
        if e.get("verdict") == "error":
            continue
        make = make_name(e["make"])
        model = model_name(make, e["model"])
        cam = cameras.setdefault((make, norm(model)), {"make": make, "model": model, "raws": [], "keys": set()})
        cam["raws"].append(decided(e, overrides)[0])
        cam["apple"] = cam.get("apple", False) or fallback_reason(e, overrides) is not None
        cam["keys"].add(f"{e['make']} {e['model']}")
        cam.setdefault("slight", False)
        if e["verdict"] == "supported" and e["sha256"] not in overrides and e.get("lightmill", {}).get("slight"):
            cam["slight"] = True
        cam.setdefault("listed", e.get("in_libraw_list", True))
        cam["listed"] = cam["listed"] and e.get("in_libraw_list", True)
    out, matched = [], set()
    for (make, _), cam in sorted(cameras.items(), key=lambda kv: (kv[0][0].lower(), kv[1]["model"].lower())):
        aliases = everyday_names(make, cam["model"])
        if re.search(r"_\d$", cam["model"]) and aliases:
            # Nikon's Z 6_2 is the Z 6 II: shown by the name people know.
            cam["model"], aliases = aliases[0], [cam["model"]] + aliases[1:]
        known = {same(n) for n in [cam["model"], *aliases]}
        for i, (lmake, lmodel, lalias) in enumerate(listed):
            if norm(lmake)[:4] == norm(make)[:4] and (libraw_lists({"model": cam["model"]}, [lmodel])
                                                      or known & {same(n) for n in lmodel.split(" / ") + lalias}):
                matched.add(i)
                cam["listed"] = True
                aliases += [n.strip() for n in lmodel.split(" / ") + lalias]
        vs = cam["raws"]
        failed = [v for v in vs if v in ("lightmill", "libraw", "unreadable")]
        some = any(v in ("supported", "unchecked") for v in vs)
        issue = next((issues[k] for k in sorted(cam["keys"]) if k in issues), None)
        if not failed and "supported" in vs:
            status = "slight" if cam["slight"] else "works"
            if status == "slight":
                issue = issue or 20
        elif not failed:
            status = "untested"
        else:
            status = "partly" if some else "no"
        why = []
        if status == "slight":
            why.append("Colors come out slightly different from the camera's own.")
        elif status == "untested":
            why.append("Its raws open, but there was nothing to compare them with.")
        elif status in ("partly", "no"):
            some_of = "Some of its raws" if status == "partly" else "Its raws"
            if issue and str(issue) in notes:
                why.append(notes[str(issue)])
            for fault in [] if issue and str(issue) in notes else dict.fromkeys(failed):
                if fault == "lightmill":
                    why.append(f"{some_of} come out wrong. That needs a fix in Lightmill.")
                elif fault == "libraw":
                    why.append(f"{some_of} come out wrong in LibRaw, which Lightmill reads raws with."
                               " That waits for a LibRaw update.")
                elif fault == "unreadable":
                    why.append(f"{some_of} can't be opened yet." + (" That waits for a LibRaw update." if cam["listed"]
                               else " LibRaw, which Lightmill reads raws with, doesn't support the camera yet."))
        names = []
        for n in aliases:
            if len(n) > 2 and norm(n) != norm(cam["model"]) and norm(n) not in map(norm, names) \
                    and ("+" in n) == ("+" in cam["model"]):
                names.append(n)
        if cam["apple"] and status in ("works", "slight", "partly"):
            why.append("On Macs, iPhones and iPads, Apple's raw decoder develops it: LibRaw, which Lightmill reads raws with,"
                       " can't yet.")
        out.append({"make": make, "model": cam["model"], "names": names, "status": status,
                    "why": " ".join(dict.fromkeys(why)), "issue": issue, "raws": len(vs)})
        if cam["apple"]:
            out[-1]["apple_decoder"] = True   # the site can say so
    for i, (make, model, aliases) in enumerate(listed):
        if i not in matched:
            out.append({"make": make, "model": model, "names": aliases, "status": "untested",
                        "why": "LibRaw, which Lightmill reads raws with, supports it. No sample raw was checked.",
                        "issue": None, "raws": 0})
    natural = lambda t: [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", t.lower())]
    out.sort(key=lambda c: (c["make"].lower(), natural(norm(c["model"]))))
    counts = {k: sum(1 for c in out if c["status"] == k) for k in ("works", "slight", "partly", "no", "untested")}
    return {"about": "Generated by tools/cameras/survey.py from survey.json, for lightmill.app/cameras.",
            "libraw": results.get("libraw"), "issues": ISSUE_URL,
            "counts": counts, "supported": counts["works"] + counts["slight"], "cameras": out}


TABLE = os.path.join(ROOT, "LightmillCore", "Sources", "LightmillCore", "Cameras", "CameraSupportTable.swift")


def table_key(s):
    """CameraSupport.key: names without case, spaces or punctuation, but "+"."""
    return "".join(c for c in s.lower() if c.isalnum() or c == "+")


def develop_note(issue, notes):
    """The line Develop shows for a known problem, from the camera page's note for its issue
    ("Its raws come out with a red cast." → "Raws from this camera come out with a red cast
    in this version. A fix is coming.")."""
    text = notes.get(str(issue)) if issue else None
    if not text:
        return "Raws like this one don't come out right in this version. A fix is coming."
    for old, new in (("Its raws", "Raws from this camera"), ("Some of its raws", "Some raws from this camera"),
                     ("Its ", "This camera's ")):
        if text.startswith(old):
            text = new + text[len(old):]
            break
    first = text.partition(". ")[0].rstrip(".")
    # "…a strong color cast in this version: the camera's sensor has four colors…"
    what, colon, why = first.partition(": ")
    return f"{what} in this version{colon}{why}. A fix is coming."


# Problems of some shots rather than of a mode (the highest ISOs, #3; fringes where
# highlights meet the sky, #13): never noted on every photo from the camera.
SHOT_ISSUES = {3, 13}


def camera_table(results):
    """The modes import treats differently (CameraSupport): for each camera, as LibRaw names
    it, the raws grouped by decoder and layout. A group whose every raw failed is listed: as
    can't develop when LibRaw can't decode it or decodes it wrong (or Lightmill can't open
    it), as works with Apple's decoder when every raw of it is one LibRaw gets wrong and
    Apple's decoder develops, as a known problem when it's Lightmill's and has an issue. A group with any raw
    that works is left out, so one odd raw (an extreme ISO) never keeps a mode out. When
    every raw of a camera LibRaw doesn't list can't be developed, the whole camera is."""
    overrides, issues, notes = results.get("overrides", {}), results.get("issues", {}), results.get("issue_notes", {})
    cameras = {}
    for e in results["raws"].values():
        identity = e.get("identity") or {}
        if e.get("verdict") == "error" or "decoder" not in identity:
            continue  # LibRaw can't open it: import asks Apple's decoder instead
        verdict, _ = decided(e, overrides)
        if verdict == "supported" and e.get("fallback_reason") == "libraw-wrong" and e["sha256"] not in overrides:
            kind = "fallback"   # LibRaw gets it wrong; Apple's decoder develops it
        elif verdict in ("supported", "unchecked", "doubtful"):
            kind = "works"
        elif verdict == "lightmill" and (e.get("lightmill") or {}).get("ok"):
            kind = "works" if issues.get(f"{e['make']} {e['model']}") in SHOT_ISSUES else "problem"
        else:
            kind = "cant"   # LibRaw's problem, unreadable, or Lightmill can't open it
        key = (table_key(identity["make"]), table_key(identity["model"]))
        cameras.setdefault(key, {"make": identity["make"], "model": identity["model"], "raws": []})["raws"].append(
            (e, kind, (identity["decoder"], identity["layout"])))
    entries = []
    for cam in sorted(cameras.values(), key=lambda c: (c["make"].lower(), c["model"].lower())):
        raws = cam["raws"]
        if all(k == "works" for _, k, _ in raws):
            continue
        if all(k == "cant" for _, k, _ in raws) and not any(e.get("in_libraw_list") for e, _, _ in raws):
            entries.append((cam["make"], cam["model"], None, None, ("cant",)))
            continue
        if all(k == "fallback" for _, k, _ in raws):
            entries.append((cam["make"], cam["model"], None, None, ("fallback",)))
            continue
        modes = {}
        for e, k, mode in raws:
            modes.setdefault(mode, []).append((e, k))
        for (decoder, layout), group in sorted(modes.items()):
            kinds = {k for _, k in group}
            if "works" in kinds:
                continue
            if kinds == {"cant"}:
                entries.append((cam["make"], cam["model"], decoder, layout, ("cant",)))
                continue
            if kinds == {"fallback"}:
                entries.append((cam["make"], cam["model"], decoder, layout, ("fallback",)))
                continue
            if kinds <= {"cant", "fallback"}:
                # Apple's decoder develops some of them, not all: not one to rely on.
                entries.append((cam["make"], cam["model"], decoder, layout, ("cant",)))
                continue
            found = [issues.get(f"{e['make']} {e['model']}") for e, k in group if k == "problem"]
            issue = max(set(found), key=found.count) if any(found) else None
            entries.append((cam["make"], cam["model"], decoder, layout, ("problem", develop_note(issue, notes), issue)))
    return entries


def write_table(results):
    def q(s):
        return "nil" if s is None else json.dumps(s, ensure_ascii=False)
    lines = ["// Generated by tools/cameras/survey.py --doc from tools/cameras/survey.json. Don't edit.",
             "// The raws import treats differently: see CameraSupport.", "",
             "extension CameraSupport {", "    public static let table: [Entry] = ["]
    for make, model, decoder, layout, verdict in camera_table(results):
        args = [q(make), q(model)]
        if decoder is not None:
            args.append(f"decoder: {q(decoder)}")
        if layout is not None:
            args.append(f"layout: {q(layout)}")
        if verdict[0] == "cant":
            args.append(".cantDevelop")
        elif verdict[0] == "fallback":
            args.append(".worksWithFallback")
        else:
            args.append(f".knownProblem(note: {q(verdict[1])}, issue: {verdict[2] if verdict[2] else 'nil'})")
        lines.append(f"        .init({', '.join(args)}),")
    lines += ["    ]", "}", ""]
    open(TABLE, "w").write("\n".join(lines))


# The issue that tracks bringing down the raws only Apple's decoder develops.
FALLBACK_ISSUE = 80
FALLBACK_REASONS = {"libraw-cant-open": "LibRaw can't open it", "libraw-wrong": "LibRaw gets it wrong"}


def fallback_reason(e, overrides=None):
    """Why Apple's decoder develops this raw, when it does: "libraw-cant-open" or
    "libraw-wrong" (None when LibRaw does, or nothing does). Results from before the field
    was recorded say it by their decoder."""
    if decided(e, overrides or {})[0] != "supported":
        return None
    if e.get("fallback_reason"):
        return e["fallback_reason"]
    return "libraw-cant-open" if (e.get("lightmill") or {}).get("decoder") == "Core Image" else None


def apple_decoded(results):
    """The camera modes Apple's decoder develops, as {(make, model, mode): reason}: the
    count the survey keeps, to bring down over time (#71)."""
    overrides = results.get("overrides", {})
    out = {}
    for e in results["raws"].values():
        if e.get("verdict") == "error":
            continue
        reason = fallback_reason(e, overrides)
        if reason:
            out[(make_name(e["make"]), model_name(make_name(e["make"]), e["model"]), e["mode"])] = reason
    return out


def apple_decoded_line(found):
    cameras = {(make, model) for make, model, _ in found}
    by = {r: sum(1 for v in found.values() if v == r) for r in FALLBACK_REASONS}
    return (f"{len(cameras)} cameras ({len(found)} modes) develop with Apple's decoder: {by['libraw-cant-open']}"
            f" because LibRaw can't open them, {by['libraw-wrong']} because LibRaw decodes them wrong")


def write_doc(results):
    overrides = results.get("overrides", {})
    raws = []
    for e in results["raws"].values():
        if e.get("verdict") != "error":
            e = dict(e)
            e["verdict"], e["reason"] = decided(e, overrides)
            e["overridden"] = e["sha256"] in overrides
            raws.append(e)
    issues = results.get("issues", {})
    apple = apple_decoded(results)
    cameras = {}
    for e in raws:
        make = make_name(e["make"])
        cameras.setdefault((make, norm(model_name(make, e["model"]))), []).append(e)
    counts = {"Yes": 0, "Partly": 0, "No": 0, "Not compared": 0}
    rows = {}
    for (make, _), es in sorted(cameras.items(), key=lambda kv: (kv[0][0].lower(), kv[0][1])):
        model = model_name(make, es[0]["model"])
        verdicts = {e["verdict"] for e in es}
        failed = sorted((e for e in es if e["verdict"] not in ("supported", "unchecked")), key=lambda e: e["mode"])
        if not failed:
            result = "Yes" if "supported" in verdicts else "Not compared"
        else:
            result = "Partly" if "supported" in verdicts else "No"
        counts[result] += 1
        notes = []
        if len(failed) == 1 and len(es) == 1:
            notes.append(plain(failed[0]))
        else:
            notes += [f"{e['mode']}: {plain(e)}" for e in failed]
        if result == "Not compared":
            notes.append("decodes; nothing to compare with (no JPEG of the camera's, and darktable can't read it)")
        if any(e["verdict"] == "supported" and e.get("lightmill", {}).get("slight") for e in es):
            notes.append("colors slightly off from the camera's JPEG")
        reasons = {fallback_reason(e) for e in es} - {None}
        if "libraw-cant-open" in reasons:
            notes.append("read by Apple's decoder: LibRaw can't")
        if "libraw-wrong" in reasons:
            notes.append("developed by Apple's decoder: LibRaw gets it wrong")
        issue = next((issues[f"{e['make']} {e['model']}"] for e in es if f"{e['make']} {e['model']}" in issues), None)
        if issue:
            notes.append(f"[#{issue}](https://github.com/donald-pinckney/lightmill/issues/{issue})")
        rows.setdefault(make, []).append(f"| {model} | {len(es)} | {result} | {'; '.join(notes)} |")
    total = len(cameras)
    fault = {"libraw": 0, "lightmill": 0, "unreadable": 0, "doubtful": 0}
    for es in cameras.values():
        vs = {e["verdict"] for e in es}
        if not vs & {"supported", "unchecked"}:
            worst = next((v for v in ("lightmill", "libraw", "unreadable", "doubtful") if v in vs), None)
            if worst:
                fault[worst] += 1
    available = results.get("available", {})
    progress = []
    if available and len(raws) < available.get("raws", 0):
        progress = [f"**Still being checked:** {len(raws)} of {available['raws']} raws so far, from {total} of"
                    f" {available['cameras']} cameras.", ""]
    lines = [
        "# Cameras",
        "",
        f"Which cameras' raws Lightmill handles, checked with every CC0 raw on",
        f"[raw.pixls.us](https://raw.pixls.us): {len(raws)} raws from {total} cameras, several",
        "for a camera that has several modes (compressed, lossless, smaller sizes). Lightmill",
        f"decodes raws with [LibRaw](https://www.libraw.org) {results.get('libraw', '')}.",
        "",
        "Each raw is developed with Lightmill's defaults and compared with the JPEG the camera",
        "made of it. A camera works when every raw has the JPEG's picture, without a color cast",
        "or washed-out colors. Brightness and contrast aren't compared, because the camera's",
        "picture style and Lightmill's defaults differ on purpose. When the camera kept no JPEG,",
        "darktable's render stands in for it. When darktable's and LibRaw's renders agree with",
        "Lightmill's and only the JPEG differs (a picture style, a phone's processing), the",
        "camera works. When a camera doesn't work, LibRaw's own development says whose problem",
        "it is: LibRaw's (it doesn't know the camera, or decodes it wrong) or Lightmill's.",
        "",
        "Raws LibRaw can't open, or decodes wrong, were checked again on a Mac, where Lightmill",
        "falls back to Apple's raw decoder, as the apps do (on Macs, iPhones and iPads; not",
        "elsewhere). Apple's decoder can develop a raw differently from one system version to",
        "the next, so the aim is to need it less over time: the cameras it develops are listed",
        "at the end. Generated by `tools/cameras/survey.py`.",
        "",
    ] + progress + [
        f"- **Works:** {counts['Yes']} cameras",
        f"- **Some modes work:** {counts['Partly']}",
        f"- **Doesn't work:** {counts['No']} ({fault['libraw']} LibRaw's problem, {fault['lightmill']} Lightmill's,"
        f" {fault['unreadable']} that LibRaw can't open)",
        f"- **Decodes, but not compared** (no JPEG of the camera's, and darktable can't read it): {counts['Not compared']}",
        f"- **Developed by Apple's decoder:** {apple_decoded_line(apple)} ([the list](#developed-by-apples-decoder))",
        "",
    ]
    for make, make_rows in rows.items():
        lines += [f"## {make}", "", "| Camera | Raws | Works | Problems |", "|---|---|---|---|"] + make_rows + [""]
    lines += ["## Developed by Apple's decoder", "",
              "The camera modes that work only because Lightmill falls back to Apple's raw decoder, and why.",
              "Each LibRaw upgrade checks them again with LibRaw; bringing the list down is",
              f"[#{FALLBACK_ISSUE}]({ISSUE_URL}{FALLBACK_ISSUE}).", "",
              "| Camera | Mode | Why |", "|---|---|---|"]
    lines += [f"| {make} {model} | {mode} | {FALLBACK_REASONS[reason]} |" for (make, model, mode), reason in sorted(apple.items())]
    lines.append("")
    open(os.path.join(ROOT, "docs", "cameras.md"), "w").write("\n".join(lines))
    with open(os.path.join(ROOT, "docs", "cameras.json"), "w") as f:
        json.dump(camera_summary(results), f, indent=1, ensure_ascii=False)
        f.write("\n")
    if any("identity" in e for e in results["raws"].values()):
        write_table(results)


if __name__ == "__main__":
    main()
