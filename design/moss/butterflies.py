"""Draw the butterflies that come to the moss (特效：青苔 · 蝴蝶). See README.md.

One picture, `ButterflyAtlas`, four tiles across: the right wings of three kinds as they lie
spread, their hinge on the tile's left, and the body they share. The app mirrors the wings and
beats them.
"""

import os
from pathlib import Path

import bpy
import numpy as np

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/ButterflyAtlas.imageset"
TILE, OVER = 256, 3
N = TILE * OVER
# What a tile covers, in wing lengths: x from the hinge out, y up towards the head.
X0, Y0, SPAN = -0.04, -0.52, 1.08

ys, xs = np.mgrid[0:N, 0:N]
X = X0 + (xs + 0.5) / N * SPAN
Y = Y0 + (ys + 0.5) / N * SPAN

FORE = [(0, 0.10), (0.18, 0.25), (0.42, 0.41), (0.68, 0.50), (0.88, 0.50), (0.955, 0.42), (0.91, 0.27), (0.82, 0.12), (0.71, 0.0), (0.4, -0.03), (0, -0.02)]
HIND = [(0, 0.03), (0.3, 0.06), (0.58, 0.04), (0.74, -0.06), (0.765, -0.2), (0.68, -0.34), (0.52, -0.43), (0.34, -0.42), (0.18, -0.3), (0.06, -0.16), (0, -0.09)]


def smooth(points, steps=14):
    """A closed curve through `points`, with corners only at the hinge."""
    p = np.array([points[0], *points, points[-1]], dtype=float)
    out = []
    for i in range(1, len(p) - 2):
        a, b, c, d = p[i - 1:i + 3]
        for t in np.linspace(0, 1, steps, endpoint=False):
            out.append(0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t ** 3))
    return np.array(out + [p[-1]])


def near(ax, ay, bx, by):
    """How far each pixel is from the stretch a–b."""
    dx, dy = bx - ax, by - ay
    t = np.clip(((X - ax) * dx + (Y - ay) * dy) / (dx * dx + dy * dy + 1e-9), 0, 1)
    return np.hypot(X - ax - dx * t, Y - ay - dy * t)


def signed(outline):
    """Distance to the outline, positive inside."""
    inside, far = np.zeros_like(X, dtype=bool), np.full_like(X, 9.0)
    for (ax, ay), (bx, by) in zip(outline, np.roll(outline, -1, axis=0)):
        far = np.minimum(far, near(ax, ay, bx, by))
        cross = (ay > Y) != (by > Y)
        inside ^= cross & (X < (bx - ax) * (Y - ay) / (by - ay + 1e-12) + ax)
    return np.where(inside, far, -far)


