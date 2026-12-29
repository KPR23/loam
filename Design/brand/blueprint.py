#!/usr/bin/env python3
"""Draws the blueprint backgrounds of the Loam Dev and Loam RC icons.

Run from the repository root: python3 Design/brand/blueprint.py
"""

import math
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZE = 1024
SCALE = 3
RESOURCES = Path("Loam/Resources")

# Left edge, right edge, glow, bottom fade and line color of each appearance.
PALETTES = {
    "AppIcon-Dev": {
        "blueprint.png": ((13, 27, 112), (58, 104, 206), (150, 190, 245), (5, 9, 36), (222, 234, 255)),
        "blueprint-dark.png": ((8, 14, 58), (30, 54, 120), (80, 118, 190), (2, 3, 12), (222, 234, 255)),
    },
    "AppIcon-RC": {
        "blueprint.png": ((226, 70, 28), (255, 128, 62), (255, 200, 150), (120, 30, 8), (255, 244, 232)),
        "blueprint-dark.png": ((110, 32, 10), (184, 70, 26), (240, 140, 84), (30, 8, 2), (255, 236, 220)),
    },
}


def ramp(size, horizontal, stops):
    """A grayscale gradient through (position, value) stops."""
    line = Image.new("L", (size, 1))
    for i in range(size):
        t = i / (size - 1)
        for (p0, v0), (p1, v1) in zip(stops, stops[1:]):
            if p0 <= t <= p1:
                line.putpixel((i, 0), round(v0 + (v1 - v0) * (t - p0) / (p1 - p0)))
                break
    square = line.resize((size, size))
    return square if horizontal else square.transpose(Image.Transpose.ROTATE_270)


def glow(center, radius, strength):
    mask = Image.new("L", (SIZE, SIZE), 0)
    x, y = center
    ImageDraw.Draw(mask).ellipse(
        (x - radius, y - radius, x + radius, y + radius), fill=strength
    )
    return mask.filter(ImageFilter.GaussianBlur(radius * 0.6))


def linework():
    """White lines as an alpha mask, supersampled so thin strokes stay clean."""
    mask = Image.new("L", (SIZE * SCALE, SIZE * SCALE), 0)
    draw = ImageDraw.Draw(mask)

    def line(x0, y0, x1, y1, width, alpha):
        draw.line(
            (x0 * SCALE, y0 * SCALE, x1 * SCALE, y1 * SCALE),
            fill=alpha,
            width=round(width * SCALE),
        )

    def plus(x, y, arm, alpha, diagonal=False):
        if diagonal:
            line(x - arm, y - arm, x + arm, y + arm, 4, alpha)
            line(x - arm, y + arm, x + arm, y - arm, 4, alpha)
        else:
            line(x - arm, y, x + arm, y, 4, alpha)
            line(x, y - arm, x, y + arm, 4, alpha)

    def dashed(x0, y0, x1, y1, dash, gap, width, alpha):
        length = math.hypot(x1 - x0, y1 - y0)
        ux, uy = (x1 - x0) / length, (y1 - y0) / length
        at = 0
        while at < length:
            end = min(at + dash, length)
            line(x0 + ux * at, y0 + uy * at, x0 + ux * end, y0 + uy * end, width, alpha)
            at += dash + gap

    for p in range(0, SIZE + 1, 32):
        major = p % 128 == 0
        line(p, 0, p, SIZE, 3 if major else 2, 48 if major else 22)
        line(0, p, SIZE, p, 3 if major else 2, 48 if major else 22)

    # Ruler along the top edge.
    for x in range(0, SIZE, 16):
        line(x, 0, x, 44 if x % 64 == 0 else 26, 4, 120)

    # Construction circle under the arc.
    cx, cy, r = 512, 624, 96
    box = tuple(v * SCALE for v in (cx - r, cy - r, cx + r, cy + r))
    for start in range(0, 360, 20):
        draw.arc(box, start, start + 12, fill=135, width=4 * SCALE)
    plus(cx, cy, 34, 160)

    # Dimension lines: the width of the mark, and its height.
    dashed(143, 788, 881, 788, 28, 16, 4, 135)
    for x in (143, 881):
        line(x, 762, x, 814, 4, 160)
    dashed(948, 207, 948, 673, 28, 16, 4, 135)
    for y in (207, 673):
        line(922, y, 974, y, 4, 160)

    plus(136, 140, 22, 150)
    plus(888, 124, 22, 150)
    plus(254, 884, 22, 130)
    plus(800, 880, 16, 110, diagonal=True)

    return mask.resize((SIZE, SIZE), Image.Resampling.LANCZOS)


def render(left, right, light, shade, ink):
    image = Image.composite(
        Image.new("RGB", (SIZE, SIZE), right),
        Image.new("RGB", (SIZE, SIZE), left),
        ramp(SIZE, True, [(0, 0), (0.1, 0), (0.85, 255), (1, 225)]),
    )
    image = Image.composite(
        Image.new("RGB", (SIZE, SIZE), light), image, glow((730, 90), 300, 230)
    )

    fade = ramp(SIZE, False, [(0, 0), (0.55, 0), (0.8, 110), (1, 245)])
    lines = ImageChops.multiply(linework(), ImageChops.invert(fade).point(lambda v: 70 + v * 185 // 255))
    image = Image.composite(Image.new("RGB", (SIZE, SIZE), shade), image, fade)
    return Image.composite(Image.new("RGB", (SIZE, SIZE), ink), image, lines)


if __name__ == "__main__":
    for icon, appearances in PALETTES.items():
        for name, palette in appearances.items():
            output = RESOURCES / f"{icon}.icon" / "Assets" / name
            render(*palette).save(output, optimize=True)
            print(output)
