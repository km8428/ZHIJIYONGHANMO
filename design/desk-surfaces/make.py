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

# name in the app -> (source file, gamma, colour, mean). The photographs are of raw veneer, pale
# and flat. Gamma above 1 deepens the grain as oil does, which also makes it redder than the wood
# is, so `colour` is how much of its colour is kept; the picture is then scaled, each channel by
# itself, to come out at `mean` over all.
WOODS = {
    "walnut": ("black_walnut_veneer_02_diff_4k.jpg", 2.0, 0.72, (0.342, 0.226, 0.160)),
    "maple": ("white_maple_veneer_diff_4k.jpg", 1.5, 1.0, (0.830, 0.725, 0.570)),
    "rosewood": ("rosewood_veneer_02_diff_4k.jpg", 2.6, 0.8, (0.235, 0.095, 0.075)),
    "elm": ("teak_veneer_diff_4k.jpg", 1.5, 0.8, (0.470, 0.340, 0.215)),
    "ebony": ("smoke_speckled_veneer_diff_4k.jpg", 1.5, 0.5, (0.105, 0.088, 0.078)),
    "bamboo": ("bamboo_veneer_diff_4k.jpg", 2.4, 0.85, (0.450, 0.305, 0.165)),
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

# The tray in metal: blasted aluminium, anodised silver and graphite. The grain is the even
# speckle of a blasted surface (the roughness map of a powder-coated one: no brushing, no
# scratches). name -> (grain, mean).
METAL_SOURCE = "Metal027_2K-JPG_Roughness.jpg"
METALS = {
    "silver": (0.02, (0.800, 0.808, 0.818)),
    "graphite": (0.05, (0.205, 0.210, 0.222)),
}

# The plain desks (white, grey, black) are painted: one grey picture for all of them, which the
# app multiplies by the desk's colour. It is the tray's even speckle, fainter: a plastered wall's
# pits and trowel marks made the desk look like rough paper. `MATTE[1]` is how far
# its grain strays from flat; its lightest is white, and `WoodSurface.matteLight` is what it
# comes to over all, which this prints.
MATTE = (METAL_SOURCE, 0.011, 1536)


def write(im, name):
    dest = OUT / f"{name}.imageset"
    dest.mkdir(parents=True, exist_ok=True)
    im.save(dest / f"{name}.jpg", quality=90, subsampling=0)
    (dest / "Contents.json").write_text(json.dumps({
        "images": [{"filename": f"{name}.jpg", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")


def wood(im, gamma, colour, mean):
    a = (np.asarray(im, dtype=np.float32) / 255) ** gamma
    grey = a @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    a = grey[..., None] + (a - grey[..., None]) * colour
    a *= np.array(mean, dtype=np.float32) / a.reshape(-1, 3).mean(0)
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


def metal(im, grain, mean):
    im = im.convert("L")
    a = np.asarray(im, dtype=np.float32) / 255
    a -= np.asarray(im.filter(ImageFilter.GaussianBlur(60)), dtype=np.float32) / 255
    a = 1 + a / a.std() * grain
    a = a[..., None] * np.array(mean, dtype=np.float32)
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
SWATCH = (112, 48)
TILES = {
    **{f"Desk-{name}": 900 for name in WOODS}, **{f"Tray-{name}": 900 for name in METALS},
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
    for name, (source, gamma, colour, mean) in WOODS.items():
        im = Image.open(folder / source).convert("RGB").resize((SIZE, SIZE), Image.LANCZOS)
        write(wood(im, gamma, colour, mean), f"Desk-{name}")
    source, light = FELT
    write(felt(Image.open(source), light), "Felt")
    source, spread = LINEN
    write(linen(Image.open(source), spread), "Desk-linen")
    for name, (grain, mean) in METALS.items():
        write(metal(Image.open(folder / METAL_SOURCE).resize((1536, 1536), Image.LANCZOS), grain, mean), f"Tray-{name}")
    source, grain, size = MATTE
    write(matte(Image.open(folder / source).resize((size, size), Image.LANCZOS), grain), "Desk-matte")
    swatches()
    (OUT / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


if __name__ == "__main__":
    main(sys.argv[1])
