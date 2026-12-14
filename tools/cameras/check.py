#!/usr/bin/env python3
"""Renders every camera in cameras.json and compares with baseline.json.

    tools/cameras/check.py            report what changed since the baseline
    tools/cameras/check.py --update   record the current results as the baseline,
                                      and rewrite docs/cameras.md

Run it when LibRaw is upgraded (only to a release), or when decoding or the default
develop changes. Each camera's result is its decoded size, the as-shot white, how much
is blown, and the mean colour of a 3×3 grid over the developed photo, enough to catch a
new crop, a colour shift or a band along an edge. The renders are kept for a look.

Samples are CC0 raws from raw.pixls.us, downloaded once to ~/Pictures/Lightmill CC0
Samples (shared with tools/screenshots) and checked against their SHA-256.
"""
import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HERE = os.path.join(ROOT, "tools", "cameras")
SAMPLES = os.path.expanduser("~/Pictures/Lightmill CC0 Samples")
# LIGHTMILL_CLI: compare another build's lightmill-cli (a candidate LibRaw) without
# building this checkout's.
CLI = os.environ.get("LIGHTMILL_CLI") or os.path.join(ROOT, "LightmillCore", ".build", "release", "lightmill-cli")
# How far a result may move before it counts as a change.
TOLERANCE = {"white": 0.005, "blown": 0.5, "colour": 4}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def sample(camera):
    path = os.path.join(SAMPLES, camera["file"])
    if os.path.exists(path) and sha256(path) == camera["sha256"]:
        return path
    os.makedirs(SAMPLES, exist_ok=True)
    print(f"Downloading {camera['file']} (raw.pixls.us can be slow)", flush=True)
    url = urllib.parse.quote(camera["url"], safe=":/")
    partial = path + ".part"
    with urllib.request.urlopen(url) as r, open(partial, "wb") as f:
        while block := r.read(1 << 20):
            f.write(block)
    if sha256(partial) != camera["sha256"]:
        os.remove(partial)
        sys.exit(f"{camera['file']}: SHA-256 doesn't match cameras.json")
    os.replace(partial, path)
    return path


def libraw_version():
    header = os.path.join(ROOT, "LightmillCore", "Sources", "CLibRaw", "LibRaw", "libraw", "libraw_version.h")
    text = open(header).read()
    parts = [re.search(rf"#define LIBRAW_{k}_VERSION (\d+)", text).group(1) for k in ("MAJOR", "MINOR", "PATCH")]
    return ".".join(parts)


def read_png(path):
    """The 8-bit RGBA PNGs lightmill-cli writes (no filtering): width, height, rows."""
    data = open(path, "rb").read()
    pos, idat, width, height = 8, b"", 0, 0
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, colour = struct.unpack(">IIBB", body[:10])
            assert (depth, colour) == (8, 6), "expected 8-bit RGBA"
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    raw = zlib.decompress(idat)
    stride = width * 4 + 1
    rows = [raw[y * stride + 1:(y + 1) * stride] for y in range(height)]
    assert all(raw[y * stride] == 0 for y in range(height)), "expected unfiltered rows"
    return width, height, rows


def grid_means(path):
    """Mean R, G, B of each cell of a 3×3 grid, top-left first."""
    width, height, rows = read_png(path)
    cells = []
    for gy in range(3):
        for gx in range(3):
            x0, x1 = width * gx // 3, width * (gx + 1) // 3
            y0, y1 = height * gy // 3, height * (gy + 1) // 3
            sums, n = [0, 0, 0], 0
            for y in range(y0, y1):
                row = rows[y]
                for x in range(x0, x1):
                    for k in range(3):
                        sums[k] += row[4 * x + k]
                    n += 1
            cells.append([round(s / max(n, 1)) for s in sums])
    return cells


