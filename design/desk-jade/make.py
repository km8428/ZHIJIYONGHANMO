"""Makes the jades of the desk and the tray from photographs of jade in a museum.

    python design/desk-jade/make.py <folder of downloaded photographs>

See README.md for where they come from. Each photograph is of a small carved thing in a studio's
light. The light is taken out of the part of it that shows the stone plainly; that is laid over
and over, each piece cut to the next along the line where the two differ least, until it fills a
square that meets itself at its edges; and it is coloured as the jade it is to be.
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parents[2] / "apps/ios/Hanmo/Assets.xcassets/DeskSurfaces"
SIZE = 2048
# How wide one tile lies in the app, in points, and the corner of it a swatch shows, drawn at a
# scale of its own so that a swatch has some of the figure in it (`DeskMaterial.pictureTile`).
TILE = 900
SWATCH = (136, 102)
SWATCH_SHOWS = 2.4

# The stone in each photograph: file, where (left, top, width, height), the outline of what may be
# used of it (in the crop's pixels; None for all), how many pieces to a side of the square, how
# far neighbours lie over each other, whether a piece may be turned any way, how broad the light
# taken out is.
SOURCES = {
    "bottle": ("1947.534.a.jpg", (980, 1210, 1270, 1290), None, 5, 190, True, 420),
    "bowl": ("1947.537.2.jpg", (910, 1190, 1560, 640), [(30, 0), (1530, 0), (1400, 640), (180, 640)], 6, 170, True, 300),
    "spinach": ("1989.324.1.jpg", (760, 900, 1760, 680), None, 6, 180, False, 380),
}


def blur(a, s, mode="reflect"):
    """Gaussian. "wrap" runs over the edges, for what tiles."""
    pad = 0 if mode == "wrap" else int(3 * s) + 1
    h, w = a.shape[:2]
    b = np.pad(a, ((pad, pad), (pad, pad)) + ((0, 0),) * (a.ndim - 2), "reflect") if pad else a
    fy, fx = np.fft.fftfreq(b.shape[0])[:, None], np.fft.rfftfreq(b.shape[1])[None]
    soft = np.exp(-2 * np.pi ** 2 * s * s * (fx ** 2 + fy ** 2)).reshape(fy.shape[0], fx.shape[1], *(1,) * (a.ndim - 2))
    b = np.fft.irfft2(np.fft.rfft2(b, axes=(0, 1)) * soft, b.shape[:2], axes=(0, 1))
    return b[pad:pad + h, pad:pad + w].astype(np.float32)


def unlit(name, folder):
    """The stone with the studio's light taken out, and where it may be used."""
    file, (x, y, w, h), outline, *_, wide = SOURCES[name]
    a = np.asarray(Image.open(Path(folder) / file).convert("RGB").crop((x, y, x + w, y + h)), np.float32) / 255
    mask = Image.new("L", (w, h), 0 if outline else 255)
    if outline:
        ImageDraw.Draw(mask).polygon(outline, fill=255)
    mask = np.asarray(mask, np.float32) / 255
    grey = a @ np.array([0.3, 0.59, 0.11], np.float32)
    inside = np.maximum(blur(mask, wide), 1e-3)
    light = blur(grey * mask, wide) / inside
    level = (grey * mask).sum() / mask.sum()
    return np.clip(a * (level / np.maximum(light, 0.02))[..., None], 0, 1.2), mask > 0.5


def cut(err):
    """From top to bottom of `err`, the line of least error: 1 on its right, 0 on its left."""
    h, w = err.shape
    cost = err.copy()
    for i in range(1, h):
        up = cost[i - 1]
        cost[i] += np.minimum(up, np.minimum(np.r_[np.inf, up[:-1]], np.r_[up[1:], np.inf]))
    at = int(cost[-1].argmin())
    keep = np.zeros((h, w), np.float32)
    for i in range(h - 1, -1, -1):
        keep[i, at:] = 1
        if i:
            lo = max(at - 1, 0)
            at = lo + int(cost[i - 1, lo:at + 2].argmin())
    return keep