def step(a, b, v):
    t = np.clip((v - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


rng = np.random.default_rng(4)
# Scales: fine rows, seen as no more than a grain.
GRAIN = np.repeat(np.repeat(rng.random((TILE, TILE)), OVER, 0), OVER, 1)
SHAPES = {"fore": signed(smooth(FORE)), "hind": signed(smooth(HIND))}
VEINS = {"fore": ((0.02, 0.05), [(0.80, 0.50), (0.93, 0.44), (0.92, 0.32), (0.87, 0.2), (0.79, 0.09), (0.68, 0.01)]),
         "hind": ((0.02, 0.0), [(0.68, 0.0), (0.76, -0.13), (0.73, -0.27), (0.6, -0.39), (0.43, -0.43), (0.24, -0.34)])}


def wings(root, field, margin, vein, edge, tip, spots):
    """`root`, `field`: colours at the hinge and out on the wing; `margin` its rim, `edge` wide;
    `tip` is how dark the corner of the fore wing is."""
    rgb, alpha = np.zeros((N, N, 3)), np.zeros((N, N))
    for part in ("hind", "fore"):
        d = SHAPES[part]
        out = np.hypot(X, Y)
        c = np.array(root) + (np.array(field) - np.array(root)) * step(0.02, 0.42, out)[..., None]
        (ox, oy), ends = VEINS[part]
        lines = np.zeros_like(X)
        for ex, ey in ends:
            # A vein bows a little on its way out.
            mx, my = (ox + ex) / 2 + 0.03 * (ey - oy), (oy + ey) / 2 + 0.05 * (ex - ox)
            v = np.minimum(near(ox, oy, mx, my), near(mx, my, ex, ey))
            lines = np.maximum(lines, 1 - step(0.002, 0.009, v))
        c = c + (np.array(vein) - c) * (0.55 * lines)[..., None]
        rim = 1 - step(edge * 0.4, edge, d + 0.006 * np.sin(out * 34 + X * 15))
        rim *= step(0.5, 0.85, out)
        c = c + (np.array(margin) - c) * rim[..., None]
        if part == "fore":
            corner = tip * step(0.70, 0.90, X + 0.55 * (Y - 0.3))
            c = c + (np.array(margin) - c) * corner[..., None]
        for where, x, y, r in spots:
            if where == part:
                c = c + (np.array(margin) - c) * (0.9 * (1 - step(r * 0.7, r, np.hypot(X - x, Y - y))))[..., None]
        c = c * (0.93 + 0.1 * GRAIN)[..., None]
        if part == "fore":
            # The hind wing goes under it, in its shade.
            rgb *= (1 - 0.28 * step(-0.05, 0.0, d))[..., None]
        a = step(-0.004, 0.004, d)
        rgb = rgb * (1 - a)[..., None] + c * a[..., None]
        alpha = alpha * (1 - a) + a
    return np.dstack([rgb, alpha])


def body():
    """From above, in the middle of its tile: head, thorax, abdomen, and two clubbed feelers."""
    x, rgb, alpha = X - X0 - SPAN / 2, np.zeros((N, N, 3)), np.zeros((N, N))
    global_x = x
    def lay(d, colour, soft=0.004):
        nonlocal rgb, alpha
        a = 1 - step(-soft, soft, d)
        rgb, alpha = rgb * (1 - a)[..., None] + colour * a[..., None], alpha * (1 - a) + a
    for s in (-1, 1):
        px, py = 0.012 * s, 0.2
        for t in np.linspace(0.1, 1, 10):
            qx, qy = s * (0.012 + 0.15 * t ** 1.3), 0.2 + 0.25 * t
            dx, dy = qx - px, qy - py
            k = np.clip(((global_x - px) * dx + (Y - py) * dy) / (dx * dx + dy * dy), 0, 1)
            lay(np.hypot(global_x - px - dx * k, Y - py - dy * k) - 0.0055, np.array([0.16, 0.13, 0.11]) * np.ones_like(rgb))
            px, py = qx, qy
        lay(np.hypot(global_x - px, Y - py) - 0.014, np.array([0.2, 0.15, 0.1]) * np.ones_like(rgb))
    for cy, rx, ry in ((-0.17, 0.033, 0.2), (0.06, 0.05, 0.1), (0.18, 0.036, 0.036)):
        d = (np.hypot(global_x / rx, (Y - cy) / ry) - 1) * rx
        light = np.clip(0.72 - 0.4 * global_x / rx * 0.8 + 0.25 * GRAIN, 0.3, 1.2)
        bands = 1 - 0.18 * (np.sin(Y * 150) > 0.4) * (cy < 0)
        lay(d, np.array([0.33, 0.29, 0.25]) * (light * bands)[..., None], 0.006)
    return np.dstack([rgb, alpha])


tiles = [
    # 粉蝶: white, its corners grey.
    wings((0.80, 0.84, 0.76), (0.985, 0.985, 0.95), (0.27, 0.27, 0.29), (0.66, 0.69, 0.62), 0.016, 0.9, [("fore", 0.58, 0.2, 0.036), ("fore", 0.55, 0.075, 0.03), ("hind", 0.55, -0.02, 0.026)]),
    # 黄粉蝶: butter yellow, dark at the rim.
    wings((0.95, 0.78, 0.2), (1.0, 0.89, 0.35), (0.27, 0.19, 0.12), (0.86, 0.68, 0.16), 0.034, 1.0, [("fore", 0.5, 0.26, 0.02)]),
    # 灰蝶: the blue of the sky.
    wings((0.36, 0.52, 0.83), (0.52, 0.71, 0.97), (0.17, 0.2, 0.32), (0.32, 0.46, 0.77), 0.042, 0.55, [("hind", 0.62, -0.27, 0.02), ("hind", 0.68, -0.17, 0.018), ("hind", 0.49, -0.35, 0.018)]),
    body(),
]
atlas = np.zeros((TILE, TILE * 4, 4), dtype=np.float32)
for i, t in enumerate(tiles):
    t[..., :3] *= t[..., 3:]
    t = t.reshape(TILE, OVER, TILE, OVER, 4).mean(axis=(1, 3))
    t[..., :3] /= np.maximum(t[..., 3:], 1e-4)
    # A little softer, to go with the green of the moss.
    grey = t[..., :3] @ np.array([0.3, 0.59, 0.11], dtype=np.float32)
    t[..., :3] = grey[..., None] + (t[..., :3] - grey[..., None]) * 0.9
    atlas[:, i * TILE:(i + 1) * TILE] = t
out = bpy.data.images.new("ButterflyAtlas", TILE * 4, TILE, alpha=True)
out.colorspace_settings.name = "Non-Color"
out.alpha_mode = "STRAIGHT"
out.pixels.foreach_set(np.clip(atlas, 0, 1).ravel())
folder = Path(os.environ["OUT"]) if os.environ.get("OUT") else CATALOG
folder.mkdir(parents=True, exist_ok=True)
out.filepath_raw = str(folder / "ButterflyAtlas.png")
out.file_format = "PNG"
out.save()
if folder == CATALOG:
    (folder / "Contents.json").write_text(
        '{\n  "images": [\n    {\n      "filename": "ButterflyAtlas.png",\n      "idiom": "universal"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n')
