"""Render the sheets of the paper pile. See README.md.

A sheet is rendered grey, lying on the tray under the lights the brushes are rendered under:
creased where it was folded, a little buckled, a corner or two lifting. What comes of it is not
a picture of a sheet but its light and shade, as the tray's is: `Sheet-N-shade` darkens and
lightens whatever paper the app lays under it and carries the shadow the sheet throws,
`Sheet-N-mask` is its outline. The app stretches both to whatever shape the pile is given.
"""

from pathlib import Path

import bmesh
import bpy
import numpy as np

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskTools"

SIDE = 100      # the sheet rendered, a square: the app stretches it
MARGIN = 12     # tray kept around it, for its shadow (`PaperSheet` in DeskObjects.swift keeps both)
SCALE = 5       # pixels a unit
GRID = 400      # the sheet's mesh, squares a side

# Each sheet: its seed, the corners that lift (x, y in -1 or 1, how high), and where it was folded
# (across at these heights, down at these widths, as shares of the sheet).
SHEETS = [
    (3, [((1, -1), 11.0), ((-1, 1), 4.0)], [0.5], [0.5]),
    (11, [((-1, -1), 9.0), ((1, 1), 5.0)], [0.34, 0.67], []),
    (23, [((1, 1), 10.0), ((1, -1), 4.0)], [0.5], [0.33, 0.66]),
]


def heights(seed, corners, across, down):
    rng = np.random.default_rng(seed)
    t = np.linspace(-1, 1, GRID + 1)
    x, y = np.meshgrid(t, t)
    z = np.zeros_like(x)
    # Buckled: a few broad swells, as paper that has taken damp and dried.
    for _ in range(9):
        cx, cy = rng.uniform(-1, 1, 2)
        wide = rng.uniform(0.25, 0.6)
        z += rng.uniform(-0.55, 0.75) * np.exp(-((x - cx) ** 2 + (y - cy) ** 2) / wide ** 2)
    # Fine wrinkles, running mostly one way.
    for _ in range(14):
        a = rng.uniform(-0.5, 0.5) + (0 if rng.random() < 0.7 else np.pi / 2)
        f = rng.uniform(4, 11)
        z += 0.13 * np.sin(f * (x * np.cos(a) + y * np.sin(a)) + rng.uniform(0, 6.3)) * np.exp(-((x - rng.uniform(-1, 1)) ** 2 + (y - rng.uniform(-1, 1)) ** 2) / 0.5)
    # Folded and opened again: a ridge along each fold, sharp at its top.
    for share in across:
        d = np.abs(y - (share * 2 - 1))
        z += rng.choice((-1, 1)) * 0.45 * np.exp(-d / 0.03)
    for share in down:
        d = np.abs(x - (share * 2 - 1))
        z += rng.choice((-1, 1)) * 0.45 * np.exp(-d / 0.03)
    # It lies on the tray: nothing goes under it.
    z -= z.min()
    # Corners that lift, most at the very corner.
    for (sx, sy), high in corners:
        d = np.hypot(x - sx, y - sy)
        z += high * np.clip(1 - d / 0.85, 0, 1) ** 2.2
    # Handmade paper is not cut but left as it came off the mould: its edge strays, a deckle.
    half = SIDE / 2
    px, py = x * half, y * half
    for inward, along, (ox, oy) in ((half - py, x, (0, 1)), (half + py, x, (0, -1)), (half - px, y, (1, 0)), (half + px, y, (-1, 0))):
        stray = np.zeros_like(along)
        for waves, far in ((4, 0.45), (13, 0.4), (31, 0.32), (58, 0.24)):
            for _ in range(3):
                stray += far / 3 * np.sin(waves * rng.uniform(0.7, 1.4) * np.pi * along + rng.uniform(0, 6.3))
        # Mostly inwards: a deckle is paper that is not there, not paper past the mould.
        move = (stray - 0.5) * np.clip(1 - inward / 8, 0, 1) ** 1.5
        px += ox * move
        py += oy * move
    return px, py, z + 0.15


def blur(a, radius):
    r = max(1, int(round(radius * 3)))
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / radius) ** 2)
    k /= k.sum()
    a = np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode="edge"), k, mode="valid"), 0, a)
    return np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode="edge"), k, mode="valid"), 1, a)


def deckle(inside, seed):
    """The very edge of such paper is feathered: thin, with fibres standing out of it and bits
    gone from it. The outline, softened, is cut again where noise of a fibre's width says."""
    rng = np.random.default_rng(seed + 100)
    soft = blur(inside[..., 0], 0.5 * SCALE)
    fibre = blur(rng.standard_normal(soft.shape), 0.12 * SCALE)
    bit = blur(rng.standard_normal(soft.shape), 0.45 * SCALE)
    edge = 4 * soft * (1 - soft)
    level = soft + edge * (0.22 * fibre / fibre.std() + 0.3 * bit / bit.std()) - 0.55
    return (np.clip(level / 0.12 + 0.5, 0, 1) * inside[..., 0])[..., None]


def sheet(name, x, y, z):
    bm = bmesh.new()
    n = GRID + 1
    verts = [bm.verts.new((x[j, i], y[j, i], z[j, i])) for j in range(n) for i in range(n)]
    for j in range(GRID):
        for i in range(GRID):
            bm.faces.new((verts[j * n + i], verts[j * n + i + 1], verts[(j + 1) * n + i + 1], verts[(j + 1) * n + i]))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    for poly in mesh.polygons:
        poly.use_smooth = True
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def pixels(scene, path):
    scene.render.filepath = str(path)
    bpy.ops.render.render(scene=scene.name, write_still=True)
    image = bpy.data.images.load(str(path))
    # Display values, as they are in the file: the app blends in those.
    image.colorspace_settings.name = "Non-Color"
    w, h = image.size
    data = np.array(image.pixels[:], dtype=np.float32).reshape(h, w, 4)
    bpy.data.images.remove(image)
    return data


