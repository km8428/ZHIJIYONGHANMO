"""Render the tray the tools lie in. See README.md.

The tray is rendered grey, under the lights the brushes are rendered under, and what comes of it
is not a picture of a tray but its light and shade: `Tray-shade` darkens and lightens whatever
wood the app lays under it, and carries the shadow the tray throws on the desk. It stretches
from its middle (nine-slice), so one render serves a tray of any size.
"""

from pathlib import Path

import bmesh
import bpy
import numpy as np
from math import cos, pi, sin

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskTools"

# In points, as the app lays it out (`TrayPicture` in Glass.swift keeps the same numbers).
SIDE = 160      # the tray rendered: a square, its middle stretched to any size
MARGIN = 40     # desk kept around it, for its shadow
RADIUS = 26     # its corners
RIM = 9         # how wide its rim is
HEIGHT = 9      # how high the rim stands
FLOOR = 3       # how thick the bottom is
SCALE = 3       # pixels a point


def rounded(side, radius, steps=24):
    h = side / 2 - radius
    points = []
    for k, (cx, cy) in enumerate(((h, h), (-h, h), (-h, -h), (h, -h))):
        for i in range(steps + 1):
            a = (k + i / steps) * pi / 2
            points.append((cx + radius * cos(a), cy + radius * sin(a)))
    return points


def prism(name, outline, z0, z1):
    bm = bmesh.new()
    bottom = [bm.verts.new((x, y, z0)) for x, y in outline]
    top = [bm.verts.new((x, y, z1)) for x, y in outline]
    bm.faces.new(reversed(bottom))
    bm.faces.new(top)
    n = len(outline)
    for i in range(n):
        bm.faces.new((bottom[i], bottom[(i + 1) % n], top[(i + 1) % n], top[i]))
    bm.normal_update()
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.scene.collection.objects.link(obj)
    return obj


def circle(radius, steps=360):
    return [(radius * cos(2 * pi * i / steps), radius * sin(2 * pi * i / steps)) for i in range(steps)]


# The round tray the rim's light is read off: its radius, and how far in from the rim's outer
# edge and out from it the reading goes (`TrayRim` in Glass.swift keeps the last two).
ROUND = 150
INNER = 40
TURNS = 720     # readings round the rim


