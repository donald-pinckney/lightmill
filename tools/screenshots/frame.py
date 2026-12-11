#!/usr/bin/env python3
"""Frames the raw captures from take.sh as devices, for the README.

    frame.py <captures folder> <output folder>

The devices are drawn here rather than taken from Apple's product images, so there's no
licence to track: an iPhone (rounded screen, bezel, metal band, Dynamic Island, side
buttons) and a MacBook (the app's window on a wallpaper, a bezel with a notch, an
aluminium base). Shapes are drawn at four times the size and scaled down, for smooth
edges. Needs Pillow.
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

SS = 4  # supersampling for anti-aliased shapes


def rounded_mask(size, radius, ss=SS):
    w, h = size
    m = Image.new("L", (w * ss, h * ss), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, w * ss - 1, h * ss - 1), radius * ss, fill=255)
    return m.resize((w, h), Image.LANCZOS)


def shape(size, draw_fn, ss=SS):
    """An RGBA layer drawn by draw_fn(draw, scale) at ss× and scaled down."""
    w, h = size
    im = Image.new("RGBA", (w * ss, h * ss), (0, 0, 0, 0))
    draw_fn(ImageDraw.Draw(im), ss)
    return im.resize((w, h), Image.LANCZOS)


def vertical_gradient(size, top, bottom):
    w, h = size
    g = Image.new("RGBA", (1, h))
    for y in range(h):
        t = y / max(h - 1, 1)
        g.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(4)))
    return g.resize((w, h))


def iphone(screen):
    """An iPhone around a simulator screenshot (any size; proportions of an iPhone 17)."""
    screen = screen.convert("RGBA")
    W, H = screen.size
    r = int(0.137 * W)            # display corner radius
    bezel = int(0.034 * W)
    band = int(0.014 * W)         # the metal band around the edge
    pad = int(0.02 * W)           # room for the side buttons
    bw, bh = W + 2 * (bezel + band), H + 2 * (bezel + band)
    out = Image.new("RGBA", (bw + 2 * pad, bh + 2 * pad), (0, 0, 0, 0))

    def buttons(d, s):
        c = (70, 70, 74, 255)
        x0, x1 = 0, (pad + band) * s
        for top, length in ((0.19, 0.045), (0.26, 0.085), (0.36, 0.085)):  # action, volume up, down
            y = int((pad + bh * top) * s)
            d.rounded_rectangle((x0 + pad * s // 3, y, x1, y + int(bh * length * s)), 6 * s, fill=c)
        xr0, xr1 = (pad + bw - band) * s, (2 * pad + bw - pad // 3) * s
        y = int((pad + bh * 0.29) * s)
        d.rounded_rectangle((xr0, y, xr1, y + int(bh * 0.12 * s)), 6 * s, fill=c)

    out.alpha_composite(shape(out.size, buttons))
    body_r = r + bezel + band
    metal = vertical_gradient((bw, bh), (150, 150, 156, 255), (92, 92, 98, 255))
    out.paste(metal, (pad, pad), rounded_mask((bw, bh), body_r))
    black = Image.new("RGBA", (bw - 2 * band, bh - 2 * band), (8, 8, 10, 255))
    out.paste(black, (pad + band, pad + band), rounded_mask(black.size, body_r - band))
    out.paste(screen, (pad + band + bezel, pad + band + bezel), rounded_mask((W, H), r))

    def island(d, s):
        iw, ih = int(0.31 * W), int(0.092 * W)
        x = pad + band + bezel + (W - iw) // 2
        y = pad + band + bezel + int(0.028 * W)
        d.rounded_rectangle((x * s, y * s, (x + iw) * s, (y + ih) * s), ih * s // 2, fill=(0, 0, 0, 255))

    out.alpha_composite(shape(out.size, island))
    return out


def wallpaper(size):
    """A dark wallpaper with a warm glow, in Lightmill's accent."""
    w, h = size
    base = vertical_gradient((w, h), (28, 30, 38, 255), (12, 12, 16, 255))
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse((int(w * 0.45), int(-h * 0.35), int(w * 1.25), int(h * 0.75)), fill=(240, 161, 58, 70))
    glow = glow.filter(ImageFilter.GaussianBlur(w // 8))
    cool = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(cool).ellipse((int(-w * 0.3), int(h * 0.35), int(w * 0.55), int(h * 1.4)), fill=(70, 110, 200, 60))
    cool = cool.filter(ImageFilter.GaussianBlur(w // 8))
    base.alpha_composite(glow)
    base.alpha_composite(cool)
    return base


def macbook(window):
    """A MacBook whose screen shows the app's window on a wallpaper."""
    window = window.convert("RGBA")
    ww, wh = window.size
    W, H = int(ww / 0.86), int(ww / 0.86 * 0.646)   # the screen, 16:10-ish like a MacBook Pro
    screen = wallpaper((W, H))
    x, y = (W - ww) // 2, int((H - wh) * 0.62)
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((x, y + 20, x + ww, y + wh + 20), 40, fill=(0, 0, 0, 160))
    shadow = shadow.filter(ImageFilter.GaussianBlur(40))
    screen.alpha_composite(shadow)
    screen.alpha_composite(window, (x, y))

    bezel = int(0.018 * W)
    r = int(0.022 * W)
    lw, lh = W + 2 * bezel, H + 2 * bezel     # the lid
    base_w, base_h = int(lw * 1.12), int(lw * 0.028)
    out = Image.new("RGBA", (base_w, lh + base_h), (0, 0, 0, 0))
    ox = (base_w - lw) // 2
    lid = Image.new("RGBA", (lw, lh), (16, 16, 18, 255))
    out.paste(lid, (ox, 0), rounded_mask((lw, lh), r + bezel))
    out.paste(screen, (ox + bezel, bezel), rounded_mask((W, H), r))

    def notch(d, s):
        nw, nh = int(0.062 * W), int(0.019 * W)
        nx = ox + (lw - nw) // 2
        d.rounded_rectangle((nx * s, -nh * s, (nx + nw) * s, (bezel + nh) * s), nh * s // 2, fill=(16, 16, 18, 255))
        cx, cy, cr = (ox + lw // 2) * s, (bezel // 2 + nh // 3) * s, max(nh // 6, 2) * s
        d.ellipse((cx - cr, cy - cr, cx + cr, cy + cr), fill=(40, 44, 56, 255))

    out.alpha_composite(shape(out.size, notch))

    def base(d, s):
        y0 = lh * s
        d.rounded_rectangle((0, y0, base_w * s, (lh + base_h) * s), base_h * s // 2, fill=(178, 178, 184, 255))
        d.rectangle((0, y0, base_w * s, y0 + base_h * s // 2), fill=(196, 196, 202, 255))
        lip_w = int(lw * 0.14)
        lx = (base_w - lip_w) // 2
        d.rounded_rectangle((lx * s, y0, (lx + lip_w) * s, y0 + base_h * s // 2), base_h * s // 4, fill=(150, 150, 156, 255))

    out.alpha_composite(shape(out.size, base))
    return out


def shadowed(im, blur, dy, alpha):
    """im on a transparent canvas with room around it, over a soft shadow of its shape."""
    m = blur * 2 + abs(dy)
    out = Image.new("RGBA", (im.width + 2 * m, im.height + 2 * m), (0, 0, 0, 0))
    shade = Image.new("RGBA", im.size, (0, 0, 0, alpha))
    shade.putalpha(im.getchannel("A").point(lambda a: a * alpha // 255))
    layer = Image.new("RGBA", out.size, (0, 0, 0, 0))
    layer.alpha_composite(shade, (m, m + dy))
    out.alpha_composite(layer.filter(ImageFilter.GaussianBlur(blur)))
    out.alpha_composite(im, (m, m))
    return out


def fit(im, width):
    h = int(im.height * width / im.width)
    return im.resize((width, h), Image.LANCZOS)


def save(im, path):
    im.save(path, "WEBP", quality=86, method=6)
    print("wrote", path, os.path.getsize(path) // 1024, "KB")


def main():
    raw, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)

    def load(name):
        p = os.path.join(raw, name + ".png")
        return Image.open(p) if os.path.exists(p) else None

    macs = {s: load("mac-" + s) for s in ("library", "develop", "palette", "culling")}
    phones = {s: load("iphone-" + s) for s in ("library", "develop", "culling")}

    for s, im in macs.items():
        if im is not None:
            mac = macbook(im)
            save(fit(shadowed(mac, mac.width // 120, mac.width // 200, 90), 1600), os.path.join(out, f"mac-{s}.webp"))

    framed = [iphone(im) for im in phones.values() if im is not None]
    framed = [shadowed(f, f.width // 40, f.width // 80, 90) for f in framed]
    if framed:
        gap = framed[0].width // 10
        row = Image.new("RGBA", (sum(f.width for f in framed) + gap * (len(framed) - 1), max(f.height for f in framed)), (0, 0, 0, 0))
        x = 0
        for f in framed:
            row.alpha_composite(f, (x, 0))
            x += f.width + gap
        save(fit(row, 1600), os.path.join(out, "iphone.webp"))

    # The hero: Develop on the Mac, with the iPhone's editor in front of it.
    if macs["develop"] is not None and phones["develop"] is not None:
        mac = fit(macbook(macs["develop"]), 2400)
        phone = iphone(phones["develop"])
        phone = fit(phone, int(mac.height * 0.78 * phone.width / phone.height))
        # The phone overhangs the Mac's right edge by a third of its width. Its shadow is
        # darker than the Mac's, so it reads as in front.
        mac = shadowed(mac, mac.width // 120, mac.width // 200, 90)
        phone = shadowed(phone, phone.width // 25, phone.width // 50, 150)
        hero = Image.new("RGBA", (mac.width + phone.width // 3, mac.height + phone.height // 20), (0, 0, 0, 0))
        hero.alpha_composite(mac, (0, 0))
        hero.alpha_composite(phone, (hero.width - phone.width, hero.height - phone.height))
        save(fit(hero.crop(hero.getbbox()), 1600), os.path.join(out, "hero.webp"))


if __name__ == "__main__":
    main()
