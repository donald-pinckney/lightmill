#!/usr/bin/env python3
"""Compare Lightmill's renders of darktable edits with darktable's own.

For each raw (with its darktable XMP sidecar next to it), renders the edit with
darktable-cli and with `lightmill-cli develop`, both fitted to the same size, then
measures how they differ in CIELAB (also 4× smaller, so grain from different
demosaicing doesn't count as a difference) and writes a side-by-side for looking at.

Nothing is written next to the originals: each raw and sidecar is copied into the
work folder first, and darktable-cli runs with its own throwaway config directory and
an in-memory library, so it never touches the user's darktable setup.

    tools/compare_darktable.py LIST WORKDIR [--max 1600] [--lightmill PATH] [--darktable-cli PATH] [--lightmill-arg ARG]…

LIST has one raw path per line. Needs Pillow and NumPy. Results: WORKDIR/report.txt,
WORKDIR/report.json, and WORKDIR/<n>-<name>/compare.jpg (darktable | Lightmill | ΔE map).
"""
import argparse, json, os, shutil, subprocess, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

# --- colour maths (sRGB D65 -> XYZ -> CIELAB, CIEDE2000) -------------------------

def srgb_to_linear(c):
    c = c / 255.0
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)

M_SRGB_TO_XYZ = np.array([[0.4124564, 0.3575761, 0.1804375],
                          [0.2126729, 0.7151522, 0.0721750],
                          [0.0193339, 0.1191920, 0.9503041]])
WHITE_D65 = np.array([0.95047, 1.0, 1.08883])

def lab(rgb8):
    xyz = srgb_to_linear(rgb8.astype(np.float64)) @ M_SRGB_TO_XYZ.T / WHITE_D65
    f = np.where(xyz > (6 / 29) ** 3, np.cbrt(xyz), xyz / (3 * (6 / 29) ** 2) + 4 / 29)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)

def delta_e_2000(lab1, lab2):
    L1, a1, b1 = lab1[..., 0], lab1[..., 1], lab1[..., 2]
    L2, a2, b2 = lab2[..., 0], lab2[..., 1], lab2[..., 2]
    C1, C2 = np.hypot(a1, b1), np.hypot(a2, b2)
    Cm = (C1 + C2) / 2
    G = 0.5 * (1 - np.sqrt(Cm ** 7 / (Cm ** 7 + 25 ** 7)))
    a1p, a2p = (1 + G) * a1, (1 + G) * a2
    C1p, C2p = np.hypot(a1p, b1), np.hypot(a2p, b2)
    h1p, h2p = np.degrees(np.arctan2(b1, a1p)) % 360, np.degrees(np.arctan2(b2, a2p)) % 360
    dLp, dCp = L2 - L1, C2p - C1p
    dh = h2p - h1p
    dh = np.where(C1p * C2p == 0, 0, np.where(dh > 180, dh - 360, np.where(dh < -180, dh + 360, dh)))
    dHp = 2 * np.sqrt(C1p * C2p) * np.sin(np.radians(dh / 2))
    Lpm, Cpm = (L1 + L2) / 2, (C1p + C2p) / 2
    hsum = h1p + h2p
    Hpm = np.where(C1p * C2p == 0, hsum,
                   np.where(np.abs(h1p - h2p) <= 180, hsum / 2, np.where(hsum < 360, (hsum + 360) / 2, (hsum - 360) / 2)))
    T = (1 - 0.17 * np.cos(np.radians(Hpm - 30)) + 0.24 * np.cos(np.radians(2 * Hpm))
         + 0.32 * np.cos(np.radians(3 * Hpm + 6)) - 0.20 * np.cos(np.radians(4 * Hpm - 63)))
    SL = 1 + 0.015 * (Lpm - 50) ** 2 / np.sqrt(20 + (Lpm - 50) ** 2)
    SC, SH = 1 + 0.045 * Cpm, 1 + 0.015 * Cpm * T
    RT = -2 * np.sqrt(Cpm ** 7 / (Cpm ** 7 + 25 ** 7)) * np.sin(np.radians(60 * np.exp(-((Hpm - 275) / 25) ** 2)))
    return np.sqrt((dLp / SL) ** 2 + (dCp / SC) ** 2 + (dHp / SH) ** 2 + RT * (dCp / SC) * (dHp / SH))

# --- rendering ---------------------------------------------------------------------