def build(outline=None, well_outline=None, half=None, chamfer=0, jade=False):
    # The lights and the sky the brushes are rendered under.
    with bpy.data.libraries.load(str(HERE / "brushes.blend")) as (src, dst):
        dst.scenes = ["dakai"]
    lit = bpy.data.scenes["dakai"]
    scene = bpy.data.scenes.new("tray")
    bpy.context.window.scene = scene
    scene.world = lit.world
    for obj in lit.objects:
        if obj.type == "LIGHT":
            # The brush they were set for lies with its middle 83 to the right.
            copy = obj.copy()
            copy.location.x -= 83
            scene.collection.objects.link(copy)

    grey = bpy.data.materials.new("Tray grey")
    shader = grey.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = (0.5, 0.5, 0.5, 1)
    # Oiled, not lacquered: it takes the light softly along the rim, and does not mirror the lamps.
    shader.inputs["Roughness"].default_value = 0.65
    ground = grey.copy()
    if jade:
        # Polished, and light goes into it: it comes out again round the edges, where the stone
        # is thin, and fills what would be in the shade.
        shader.inputs["Roughness"].default_value = 0.16
        shader.inputs["Subsurface Weight"].default_value = 1
        shader.inputs["Subsurface Radius"].default_value = (1, 1, 1)
        shader.inputs["Subsurface Scale"].default_value = 7
        shader.inputs["IOR"].default_value = 1.61

    tray = prism("Tray", outline or rounded(SIDE, RADIUS), 0, HEIGHT)
    well = prism("Well", well_outline or rounded(SIDE - 2 * RIM, RADIUS - RIM), FLOOR, HEIGHT + 10)
    # The rim's outer edge is rounded over, a quarter round as wide as `chamfer`, which takes
    # the light in a curve as it turns down: `Slope` holds the edges it is cut on, the top's
    # outer ones.
    if chamfer:
        group = tray.vertex_groups.new(name="Slope")
        tops = [v.index for v in tray.data.vertices if v.co.z > HEIGHT - 1e-3]
        group.add(tops, 1.0, "REPLACE")
        slope = tray.modifiers.new("Slope", "BEVEL")
        slope.width = chamfer
        slope.segments = 10
        slope.limit_method = "VGROUP"
        slope.vertex_group = "Slope"
        slope.affect = "EDGES"
    cut = tray.modifiers.new("Well", "BOOLEAN")
    cut.object = well
    cut.operation = "DIFFERENCE"
    cut.solver = "EXACT"
    # The rim is rounded over, and the well meets its wall in a small cove.
    bevel = tray.modifiers.new("Round", "BEVEL")
    bevel.width = 3.4 if jade else 1.2 if chamfer else 2.2
    bevel.segments = 12 if jade else 6
    bevel.limit_method = "ANGLE"
    bevel.angle_limit = 0.5 if chamfer else 0.9
    well.hide_render = True
    well.hide_viewport = True
    tray.data.materials.append(grey)
    for poly in tray.data.polygons:
        poly.use_smooth = True
    smooth = tray.modifiers.new("Smooth", "WEIGHTED_NORMAL")
    smooth.keep_sharp = True

    desk = prism("Desk", [(-900, -900), (900, -900), (900, 900), (-900, 900)], -1, 0)
    desk.data.materials.append(ground)
    desk.is_shadow_catcher = True

    camera = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = 2 * half if half else SIDE + 2 * MARGIN
    camera.location = (0, 0, 200)
    scene.collection.objects.link(camera)
    scene.camera = camera

    render = scene.render
    render.engine = "CYCLES"
    scene.cycles.samples = 256
    scene.cycles.use_denoising = True
    render.resolution_x = render.resolution_y = int(2 * half if half else SIDE + 2 * MARGIN) * SCALE
    render.resolution_percentage = 100
    render.film_transparent = True
    render.image_settings.file_format = "PNG"
    render.image_settings.color_mode = "RGBA"
    scene.view_settings.view_transform = "Standard"
    return scene, tray, desk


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
        '{\n  "images": [\n    {\n      "filename": "%s.png",\n      "idiom": "universal",\n      "scale": "%dx"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n' % (asset, SCALE))


