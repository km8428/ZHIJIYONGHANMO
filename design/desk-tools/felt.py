"""Render the edge of the felt under the sheet. See README.md.

A mat of felt is rendered grey, lying on the desk under the lights the brushes are rendered
under: a few points thick, its edge cut by hand and gone ragged, lifting off the desk here and
there along its sides and at a corner or two. What comes of it is not a picture of felt but its
light and shade, as the tray's is: `Felt-shade` darkens and lightens whatever felt the app lays
under it and carries the shadow the mat throws on the desk, `Felt-mask` is its outline. The app
lays both round a mat of any size (`feltEdge`, Surfaces.metal): the corners as they are, the
sides between them repeated, every other time the other way round.
"""

from pathlib import Path

import bmesh
import bpy
import numpy as np

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskTools"

SIDE = 260      # the mat rendered, a square, a unit to a point (`FeltMat.side`)
MARGIN = 30     # desk kept around it, for its shadow (`FeltMat.margin`)
SCALE = 3       # pixels a unit
GRID = 520      # the mat's mesh, squares a side
THICK = 2.4     # how thick the felt is
SEED = 7


def wander(rng, t, parts):
    """A line that strays: sines of these (waves over the side, how far) added up."""
    z = np.zeros_like(t)
    for waves, far in parts:
        for _ in range(3):
            z += far / 3 * np.sin(waves * rng.uniform(0.7, 1.4) * np.pi * t + rng.uniform(0, 6.3))
    return z


def mat():
    rng = np.random.default_rng(SEED)
    t = np.linspace(-1, 1, GRID + 1)
    x, y = np.meshgrid(t, t)
    half = SIDE / 2
    px, py = x * half, y * half
    z = np.zeros_like(x)

    # Each side in turn: (how far in from it, where along it, which way is out).
    sides = [(half - py, x, (0, 1)), (half + py, x, (0, -1)), (half - px, y, (1, 0)), (half + px, y, (-1, 0))]
    for inward, along, (ox, oy) in sides:
        # Cut by hand: the edge strays a little over its length. (How rough it is close to is
        # not in the mesh, where it would crease the lifted edge, but cut afterwards: `fray`.)
        ragged = wander(rng, along, [(3, 1.3), (11, 0.9), (27, 0.5)])
        near = np.clip(1 - inward / 22, 0, 1) ** 1.5
        # Never much out past where the mat is taken to end: the app's felt stops just beyond.
        move = np.minimum(ragged, 1.6) * near
        px += ox * move
        py += oy * move
        # Lifting off the desk in a few places, highest at the very edge.
        lift = np.zeros_like(along)
        for _ in range(rng.integers(2, 4)):
            at, wide, high = rng.uniform(-0.85, 0.85), rng.uniform(0.12, 0.3), rng.uniform(1.5, 4.5)
            lift += high * np.exp(-((along - at) / wide) ** 2)
        z += lift * np.clip(1 - inward / 34, 0, 1) ** 2
        # And never quite flat along it.
        z += 0.5 * (1 + wander(rng, along, [(7, 0.6), (19, 0.4)])) * np.clip(1 - inward / 10, 0, 1) ** 2

    # A corner or two turned up.
    for (sx, sy), high in (((1, -1), 3.2), ((-1, 1), 2.6), ((-1, -1), 1.5)):
        d = np.hypot(x - sx, y - sy) * half
        z += high * np.clip(1 - d / 46, 0, 1) ** 2.2

    bm = bmesh.new()
    n = GRID + 1
    verts = [bm.verts.new((px[j, i], py[j, i], z[j, i] + THICK)) for j in range(n) for i in range(n)]
    for j in range(GRID):
        for i in range(GRID):
            bm.faces.new((verts[j * n + i], verts[j * n + i + 1], verts[(j + 1) * n + i + 1], verts[(j + 1) * n + i]))
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    mesh = bpy.data.meshes.new("Felt")
    bm.to_mesh(mesh)
    bm.free()
    for poly in mesh.polygons:
        poly.use_smooth = True
    obj = bpy.data.objects.new("Felt", mesh)
    bpy.context.scene.collection.objects.link(obj)
    # Its thickness, downwards: the top is where the mesh is.
    solid = obj.modifiers.new("Thick", "SOLIDIFY")
    solid.thickness = THICK
    solid.offset = -1 if obj.data.polygons[0].normal.z > 0 else 1
    # The cut edge is soft, not a sharp corner.
    bevel = obj.modifiers.new("Soft", "BEVEL")
    bevel.width = 0.9
    bevel.segments = 3
    bevel.limit_method = "ANGLE"
    return obj


def blur(a, sigma):
    r = int(3 * sigma) + 1
    k = np.exp(-(np.arange(-r, r + 1) / sigma) ** 2 / 2)
    k /= k.sum()
    a = np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode="edge"), k, mode="valid"), 0, a)
    return np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode="edge"), k, mode="valid"), 1, a)


