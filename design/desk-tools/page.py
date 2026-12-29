"""Render the edge of the paper that a page of the home is laid on. See README.md.

`Page-shade` and `Page-mask` are the light and shade of the sheet's edge and its outline, made
as the felt's are (felt.py) and laid round a page of any size by the same shader: thin paper,
its edge torn a little rough.
"""

import sys
from pathlib import Path

import bpy
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import felt  # noqa: E402

THICK = 0.5


def sheet():
    """The felt's mat, but thin, straighter along its edge and hardly lifting off the felt."""
    rng = np.random.default_rng(41)
    n = felt.GRID + 1
    t = np.linspace(-1, 1, n)
    x, y = np.meshgrid(t, t)
    half = felt.SIDE / 2
    px, py, z = x * half, y * half, np.zeros_like(x)
    for inward, along, (ox, oy) in ((half - py, x, (0, 1)), (half + py, x, (0, -1)), (half - px, y, (1, 0)), (half + px, y, (-1, 0))):
        stray = felt.wander(rng, along, [(5, 0.45), (17, 0.4), (41, 0.3)])
        move = np.minimum(stray - 0.2, 0.8) * np.clip(1 - inward / 10, 0, 1) ** 1.5
        px += ox * move
        py += oy * move
        z += 0.9 * (1 + felt.wander(rng, along, [(4, 0.7), (11, 0.5)])) * np.clip(1 - inward / 16, 0, 1) ** 2
    mesh = bpy.data.meshes.new("Page")
    at = np.arange(n * n).reshape(n, n)
    faces = np.stack([at[:-1, :-1], at[:-1, 1:], at[1:, 1:], at[1:, :-1]], axis=-1).reshape(-1, 4)
    mesh.from_pydata(np.stack([px, py, z + THICK], axis=-1).reshape(-1, 3).tolist(), [], faces.tolist())
    for poly in mesh.polygons:
        poly.use_smooth = True
    obj = bpy.data.objects.new("Page", mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def torn(inside):
    """Torn paper: small nicks and a few fibres, nothing like as ragged as felt."""
    rng = np.random.default_rng(42)
    soft = felt.blur(inside[..., 0], 0.7 * felt.SCALE)
    fibre = felt.blur(rng.standard_normal(soft.shape), 0.2 * felt.SCALE)
    nick = felt.blur(rng.standard_normal(soft.shape), 0.7 * felt.SCALE)
    edge = 4 * soft * (1 - soft)
    level = soft + edge * (0.16 * fibre / fibre.std() + 0.3 * nick / nick.std()) - 0.55
    return (np.clip(level / 0.2 + 0.5, 0, 1) * inside[..., 0])[..., None]


def flat_within():
    """Only the edge's own light and shade: further in the paper is flat."""
    path = felt.CATALOG / "Page-shade.imageset/Page-shade.png"
    image = bpy.data.images.load(str(path))
    image.colorspace_settings.name = "Non-Color"
    w, h = image.size
    data = np.array(image.pixels[:], dtype=np.float32).reshape(h, w, 4)
    at = np.abs((np.arange(w) + 0.5) / felt.SCALE - (felt.SIDE / 2 + felt.MARGIN))
    deep = felt.SIDE / 2 - np.maximum(at[None, :], at[:, None])
    data[..., 3] *= 1 - np.clip((deep - 5) / 11, 0, 1)
    felt.save(data, "Page-shade")


if __name__ == "__main__":
    felt.main(sheet, torn, "Page")
    flat_within()