def shade(scene, desk, name, give=0.55):
    """The tray's light and shade as black and white with alpha, straight, and its outline."""
    scratch = Path(bpy.app.tempdir)
    # The tray by itself is its outline; with the desk, the shadow it throws on it as well.
    desk.hide_render = True
    alone = pixels(scene, scratch / f"{name}-alone.png")
    desk.hide_render = False
    whole = pixels(scene, scratch / f"{name}-whole.png")

    inside = alone[..., 3:4]
    grey = alone[..., :3].mean(axis=2, keepdims=True)
    # The flat of the well, in the middle, is the tray's material as the app lays it down:
    # darker than that is shade, lighter is light.
    h, w, _ = alone.shape
    flat = float(np.median(grey[h // 2 - 20 : h // 2 + 20, w // 2 - 20 : w // 2 + 20]))
    dark = np.clip(1 - grey / flat, 0, 1)
    # The tray gives back less of the light than the grey it was rendered in: `give` of it.
    light = np.clip(give * (grey - flat) / (1 - flat), 0, 1)
    lit = light > dark
    on_tray = np.concatenate([np.repeat(lit.astype(np.float32), 3, axis=2), np.where(lit, light, dark)], axis=2)
    # Off the tray, what is left of the picture with the desk is the shadow on it.
    shadow = 1.25 * np.clip(whole[..., 3:4] - inside, 0, 1) / np.maximum(1 - inside, 1e-4)
    off_tray = np.concatenate([np.zeros_like(alone[..., :3]), np.clip(shadow, 0, 1)], axis=2)
    # Black with alpha a over white with alpha b, where the outline is half covered.
    a = off_tray[..., 3:4] * (1 - inside)
    b = on_tray[..., 3:4] * inside
    alpha = a + b
    rgb = np.where(alpha > 1e-5, on_tray[..., :3] * b / np.maximum(alpha, 1e-5), 0)
    return np.concatenate([rgb, alpha], axis=2), inside


def main():
    scene, tray, desk = build()
    picture, inside = shade(scene, desk, "tray")
    save(picture, "Tray-shade")

    rim("Tray-rim")
    rim("Tray-rim-jade", jade=True)


def rim(asset, jade=False):
    # The rim's light by itself, for a tray of any outline: a round tray is rendered, whose rim
    # faces every way, and read off along its radii. Across the picture is which way the rim
    # faces (0 to the right, a quarter down the screen, and so on round); down it is how far
    # from the rim's outer edge, from MARGIN outside it at the top to INNER inside it.
    half = ROUND + MARGIN
    scene, tray, desk = build(circle(ROUND), circle(ROUND - RIM), half, chamfer=4.6, jade=jade)
    picture, _ = shade(scene, desk, "round", 1.5 if jade else 0.55)
    # Premultiplied, so that it can be read between pixels.
    picture[..., :3] *= picture[..., 3:4]
    rows = (MARGIN + INNER) * SCALE
    turn = (np.arange(TURNS) + 0.5) / TURNS * 2 * pi
    away = MARGIN - (np.arange(rows) + 0.5) / SCALE          # outside the edge is positive
    r = (ROUND + away)[:, None] * SCALE
    x = half * SCALE + r * np.cos(turn)[None, :] - 0.5
    # The picture's rows run up from the bottom; the screen's y runs down.
    y = half * SCALE - r * np.sin(turn)[None, :] - 0.5
    x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int)
    fx, fy = (x - x0)[..., None], (y - y0)[..., None]
    n = picture.shape[0] - 1
    at = lambda yy, xx: picture[np.clip(yy, 0, n), np.clip(xx, 0, n)]
    read = (at(y0, x0) * (1 - fx) + at(y0, x0 + 1) * fx) * (1 - fy) + (at(y0 + 1, x0) * (1 - fx) + at(y0 + 1, x0 + 1) * fx) * fy
    alpha = read[..., 3:4]
    read[..., :3] = np.where(alpha > 1e-5, read[..., :3] / np.maximum(alpha, 1e-5), 0)
    # Across a tray this wide the lamps are not even: one side of its floor is lighter than the
    # other. That belongs to this tray, not to a rim, so the floor's own light (the innermost
    # reading) is taken out of all that lies on the tray, and its floor comes out flat.
    on = (away < 0)[:, None]
    signed = np.where(read[..., 0] > 0.5, read[..., 3], -read[..., 3])
    signed = np.where(on, signed - signed[-1:, :], signed)
    # One lamp's shadow ends hard across the side that faces down, which showed as a nick in every
    # lower corner. Round the rim its light only ever turns slowly: it is evened out along it.
    away_by = (np.arange(TURNS) + TURNS // 2) % TURNS - TURNS // 2
    weight = np.exp(-0.5 * (away_by / (TURNS / 30)) ** 2)
    signed = np.fft.irfft(np.fft.rfft(signed, axis=1) * np.fft.rfft(weight / weight.sum()), n=TURNS, axis=1)
    read = np.dstack([np.repeat((signed > 0).astype(np.float32)[..., None], 3, axis=2), np.abs(signed)[..., None]])
    # Rows are saved from the bottom up.
    save(read[::-1], asset)
    print(asset, read.shape, float(read[-3:, :, 3].max()))


if __name__ == "__main__":
    main()