def quilt(name, folder, seed=5):
    rng = np.random.default_rng(seed)
    _, _, _, n, over, turn, _ = SOURCES[name]
    a, ok = unlit(name, folder)
    ways = [(a, ok), (a[::-1, ::-1], ok[::-1, ::-1])]
    if turn:
        # Never mirrored: two mirrored pieces side by side are seen at once.
        ways += [(np.rot90(w), np.rot90(o)) for w, o in ways]
    step = SIZE // n + 1
    block = step + over
    f = 6                               # candidates are compared this much smaller
    small = lambda p: p[:p.shape[0] // f * f, :p.shape[1] // f * f].reshape(p.shape[0] // f, f, p.shape[1] // f, f, -1).mean((1, 3))
    tiny = [small(w) for w, _ in ways]
    # Fine and broad apart: what is broad goes over from piece to piece gradually, what is fine
    # along the cut.
    fine, broad = np.zeros((SIZE, SIZE, 3), np.float32), np.zeros((SIZE, SIZE, 3), np.float32)
    lows = [blur(w, 24) for w, _ in ways]
    laid = np.zeros((SIZE, SIZE), bool)
    used = []
    for j in range(n):
        for i in range(n):
            y0, x0 = j * SIZE // n, i * SIZE // n
            iy, ix = np.arange(y0, y0 + block) % SIZE, np.arange(x0, x0 + block) % SIZE
            sel = np.ix_(iy, ix)
            there, old = laid[sel], (fine + broad)[sel]
            t_there, t_old = small(there[..., None].astype(np.float32))[..., 0] > 0.99, small(old)
            best = []
            b = t_old.shape[0]
            for _ in range(2600):
                k = int(rng.integers(len(ways)))
                H, W = tiny[k].shape[:2]
                v, u = int(rng.integers(max(H - b, 1))), int(rng.integers(max(W - b, 1)))
                Y, X = v * f, u * f
                o = ways[k][1]
                if not (o[Y, X] and o[Y + block - 1, X] and o[Y, X + block - 1] and o[Y + block - 1, X + block - 1]):
                    continue
                e = float(((tiny[k][v:v + b, u:u + b] - t_old)[t_there] ** 2).mean()) if t_there.any() else 1e-3
                # Where the same bit of stone has been laid already it would show as the same.
                c = np.array(((v + b / 2) / H, (u + b / 2) / W))
                c = [c, 1 - c, np.array((c[1], 1 - c[0])), np.array((1 - c[1], c[0]))][k]
                near = sum(np.exp(-((c - d) ** 2).sum() / 0.02) for d in used)
                best.append((e * (1 + 0.6 * near), k, Y, X, c))
            _, k, Y, X, c = min(best, key=lambda q: q[0])
            used.append(c)
            new, low = ways[k][0][Y:Y + block, X:X + block], lows[k][Y:Y + block, X:X + block]
            err = ((new - old) ** 2).sum(2)
            keep, soft = np.ones((block, block), np.float32), np.ones((block, block), np.float32)
            ramp = np.linspace(0, 1, over, dtype=np.float32)
            ramp = ramp * ramp * (3 - 2 * ramp)
            mid = block // 2
            def side(err, there):
                """For the left edge of what it is given."""
                m, s = np.ones(err.shape, np.float32), np.ones(err.shape, np.float32)
                if there[mid, over // 2]:
                    m[:, :over], s[:, :over] = cut(err[:, :over]), ramp
                return m, s
            # The left edge, the top, the right and the bottom, each turned to lie on the left.
            for turned in (lambda q: q, lambda q: q.T, lambda q: q[:, ::-1], lambda q: q[::-1, ::-1].T):
                m, s = side(turned(err), turned(there))
                keep *= turned(m)
                soft *= turned(s)
            keep = np.where(there, blur(keep, 2.5), 1)[..., None]
            soft = np.where(there, soft, 1)[..., None]
            fine[sel] = fine[sel] * (1 - keep) + (new - low) * keep
            broad[sel] = broad[sel] * (1 - soft) + low * soft
            laid[sel] = True
    return fine + broad


def levels(v, lo, hi):
    a, b = np.percentile(v, (lo, hi))
    return ((v - a) / (b - a)).clip(0, 1)


def ramp(u, *stops):
    """`u` through colours, evenly apart."""
    c = np.array(stops, np.float32)
    x = np.clip(u, 0, 1) * (len(c) - 1)
    i = np.minimum(x.astype(int), len(c) - 2)
    t = (x - i)[..., None]
    return c[i] * (1 - t) + c[i + 1] * t


def finish(a, grain, deep=0.42, crystal=0.6):
    """What is seen of jade lies within it: all but its fine crystal is a little out of focus, and
    light that has gone round through the stone fills its darks. `deep` is how much of that."""
    a = a * (1 - deep) + deep * (0.55 * blur(a, 5, "wrap") + 0.45 * blur(a, 22, "wrap"))
    g = grain - blur(grain, 4, "wrap")
    return np.clip(a * (1 + crystal * g / grain.mean())[..., None], 0, 1)


def jades(q):
    """Every jade, from the three stones quilted."""
    grey = {k: v @ np.array([0.3, 0.59, 0.11], np.float32) for k, v in q.items()}
    out = {}
    # 翡翠: how green a point is runs from the icy ground to the deepest patches.
    b = q["bottle"]
    green = levels(-(b[..., 0] - 0.45 * b[..., 1]), 0.5, 99.9)
    green = 0.75 * green + 0.25 * levels(blur(green, 60, "wrap"), 1, 99)
    # Its own colours for the most part, which are never two alike; the camera had them glaring.
    own = b * (0.62 / b[..., 1].mean())
    own = own + (own @ np.array([0.3, 0.59, 0.11], np.float32))[..., None] * 0.22 - own * 0.22
    out["feicui"] = finish(0.55 * own * np.array((1.12, 1.06, .98), np.float32) + 0.45 * ramp(green, (.780, .880, .815), (.620, .800, .695), (.420, .690, .535), (.230, .545, .380), (.110, .400, .250)), grey["bottle"])
    # 墨玉: ink that has run into dark grey stone.
    run = 0.55 * green + 0.45 * levels(blur(green, 26, "wrap"), 1, 99)
    out["ink"] = finish(ramp(run, (.290, .312, .298), (.205, .224, .213), (.125, .140, .133), (.066, .076, .072), (.036, .043, .041)), grey["bottle"])
    # The white bowl: how green it is, and how clouded.
    w = q["bowl"]
    vein = levels(w[..., 1] - w[..., 0], 40, 99.95) ** 1.2
    cloud = 0.45 * levels(blur(grey["bowl"], 3, "wrap"), 1, 99) + 0.55 * levels(blur(grey["bowl"], 45, "wrap"), 1, 99)
    tint = lambda much, *c: 1 - much * vein[..., None] * np.array(c, np.float32)
    out["celadon"] = finish(ramp(cloud, (.535, .630, .565), (.665, .745, .685), (.800, .850, .800)) * tint(.62, 1, .60, .78), grey["bowl"])
    out["violet"] = finish(ramp(cloud, (.590, .510, .670), (.720, .650, .785), (.850, .805, .890)) * tint(.60, 1, .55, .85), grey["bowl"])
    # 羊脂白玉: warm and even, its veins a breath of honey.
    out["mutton"] = finish(ramp(cloud, (.765, .755, .690), (.855, .848, .795), (.925, .920, .885)) * tint(.11, .25, .60, 1.4), grey["bowl"], 0.5)
    # The spinach bowl: how brown, and how dark.
    s = q["spinach"]
    dark = levels(blur(grey["spinach"], 2, "wrap"), 0.3, 99.7)
    broad = levels(blur(grey["spinach"], 30, "wrap"), 1, 99)
    brown = levels(blur(s[..., 0], 2, "wrap") / np.maximum(blur(s[..., 1], 2, "wrap"), .02), 45, 99.5)
    out["spinach"] = finish(ramp(0.6 * dark + 0.4 * broad, (.020, .052, .038), (.060, .150, .100), (.115, .260, .170), (.190, .370, .245), (.300, .490, .335)), grey["spinach"], 0.45, 0.3)
    ground = ramp(0.35 * dark + 0.65 * broad, (.660, .570, .430), (.790, .735, .615), (.855, .825, .735), (.895, .875, .805))
    # The sugar has soaked in from the cracks: brown along them, and honey for some way round.
    # (Where the bowl is black there is no saying how brown it is: that is taken for the deepest.)
    brown = np.maximum(blur(brown, 3, "wrap"), 1 - (dark * 3.2).clip(0, 1))
    soaked = (0.30 * brown + 0.75 * levels(blur(brown, 22, "wrap"), 20, 99.8)).clip(0, 1)[..., None]
    out["sugar"] = finish(ground * (1 - soaked) + soaked * ramp(1 - soaked[..., 0], (.460, .225, .105), (.640, .375, .190), (.770, .540, .310), (.860, .700, .480)), grey["spinach"], 0.45, 0.22)
    # 岫玉: yellow green, waxy, with white floss.
    floss = levels(blur(grey["bowl"], 2, "wrap") - blur(grey["bowl"], 30, "wrap"), 50, 99.8) ** 1.3
    x = ramp(cloud, (.440, .545, .285), (.590, .680, .405), (.735, .795, .545)) * tint(.45, .85, .55, 1)
    out["xiuyu"] = finish(x + floss[..., None] * 0.30 * (1 - x), grey["bowl"], 0.45)
    return out


def picture(a):
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def write(im, name, quality):
    dest = OUT / f"{name}.imageset"
    dest.mkdir(parents=True, exist_ok=True)
    im.save(dest / f"{name}.jpg", quality=quality, optimize=True)
    (dest / "Contents.json").write_text(json.dumps({
        "images": [{"filename": f"{name}.jpg", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")


def main(folder, only=None):
    """`only`: a folder to write the stones to for a look, leaving the catalog as it is."""
    with ProcessPoolExecutor(3) as pool:
        cache = Path(only or ".") / "quilts.npz"
        if only and cache.exists():
            done = dict(np.load(cache))
        else:
            done = dict(zip(SOURCES, pool.map(quilt, SOURCES, [folder] * len(SOURCES))))
        if only:
            np.savez(cache, **done)
    for name, a in jades(done).items():
        im = picture(a)
        if only:
            im.save(Path(only) / f"tex-{name}.png")
            continue
        write(im, f"Jade-{name}", 86)
        w, h = (round(v * SIZE / TILE * SWATCH_SHOWS) for v in SWATCH)
        write(im.crop((300, 300, 300 + w, 300 + h)).resize((SWATCH[0] * 3, SWATCH[1] * 3), Image.LANCZOS), f"Jade-{name}-swatch", 88)
        print(name, "mean", [round(float(v), 3) for v in a.reshape(-1, 3).mean(0)])


if __name__ == "__main__":
    main(*sys.argv[1:])
