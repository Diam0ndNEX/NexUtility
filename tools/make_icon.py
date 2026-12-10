#!/usr/bin/env python3
"""Draws the NexUtility app icon (any/dark/tinted) and preview PNGs. Run: python3 tools/make_icon.py
Four tool tiles (code, document, media, network) on a deep navy gradient: one app, many utilities."""
import os
from PIL import Image, ImageDraw, ImageFilter

S = 1024
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONSET = os.path.join(ROOT, "App", "Assets.xcassets", "AppIcon.appiconset")
PREVIEW = os.path.join(ROOT, "App", "Assets.xcassets", "AppIconPreview.imageset")

TILES = [  # (top-left colour, bottom-right colour)
    ((34, 211, 238), (14, 116, 233)),   # cyan: code
    ((167, 139, 250), (109, 40, 217)),  # violet: documents
    ((244, 114, 182), (190, 24, 93)),   # pink: media
    ((251, 191, 36), (234, 88, 12)),    # amber: network
]


def gradient(size, c1, c2):
    w, h = size
    img = Image.new("RGB", size)
    px = img.load()
    for y in range(h):
        for x in range(w):
            t = (x + y) / (w + h - 2)
            px[x, y] = tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3))
    return img


def background():
    bg = gradient((S, S), (12, 16, 34), (30, 20, 70))
    glow = Image.new("L", (S, S), 0)
    ImageDraw.Draw(glow).ellipse((150, 120, 870, 840), fill=120)
    glow = glow.filter(ImageFilter.GaussianBlur(160))
    tint = Image.new("RGB", (S, S), (60, 80, 180))
    return Image.composite(tint, bg, glow).convert("RGBA")


def glyph(draw, kind, box, ink):
    x0, y0, x1, y1 = box
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    u = (x1 - x0) / 10
    w = int(u * 0.95)
    if kind == 0:  # </>
        draw.line([(cx - 1.2 * u, cy - 2 * u), (cx - 3 * u, cy), (cx - 1.2 * u, cy + 2 * u)], fill=ink, width=w, joint="curve")
        draw.line([(cx + 1.2 * u, cy - 2 * u), (cx + 3 * u, cy), (cx + 1.2 * u, cy + 2 * u)], fill=ink, width=w, joint="curve")
        draw.line([(cx + 0.6 * u, cy - 2.4 * u), (cx - 0.6 * u, cy + 2.4 * u)], fill=ink, width=w)
    elif kind == 1:  # document lines
        for i, frac in enumerate((1.0, 1.0, 0.62)):
            y = cy - 1.8 * u + i * 1.8 * u
            draw.line([(cx - 2.6 * u, y), (cx - 2.6 * u + 5.2 * u * frac, y)], fill=ink, width=w)
    elif kind == 2:  # play
        draw.polygon([(cx - 1.6 * u, cy - 2.4 * u), (cx - 1.6 * u, cy + 2.4 * u), (cx + 2.4 * u, cy)], fill=ink)
    else:  # wifi arcs
        for r in (3.0, 1.9):
            bb = (cx - r * u, cy + 1.4 * u - r * u, cx + r * u, cy + 1.4 * u + r * u)
            draw.arc(bb, 225, 315, fill=ink, width=w)
        d = 0.75 * u
        draw.ellipse((cx - d, cy + 1.4 * u - d, cx + d, cy + 1.4 * u + d), fill=ink)


def tiles(mode):
    """mode: color | tinted"""
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    size, gap = 318, 52
    start = (S - (2 * size + gap)) // 2
    for i, (c1, c2) in enumerate(TILES):
        x = start + (i % 2) * (size + gap)
        y = start + (i // 2) * (size + gap)
        box = (x, y, x + size, y + size)
        mask = Image.new("L", (S, S), 0)
        ImageDraw.Draw(mask).rounded_rectangle(box, radius=86, fill=255)
        if mode == "tinted":
            shade = 255 - i * 28
            fill = gradient((S, S), (shade, shade, shade), (shade - 60, shade - 60, shade - 60)).convert("RGBA")
        else:
            fill = gradient((S, S), c1, c2).convert("RGBA")
        layer.paste(fill, (0, 0), mask)
        ImageDraw.Draw(shadow).rounded_rectangle((x, y + 18, x + size, y + size + 18), radius=86, fill=(0, 0, 0, 140))
        ink = (20, 20, 28, 255) if mode == "tinted" else (255, 255, 255, 255)
        glyph(ImageDraw.Draw(layer), i, box, ink)
    shadow = shadow.filter(ImageFilter.GaussianBlur(22))
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.alpha_composite(shadow)
    out.alpha_composite(layer)
    return out


def main():
    os.makedirs(ICONSET, exist_ok=True)
    os.makedirs(PREVIEW, exist_ok=True)
    icon = background()
    icon.alpha_composite(tiles("color"))
    icon.convert("RGB").save(os.path.join(ICONSET, "AppIcon.png"))
    dark = tiles("color")  # transparent background: iOS draws its dark backdrop
    dark.save(os.path.join(ICONSET, "AppIcon-Dark.png"))
    tinted = Image.new("RGBA", (S, S), (0, 0, 0, 255))
    tinted.alpha_composite(tiles("tinted"))
    tinted.convert("L").save(os.path.join(ICONSET, "AppIcon-Tinted.png"))
    icon.convert("RGB").resize((256, 256), Image.LANCZOS).save(os.path.join(PREVIEW, "AppIconPreview.png"))
    icon.convert("RGB").resize((512, 512), Image.LANCZOS).save(os.path.join(ROOT, "docs", "icon.png"))
    print("icons written")


if __name__ == "__main__":
    main()
