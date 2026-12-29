"""Makes the desk's pictures from photographs of the real thing.

    python design/desk-surfaces/make.py <folder of downloaded textures>
    python design/desk-surfaces/make.py --swatches      (only the swatches, from what is there)

Each source is a tileable photograph (see README.md for where they come from). It is scaled
down, graded to the finish the desk has in the app, and written into the app's asset catalog,
where `WoodSurface` and `FeltFill` tile it.
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

OUT = Path(__file__).resolve().parents[2] / "apps/ios/Hanmo/Assets.xcassets/DeskSurfaces"
SIZE = 2048

# The woods, coloured by their figure: the photographs are of raw veneer, pale and flat. One colour over all, however right, looks like stained paper: in
# a real board the dark grain, the ground and the pale grain are each of a hue of its own. name ->
# (source file, how many times it is laid over across the grain, for a finer figure than the
# photograph's; how much of the figure's contrast is kept; how strong its pores, streaks and shimmer
# are, which on a pale wood soon look like dirt; dark grain, ground, pale grain).
WOODS = {
    "walnut": ("black_walnut_veneer_02_diff_4k.jpg", 1, 0.72, 0.35, (0.075, 0.050, 0.040), (0.235, 0.155, 0.112), (0.420, 0.300, 0.215)),
    "purpleheart": ("sapele_veneer_02_diff_4k.jpg", 1, 0.62, 0.45, (0.105, 0.045, 0.060), (0.285, 0.130, 0.150), (0.450, 0.250, 0.235)),
    "wenge": ("natural_walnut_veneer_diff_4k.jpg", 2, 0.95, 0.45, (0.040, 0.028, 0.022), (0.195, 0.127, 0.090), (0.430, 0.305, 0.205)),
    "padauk": ("okoume_veneer_diff_4k.jpg", 1, 0.82, 0.45, (0.190, 0.050, 0.028), (0.420, 0.155, 0.075), (0.620, 0.300, 0.145)),
    "blackwood": ("walnut_veneer_02_diff_4k.jpg", 1, 0.88, 0.45, (0.030, 0.018, 0.020), (0.150, 0.082, 0.078), (0.330, 0.190, 0.155)),
    "maple": ("white_maple_veneer_diff_4k.jpg", 1, 0.22, 0.18, (0.660, 0.500, 0.330), (0.830, 0.700, 0.525), (0.915, 0.820, 0.670)),
    "rosewood": ("rosewood_veneer_02_diff_4k.jpg", 1, 0.85, 0.45, (0.070, 0.022, 0.022), (0.240, 0.088, 0.066), (0.420, 0.190, 0.125)),
    "elm": ("teak_veneer_diff_4k.jpg", 1, 0.85, 0.35, (0.190, 0.108, 0.060), (0.485, 0.325, 0.185), (0.640, 0.465, 0.285)),
    "ebony": ("smoke_speckled_veneer_diff_4k.jpg", 1, 0.7, 0.45, (0.042, 0.035, 0.032), (0.108, 0.088, 0.077), (0.260, 0.195, 0.150)),
    "bamboo": ("bamboo_veneer_diff_4k.jpg", 1, 0.60, 0.3, (0.260, 0.150, 0.065), (0.450, 0.295, 0.150), (0.610, 0.440, 0.255)),
}

# The felt is one picture for every colour: grey, and this light over all, for the app to
# multiply by the colour chosen (`FeltFill.light` is the same number). Its source is not a
# download but kept beside this script: a picture of pressed wool felt, generated (see README.md).
FELT = (Path(__file__).resolve().parent / "source/felt.png", 0.8)
# How far the felt's fibres stray from its colour, as a share of it.
FELT_FIBRES = 0.1

# Linen laid over the desk: one grey picture of the cloth, generated as the felt's is from a
# photograph of the real thing. It is a melange, pale yarns and dyed ones woven in at random, so
# the picture is not a light to multiply a colour by but which yarn is where: the app colours
# its darks as the dyed yarn and its lights as the pale one (`duotone`, Surfaces.metal). It comes
# out half way between over all, `LINEN[1]` how far it strays from that.
LINEN = (Path(__file__).resolve().parent / "source/linen.png", 0.19)

# The even speckle of a blasted surface: the roughness map of a powder-coated metal, with no
# brushing and no scratches. (The metals themselves are drawn by the app.)
METAL_SOURCE = "Metal027_2K-JPG_Roughness.jpg"

# The plain desks (white, grey, black) are painted: one grey picture for all of them, which the
# app multiplies by the desk's colour. It is that even speckle, faint: a plastered wall's
# pits and trowel marks made the desk look like rough paper. `MATTE[1]` is how far
# its grain strays from flat; its lightest is white, and `WoodSurface.matteLight` is what it
# comes to over all, which this prints.
MATTE = (METAL_SOURCE, 0.011, 1536)


def write(im, name, quality=90, subsampling=0):
    dest = OUT / f"{name}.imageset"
    dest.mkdir(parents=True, exist_ok=True)
    im.save(dest / f"{name}.jpg", quality=quality, subsampling=subsampling, optimize=True)
    (dest / "Contents.json").write_text(json.dumps({
        "images": [{"filename": f"{name}.jpg", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")


def blur(a, across, down):
    """Gaussian, and running over the edges, so that what tiles still does."""
    fy, fx = np.fft.fftfreq(a.shape[0])[:, None], np.fft.rfftfreq(a.shape[1])[None]
    soft = np.exp(-2 * np.pi ** 2 * ((fx * across) ** 2 + (fy * down) ** 2))
    return np.fft.irfft2(np.fft.rfft2(a) * soft, a.shape).astype(np.float32)


def wood(im, times, contrast, life, *colours):
    """A board with its grain along the picture, oiled and lit from the upper left."""
    grey = im.convert("L").resize((SIZE, SIZE // times), Image.LANCZOS)
    g = np.tile(np.asarray(grey, dtype=np.float32) / 255, (times, 1))

    def drift(seed, across, down):
        n = blur(np.random.default_rng(seed).standard_normal(g.shape), across, down)
        return n / n.std()

    # Where each point stands between the dark grain (0), the ground (0.5) and the pale (1).
    lo, mid, hi = np.percentile(g, (1, 50, 99))
    u = np.where(g < mid, 0.5 * (g - lo) / (mid - lo), 0.5 + 0.5 * (g - mid) / (hi - mid)).clip(0, 1)
    u = 0.5 + (u - 0.5) * contrast
    # A board is never of one colour from edge to edge: broad streaks along the grain.
    u = (u + life * (0.055 * drift(3, 420, 26) + 0.03 * drift(4, 160, 7))).clip(0, 1)[..., None]
    deep, ground, pale = (np.array(c, dtype=np.float32) for c in colours)
    a = np.where(u < 0.5, deep + (ground - deep) * u * 2, ground + (pale - ground) * (u * 2 - 1))
    # The pores are open: each has a lit lip and a shaded one.
    h = blur(g, 1.6, 0.8) - blur(g, 14, 5)
    slope = np.roll(h, -1, 0) - np.roll(h, 1, 0) + 0.5 * (np.roll(h, -1, 1) - np.roll(h, 1, 1))
    a = a * (1 - life * 0.06 * (slope / slope.std()).clip(-3, 3))[..., None]
    # The shimmer of the fibres as they rise and dip, which lies across the grain.
    a = a * (1 + life * 0.06 * drift(9, 60, 220))[..., None]
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def felt(im, light):
    """Felt is all one colour: what the eye sees of it is its fibres, matted every way, some
    lying in the light and some in each other's shade. The picture keeps those, all but its
    broadest unevenness (which would show as the tile repeats), and is made to meet itself at
    its edges: it is laid over itself moved half its width, each showing where the other has
    its edge, and what the mixing takes from the fibres' contrast is given back."""
    grey = im.convert("L")
    a = np.asarray(grey, dtype=np.float32) / 255
    a -= np.asarray(grey.filter(ImageFilter.GaussianBlur(im.size[0] / 10)), dtype=np.float32) / 255
    h, w = a.shape
    moved = np.roll(a, (h // 2, w // 2), axis=(0, 1))
    y, x = np.meshgrid(np.linspace(-1, 1, h), np.linspace(-1, 1, w), indexing="ij")
    # 1 over the middle, 0 at the edges, where the picture moved has its middle.
    share = np.clip((1 - np.maximum(np.abs(x), np.abs(y))) / 0.3, 0, 1)
    share = share * share * (3 - 2 * share)
    a = (a * share + moved * (1 - share)) / np.sqrt(share ** 2 + (1 - share) ** 2)
    a = light * (1 + FELT_FIBRES * a / a.std())
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def pitch(profile):
    """How many pixels from one thread to the next, from how often the picture repeats."""
    spectrum = np.abs(np.fft.rfft(profile - profile.mean()))
    spectrum[:8] = 0
    return len(profile) / int(spectrum.argmax())


def linen(im, spread):
    """A weave cannot be mixed with itself moved just anywhere, as the felt is: its threads
    would cross. So the picture is cut to a whole number of threads each way and scaled for a
    thread to be a whole number of pixels, and then moved by whole threads: the weave lies on
    itself, and only the slubs are mixed."""
    grey = im.convert("L")
    a = np.asarray(grey, dtype=np.float32) / 255
    # The weave is square; of the two readings the coarser is the thread, the finer a harmonic.
    across = down = max(pitch(a.mean(axis=0)), pitch(a.mean(axis=1)))
    nx, ny = int(a.shape[1] / across) // 2 * 2, int(a.shape[0] / down) // 2 * 2
    step = round((across + down) / 2)
    grey = grey.crop((0, 0, round(nx * across), round(ny * down))).resize((nx * step, ny * step), Image.LANCZOS)
    a = np.asarray(grey, dtype=np.float32) / 255
    # Only what is as broad as the picture goes: the patches where pale yarns lie together stay.
    a -= np.asarray(grey.filter(ImageFilter.GaussianBlur(grey.size[0] / 3)), dtype=np.float32) / 255
    h, w = a.shape
    moved = np.roll(a, (ny // 2 * step, nx // 2 * step), axis=(0, 1))
    y, x = np.meshgrid(np.linspace(-1, 1, h), np.linspace(-1, 1, w), indexing="ij")
    share = np.clip((1 - np.maximum(np.abs(x), np.abs(y))) / 0.3, 0, 1)
    share = share * share * (3 - 2 * share)
    a = a * share + moved * (1 - share)
    a = 0.5 + spread * a / a.std()
    print("linen", nx, "threads across,", a.shape, "mean", round(float(np.clip(a, 0, 1).mean()), 4))
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def matte(im, grain):
    im = im.convert("L")
    a = np.asarray(im, dtype=np.float32) / 255
    wide = np.asarray(im.filter(ImageFilter.GaussianBlur(40)), dtype=np.float32) / 255
    a -= wide
    a = 1 + a / a.std() * grain
    a /= np.percentile(a, 99.5)
    print("matte light", round(float(np.clip(a, 0, 1).mean()), 4))
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


# A swatch in the app's panels shows only a corner of a surface: so many points of it, from its
# top left. Each surface has a small picture of just that corner, three pixels to a point, so
# that a panel of swatches need not open every large picture there is (`SurfaceTile`). name ->
# how wide one tile of the picture lies in the app, in points.
SWATCH = (136, 102)
TILES = {
    **{f"Desk-{name}": 900 for name in WOODS},
    "Desk-matte": 640, "Desk-linen": 300, "Felt": 460,
}


def swatches():
    """From the pictures as they are in the catalog: needs none of the sources."""
    for name, tile in TILES.items():
        im = Image.open(OUT / f"{name}.imageset" / f"{name}.jpg")
        per = im.size[0] / tile
        corner = im.crop((0, 0, round(SWATCH[0] * per), round(SWATCH[1] * per)))
        write(corner.resize((SWATCH[0] * 3, SWATCH[1] * 3), Image.LANCZOS), f"{name}-swatch")


def main(folder):
    if folder == "--swatches":
        return swatches()
    folder = Path(folder)
    for name, (source, *finish) in WOODS.items():
        # Their figure is busy, and hides what is saved here.
        write(wood(Image.open(folder / source), *finish), f"Desk-{name}", 80, 2)
    source, light = FELT
    write(felt(Image.open(source), light), "Felt")
    source, spread = LINEN
    write(linen(Image.open(source), spread), "Desk-linen")
    source, grain, size = MATTE
    write(matte(Image.open(folder / source).resize((size, size), Image.LANCZOS), grain), "Desk-matte")
    swatches()
    (OUT / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


if __name__ == "__main__":
    main(sys.argv[1])