def save(data, asset):
    h, w, _ = data.shape
    image = bpy.data.images.new(asset, w, h, alpha=True)
    image.colorspace_settings.name = "Non-Color"
    image.alpha_mode = "STRAIGHT"
    image.pixels.foreach_set(data.astype(np.float32).ravel())
    folder = CATALOG / f"{asset}.imageset"
    folder.mkdir(parents=True, exist_ok=True)
    image.filepath_raw = str(folder / f"{asset}.png")
    image.file_format = "PNG"
    image.save()
    (folder / "Contents.json").write_text(
        '{\n  "images": [\n    {\n      "filename": "%s.png",\n      "idiom": "universal"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n' % asset)


def main():
    # The lights and the sky the brushes are rendered under.
    with bpy.data.libraries.load(str(HERE / "brushes.blend")) as (src, dst):
        dst.scenes = ["dakai"]
    lit = bpy.data.scenes["dakai"]
    scene = bpy.data.scenes.new("paper")
    bpy.context.window.scene = scene
    scene.world = lit.world
    for obj in lit.objects:
        if obj.type == "LIGHT":
            copy = obj.copy()
            copy.location.x -= 83
            scene.collection.objects.link(copy)

    grey = bpy.data.materials.new("Paper grey")
    shader = grey.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = (0.5, 0.5, 0.5, 1)
    shader.inputs["Roughness"].default_value = 0.9

    bm = bmesh.new()
    bm.faces.new([bm.verts.new(p) for p in ((-900, -900, 0), (900, -900, 0), (900, 900, 0), (-900, 900, 0))])
    mesh = bpy.data.meshes.new("Desk")
    bm.to_mesh(mesh)
    bm.free()
    desk = bpy.data.objects.new("Desk", mesh)
    scene.collection.objects.link(desk)
    desk.data.materials.append(grey)
    desk.is_shadow_catcher = True

    camera = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = SIDE + 2 * MARGIN
    camera.location = (0, 0, 200)
    scene.collection.objects.link(camera)
    scene.camera = camera

    render = scene.render
    render.engine = "CYCLES"
    scene.cycles.samples = 256
    scene.cycles.use_denoising = True
    render.resolution_x = render.resolution_y = (SIDE + 2 * MARGIN) * SCALE
    render.resolution_percentage = 100
    render.film_transparent = True
    render.image_settings.file_format = "PNG"
    render.image_settings.color_mode = "RGBA"
    scene.view_settings.view_transform = "Standard"

    scratch = Path(bpy.app.tempdir)
    for index, (seed, corners, across, down) in enumerate(SHEETS):
        obj = sheet(f"Sheet {index}", *heights(seed, corners, across, down))
        obj.data.materials.append(grey)
        # The sheet by itself is its outline; with the desk, the shadow it throws as well.
        desk.hide_render = True
        alone = pixels(scene, scratch / "alone.png")
        desk.hide_render = False
        whole = pixels(scene, scratch / "whole.png")
        obj.hide_render = True

        whole_sheet = alone[..., 3:4]
        inside = deckle(whole_sheet, seed)
        grey_of = alone[..., :3].mean(axis=2, keepdims=True)
        # The sheet where it lies flat is the paper as the app lays it down: darker than that
        # is shade, lighter is light.
        flat = float(np.median(grey_of[inside > 0.99]))
        dark = np.clip(1 - grey_of / flat, 0, 1)
        light = 0.7 * np.clip((grey_of - flat) / (1 - flat), 0, 1)
        lit_up = light > dark
        on = np.concatenate([np.repeat(lit_up.astype(np.float32), 3, axis=2), np.where(lit_up, light, dark)], axis=2)
        shadow = np.clip(whole[..., 3:4] - whole_sheet, 0, 1) / np.maximum(1 - whole_sheet, 1e-4)
        # Where the deckle took paper away the tray shows, shaded as it is just beside.
        clear = 1 - whole_sheet[..., 0]
        beside = blur(shadow[..., 0] * clear, 0.4 * SCALE) / np.maximum(blur(clear, 0.4 * SCALE), 1e-3)
        shadow = np.where(whole_sheet > 0.5, beside[..., None], shadow)
        # The shadow dies away within the margin, so that the picture has no edge on the tray.
        n = alone.shape[0]
        at = (np.arange(n) + 0.5) / SCALE - (SIDE / 2 + MARGIN)
        out = np.maximum(np.abs(at)[None, :], np.abs(at)[:, None]) - SIDE / 2
        shadow *= (0.75 * np.clip(1 - out / MARGIN, 0, 1) ** 1.5)[..., None]
        off = np.concatenate([np.zeros_like(alone[..., :3]), np.clip(shadow, 0, 1)], axis=2)
        a = off[..., 3:4] * (1 - inside)
        b = on[..., 3:4] * inside
        alpha = a + b
        rgb = np.where(alpha > 1e-5, on[..., :3] * b / np.maximum(alpha, 1e-5), 0)
        save(np.concatenate([rgb, alpha], axis=2), f"Sheet-{index}-shade")
        save(np.concatenate([np.ones_like(rgb), inside], axis=2), f"Sheet-{index}-mask")
        print("sheet", index, "flat", round(flat, 3))


main()