def fray(inside):
    """The cut edge of felt is not a line: fibres stand out of it and tufts are gone from it.
    The outline, softened, is cut again where noise of a fibre's width and of a tuft's says."""
    rng = np.random.default_rng(SEED + 1)
    soft = blur(inside[..., 0], 1.3 * SCALE)
    fibre = blur(rng.standard_normal(soft.shape), 0.22 * SCALE)
    tuft = blur(rng.standard_normal(soft.shape), 0.9 * SCALE)
    # Only at the edge: well inside it the felt is whole.
    edge = 4 * soft * (1 - soft)
    level = soft + edge * (0.2 * fibre / fibre.std() + 0.3 * tuft / tuft.std()) - 0.56
    return (np.clip(level / 0.1 + 0.5, 0, 1) * inside[..., 0])[..., None]


def level(grey, inside):
    """The lights are near, and fall off across a mat this size: what is left of that on the
    flat of the mat is taken out, so that only the edge's own light and shade stay."""
    n = grey.shape[0]
    at = (np.arange(n) + 0.5) / SCALE - (SIDE / 2 + MARGIN)
    x, y = np.meshgrid(at, at)
    flat = (np.maximum(np.abs(x), np.abs(y)) < SIDE / 2 - 55) & (inside[..., 0] > 0.99)
    terms = lambda x, y: np.stack([np.ones_like(x), x, y, x * x, x * y, y * y], axis=-1)
    fit, *_ = np.linalg.lstsq(terms(x[flat], y[flat]), grey[..., 0][flat], rcond=None)
    plane = terms(x, y) @ fit
    return grey * (float(np.median(grey[..., 0][flat])) / np.maximum(plane, 1e-3))[..., None]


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


def main(build=mat, cut_edge=fray, asset="Felt"):
    # The lights and the sky the brushes are rendered under.
    with bpy.data.libraries.load(str(HERE / "brushes.blend")) as (src, dst):
        dst.scenes = ["dakai"]
    lit = bpy.data.scenes["dakai"]
    scene = bpy.data.scenes.new("felt")
    bpy.context.window.scene = scene
    scene.world = lit.world
    for obj in lit.objects:
        if obj.type == "LIGHT":
            copy = obj.copy()
            copy.location.x -= 83
            scene.collection.objects.link(copy)

    grey = bpy.data.materials.new("Felt grey")
    shader = grey.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = (0.5, 0.5, 0.5, 1)
    shader.inputs["Roughness"].default_value = 1.0

    bm = bmesh.new()
    bm.faces.new([bm.verts.new(p) for p in ((-1500, -1500, 0), (1500, -1500, 0), (1500, 1500, 0), (-1500, 1500, 0))])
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
    camera.location = (0, 0, 300)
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

    obj = build()
    obj.data.materials.append(grey)
    scratch = Path(bpy.app.tempdir)
    # The mat by itself is its outline; with the desk, the shadow it throws as well.
    desk.hide_render = True
    alone = pixels(scene, scratch / "alone.png")
    desk.hide_render = False
    whole = pixels(scene, scratch / "whole.png")

    inside = cut_edge(alone[..., 3:4])
    grey_of = level(alone[..., :3].mean(axis=2, keepdims=True), alone[..., 3:4])
    # The mat where it lies flat is the felt as the app lays it down: darker than that is shade,
    # lighter is light.
    flat = float(np.median(grey_of[inside > 0.99]))
    dark = np.clip(1 - grey_of / flat, 0, 1)
    light = 0.5 * np.clip((grey_of - flat) / (1 - flat), 0, 1)
    lit_up = light > dark
    on = np.concatenate([np.repeat(lit_up.astype(np.float32), 3, axis=2), np.where(lit_up, light, dark)], axis=2)
    cut = alone[..., 3:4]
    shadow = np.clip(whole[..., 3:4] - cut, 0, 1) / np.maximum(1 - cut, 1e-4)
    # Where the edge is frayed away the desk shows, in whatever shadow lies on the desk beside
    # it: none on the sides towards the light.
    clear = 1 - cut[..., 0]
    beside = blur(shadow[..., 0] * clear, 1.2 * SCALE) / np.maximum(blur(clear, 1.2 * SCALE), 1e-3)
    shadow = np.where(cut > 0.5, beside[..., None], shadow)
    # The shadow dies away within the margin, so that the picture has no edge on the desk.
    n = alone.shape[0]
    at = (np.arange(n) + 0.5) / SCALE - (SIDE / 2 + MARGIN)
    out = np.maximum(np.abs(at)[None, :], np.abs(at)[:, None]) - SIDE / 2
    shadow *= (0.8 * np.clip(1 - out / MARGIN, 0, 1) ** 1.2)[..., None]
    off = np.concatenate([np.zeros_like(alone[..., :3]), np.clip(shadow, 0, 1)], axis=2)
    a = off[..., 3:4] * (1 - inside)
    b = on[..., 3:4] * inside
    alpha = a + b
    rgb = np.where(alpha > 1e-5, on[..., :3] * b / np.maximum(alpha, 1e-5), 0)
    save(np.concatenate([rgb, alpha], axis=2), f"{asset}-shade")
    save(np.concatenate([np.ones_like(rgb), inside], axis=2), f"{asset}-mask")
    print(asset, "flat", round(flat, 3))


if __name__ == "__main__":
    main()