def run(cmd, log):
    with open(log, "a") as f:
        f.write("$ " + " ".join(cmd) + "\n")
        f.flush()
        return subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT).returncode

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("list"); ap.add_argument("workdir")
    ap.add_argument("--max", type=int, default=1600)
    ap.add_argument("--lightmill", default=os.path.join(os.path.dirname(__file__), "../LightmillCore/.build/release/lightmill-cli"))
    ap.add_argument("--darktable-cli", default="/Applications/darktable.app/Contents/MacOS/darktable-cli")
    ap.add_argument("--lightmill-arg", action="append", default=[], help="passed on to lightmill-cli develop (repeatable)")
    a = ap.parse_args()
    os.makedirs(a.workdir, exist_ok=True)
    config = os.path.join(a.workdir, "darktable-config")
    os.makedirs(config, exist_ok=True)
    font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 28) if os.path.exists("/System/Library/Fonts/Helvetica.ttc") else None
    results = []
    raws = [l.strip() for l in open(a.list) if l.strip()]
    for n, raw in enumerate(raws, 1):
        name = os.path.basename(raw)
        d = os.path.join(a.workdir, f"{n:02d}-{os.path.splitext(name)[0]}")
        os.makedirs(d, exist_ok=True)
        log = os.path.join(d, "log.txt")
        src, xmp = os.path.join(d, name), os.path.join(d, name + ".xmp")
        if not os.path.exists(src): shutil.copy2(raw, src)
        shutil.copy2(raw + ".xmp", xmp)
        dt_out, sc_out = os.path.join(d, "darktable.png"), os.path.join(d, "lightmill.png")
        for f in (dt_out, sc_out):
            if os.path.exists(f): os.remove(f)
        run([a.darktable_cli, src, xmp, dt_out, "--width", str(a.max), "--height", str(a.max), "--hq", "true",
             "--apply-custom-presets", "false", "--core", "--configdir", config, "--library", ":memory:",
             "--conf", "plugins/imageio/format/png/bpp=8"], log)
        run([a.lightmill, "develop", src, sc_out, "--xmp", xmp, "--max", str(a.max)] + a.lightmill_arg, log)
        if not (os.path.exists(dt_out) and os.path.exists(sc_out)):
            results.append({"image": name, "error": f"a render failed; see {log}"}); continue
        dt, sc = Image.open(dt_out).convert("RGB"), Image.open(sc_out).convert("RGB")
        entry = {"image": name, "darktable_size": dt.size, "lightmill_size": sc.size}
        if abs(dt.size[0] - sc.size[0]) > 2 or abs(dt.size[1] - sc.size[1]) > 2:
            entry["error"] = "sizes differ"; results.append(entry); continue
        w, h = min(dt.size[0], sc.size[0]), min(dt.size[1], sc.size[1])
        A, B = np.asarray(dt)[:h, :w], np.asarray(sc)[:h, :w]
        la, lb = lab(A), lab(B)
        de = delta_e_2000(la, lb)
        lum = la[..., 0]
        bright = lum > 85
        # Tone and colour without pixel-level grain (demosaicing differs, so noise does):
        # both downsized 4× by averaging in linear light first.
        def shrink(rgb8):
            lin = srgb_to_linear(rgb8.astype(np.float64))
            hh, ww = (lin.shape[0] // 4) * 4, (lin.shape[1] // 4) * 4
            lin = lin[:hh, :ww].reshape(hh // 4, 4, ww // 4, 4, 3).mean((1, 3))
            return np.where(lin <= 0.0031308, 12.92 * lin, 1.055 * lin ** (1 / 2.4) - 0.055) * 255
        de_small = delta_e_2000(lab(shrink(A)), lab(shrink(B)))
        entry.update({
            "dE_mean_4x": round(float(de_small.mean()), 2), "dE_p95_4x": round(float(np.percentile(de_small, 95)), 2),
            "dE_mean": round(float(de.mean()), 2), "dE_p95": round(float(np.percentile(de, 95)), 2),
            "dE_p99": round(float(np.percentile(de, 99)), 2),
            "L_diff_mean": round(float((lb[..., 0] - la[..., 0]).mean()), 2),
            "a_diff_mean": round(float((lb[..., 1] - la[..., 1]).mean()), 2),
            "b_diff_mean": round(float((lb[..., 2] - la[..., 2]).mean()), 2),
            "dE_mean_bright": round(float(de[bright].mean()), 2) if bright.any() else None,
            "bright_fraction": round(float(bright.mean()), 4),
        })
        notes = [l.strip()[6:] for l in open(log) if l.strip().startswith("note: ")]
        entry["lightmill_notes"] = notes
        # darktable | Lightmill | ΔE (0 black … 10+ white)
        heat = Image.fromarray(np.clip(de * 25.5, 0, 255).astype(np.uint8)).convert("RGB")
        gap = 12
        canvas = Image.new("RGB", (3 * w + 2 * gap, h + 44), (30, 30, 30))
        for i, (im, label) in enumerate([(Image.fromarray(A), "darktable 5.6"), (Image.fromarray(B), "Lightmill"), (heat, "ΔE2000 (white = 10+)")]):
            canvas.paste(im, (i * (w + gap), 44))
            ImageDraw.Draw(canvas).text((i * (w + gap) + 8, 6), label, fill=(235, 235, 235), font=font)
        canvas.save(os.path.join(d, "compare.jpg"), quality=90)
        results.append(entry)
        print(f"{n:2d} {name:28s} ΔE mean {entry['dE_mean']:5.2f} p95 {entry['dE_p95']:5.2f}  4× smaller: mean {entry['dE_mean_4x']:5.2f} p95 {entry['dE_p95_4x']:5.2f}  "
              f"L {entry['L_diff_mean']:+5.2f} a {entry['a_diff_mean']:+5.2f} b {entry['b_diff_mean']:+5.2f}", flush=True)
    json.dump(results, open(os.path.join(a.workdir, "report.json"), "w"), indent=1)
    ok = [r for r in results if "dE_mean" in r]
    with open(os.path.join(a.workdir, "report.txt"), "w") as f:
        for r in results:
            f.write(json.dumps(r) + "\n")
        if ok:
            f.write(f"\n{len(ok)} compared: mean ΔE {np.mean([r['dE_mean'] for r in ok]):.2f} "
                    f"(4× smaller, without grain: {np.mean([r['dE_mean_4x'] for r in ok]):.2f}), "
                    f"mean L offset {np.mean([r['L_diff_mean'] for r in ok]):+.2f}\n")
    print(open(os.path.join(a.workdir, "report.txt")).read().splitlines()[-1] if ok else "nothing compared")

if __name__ == "__main__":
    sys.exit(main())