def render(path, out):
    text = subprocess.run([CLI, "raw", path, out, "--max", "300"], capture_output=True, text=True, check=True).stdout
    size = re.search(r"— (\d+)×(\d+), decoded", text)
    white = re.search(r"as-shot illuminant x ([\d.]+) y ([\d.]+)", text)
    blown = re.search(r"blown ([\d.]+)%", text)
    return {
        "size": [int(size.group(1)), int(size.group(2))],
        "white": [float(white.group(1)), float(white.group(2))] if white else None,
        "blown": float(blown.group(1)) if blown else None,
        "colour": grid_means(out),
    }


def differences(old, new):
    found = []
    if old["size"] != new["size"]:
        found.append(f"size {old['size'][0]}×{old['size'][1]} → {new['size'][0]}×{new['size'][1]}")
    if (old["white"] is None) != (new["white"] is None) or (
            old["white"] and max(abs(a - b) for a, b in zip(old["white"], new["white"])) > TOLERANCE["white"]):
        found.append(f"as-shot white {old['white']} → {new['white']}")
    if old["blown"] is not None and new["blown"] is not None and abs(old["blown"] - new["blown"]) > TOLERANCE["blown"]:
        found.append(f"blown {old['blown']}% → {new['blown']}%")
    moved = max(abs(a - b) for oc, nc in zip(old["colour"], new["colour"]) for a, b in zip(oc, nc))
    if moved > TOLERANCE["colour"]:
        found.append(f"colour moved by up to {moved} of 255")
    return found


def write_doc(cameras, version):
    lines = [
        "# Cameras",
        "",
        "Cameras Lightmill has been tested with, one sample raw each (CC0, from",
        "[raw.pixls.us](https://raw.pixls.us)). Lightmill decodes raws with",
        f"[LibRaw](https://www.libraw.org) {version}, so most cameras LibRaw supports work;",
        "these are the ones checked. Generated from `tools/cameras/cameras.json` by",
        "`tools/cameras/check.py --update`.",
        "",
        "| Camera | Works | Known problem |",
        "|---|---|---|",
    ]
    for c in cameras:
        if c["status"] == "works":
            lines.append(f"| {c['camera']} | Yes | |")
        else:
            issue = f"[#{c['issue']}](https://github.com/donald-pinckney/lightmill/issues/{c['issue']})"
            lines.append(f"| {c['camera']} | No | {c['note']} ({issue}) |")
    open(os.path.join(ROOT, "docs", "cameras.md"), "w").write("\n".join(lines) + "\n")


def main():
    update = "--update" in sys.argv[1:]
    cameras = json.load(open(os.path.join(HERE, "cameras.json")))["cameras"]
    baseline_path = os.path.join(HERE, "baseline.json")
    baseline = json.load(open(baseline_path)) if os.path.exists(baseline_path) else {"libraw": None, "results": {}}
    version = libraw_version()

    if not os.environ.get("LIGHTMILL_CLI"):
        print("Building lightmill-cli", flush=True)
        subprocess.run(["swift", "build", "-c", "release", "--product", "lightmill-cli"],
                       cwd=os.path.join(ROOT, "LightmillCore"), check=True, capture_output=True)
    renders = tempfile.mkdtemp(prefix="lightmill-cameras-")
    results, changed = {}, 0
    print(f"LibRaw {version} (baseline: {baseline['libraw']}); renders in {renders}\n")
    for c in cameras:
        result = render(sample(c), os.path.join(renders, c["file"].rsplit(".", 1)[0] + ".png"))
        results[c["file"]] = result
        old = baseline["results"].get(c["file"])
        mark = "" if c["status"] == "works" else f"  (known wrong, #{c['issue']})"
        if old is None:
            print(f"  new      {c['camera']}{mark}")
        elif found := differences(old, result):
            changed += 1
            print(f"  CHANGED  {c['camera']}{mark}: " + "; ".join(found))
        else:
            print(f"  same     {c['camera']}{mark}")
    print(f"\n{changed} of {len(cameras)} changed. Look at the renders, update each camera's status "
          "in cameras.json, then run with --update.")
    if update:
        json.dump({"libraw": version, "results": results}, open(baseline_path, "w"), indent=1)
        open(baseline_path, "a").write("\n")
        write_doc(cameras, version)
        print("Baseline and docs/cameras.md updated.")


if __name__ == "__main__":
    main()
