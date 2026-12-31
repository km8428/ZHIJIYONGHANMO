"""Render the tufts of moss that grow on the strokes (特效：青苔). See README.md.

Every tuft is modelled, shoot by shoot and leaf by leaf, and lit from the upper left, where the
app's own light comes from. They go into one picture, `MossAtlas`, four across and four down,
on a clear ground; the app plants them along the strokes.
"""

import os
import random
from math import cos, pi, radians, sin, sqrt
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Euler, Matrix, Vector

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/MossAtlas.imageset"
COLS, ROWS = 4, 4
TILE = 256
# A tile is this many units across; the middle of a tuft's foot is `FOOT` of the way up it.
ACROSS = 2.6
FOOT = 0.3


def material(name, low, high, translucent=0.35):
    """Deep green at the foot and light at the tips, no two shoots quite the same green."""
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    n, l = m.node_tree.nodes, m.node_tree.links
    n.clear()
    out = n.new("ShaderNodeOutputMaterial")
    geo = n.new("ShaderNodeNewGeometry")
    info = n.new("ShaderNodeObjectInfo")
    split = n.new("ShaderNodeSeparateXYZ")
    span = n.new("ShaderNodeMapRange")
    span.inputs["From Min"].default_value = 0.0
    span.inputs["From Max"].default_value = 0.75
    ramp = n.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (*low, 1)
    ramp.color_ramp.elements[1].color = (*high, 1)
    hue = n.new("ShaderNodeHueSaturation")
    vary = n.new("ShaderNodeMapRange")
    vary.inputs["To Min"].default_value = 0.475
    vary.inputs["To Max"].default_value = 0.515
    value = n.new("ShaderNodeMapRange")
    value.inputs["To Min"].default_value = 0.85
    value.inputs["To Max"].default_value = 1.3
    diffuse = n.new("ShaderNodeBsdfPrincipled")
    diffuse.inputs["Roughness"].default_value = 0.6
    through = n.new("ShaderNodeBsdfTranslucent")
    mix = n.new("ShaderNodeMixShader")
    mix.inputs[0].default_value = translucent
    l.new(geo.outputs["Position"], split.inputs[0])
    l.new(split.outputs["Z"], span.inputs["Value"])
    l.new(span.outputs[0], ramp.inputs[0])
    l.new(ramp.outputs[0], hue.inputs["Color"])
    l.new(info.outputs["Random"], vary.inputs["Value"])
    l.new(info.outputs["Random"], value.inputs["Value"])
    l.new(vary.outputs[0], hue.inputs["Hue"])
    l.new(value.outputs[0], hue.inputs["Value"])
    l.new(hue.outputs[0], diffuse.inputs["Base Color"])
    l.new(hue.outputs[0], through.inputs["Color"])
    l.new(diffuse.outputs[0], mix.inputs[1])
    l.new(through.outputs[0], mix.inputs[2])
    l.new(mix.outputs[0], out.inputs["Surface"])
    return m


def leaf(bm, base, along, side, length, width, curl):
    """A pointed leaf, folded a little down its middle and curling away at the tip."""
    up = along.cross(side).normalized()
    rows = []
    for t, w in ((0.0, 0.45), (0.35, 1.0), (0.7, 0.62)):
        mid = base + along * (length * t) - up * (curl * length * t * t)
        rows.append([bm.verts.new(mid - side * (width * w / 2) + up * width * 0.16), bm.verts.new(mid),
                     bm.verts.new(mid + side * (width * w / 2) + up * width * 0.16)])
    tip = bm.verts.new(base + along * length - up * (curl * length))
    for a, b in zip(rows, rows[1:]):
        bm.faces.new((a[0], a[1], b[1], b[0]))
        bm.faces.new((a[1], a[2], b[2], b[1]))
    bm.faces.new((rows[-1][0], rows[-1][1], tip))
    bm.faces.new((rows[-1][1], rows[-1][2], tip))


def stem(bm, points, radius, sides=5):
    rings = []
    for i, p in enumerate(points):
        d = (points[min(i + 1, len(points) - 1)] - points[max(i - 1, 0)]).normalized()
        a = d.orthogonal().normalized()
        b = d.cross(a)
        rings.append([bm.verts.new(p + (a * cos(2 * pi * k / sides) + b * sin(2 * pi * k / sides)) * radius) for k in range(sides)])
    for r, s in zip(rings, rings[1:]):
        for k in range(sides):
            bm.faces.new((r[k], r[(k + 1) % sides], s[(k + 1) % sides], s[k]))


def finish(bm, name, *materials):
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    for m in materials:
        mesh.materials.append(m)
    for f in mesh.polygons:
        f.use_smooth = True
    return mesh


def shoot(rng, green, leaves=26, length=0.17, width=0.05):
    """One shoot of moss, a third of a unit tall: leaves in a spiral, a star at the top."""
    bm = bmesh.new()
    tall = 0.34
    stem(bm, [Vector((0, 0, tall * t)) for t in (0, 0.5, 1)], 0.011)
    for i in range(leaves):
        t = i / (leaves - 1)
        a = i * 2.39996 + rng.uniform(-0.2, 0.2)
        rise = radians(8 + 62 * t ** 2.2 + rng.uniform(-8, 8))
        out = Vector((cos(a), sin(a), 0))
        along = (out * cos(rise) + Vector((0, 0, 1)) * sin(rise)).normalized()
        side = Vector((-sin(a), cos(a), 0))
        leaf(bm, Vector((0, 0, tall * (0.12 + 0.88 * t))), along, side, length * rng.uniform(0.8, 1.1) * (1 - 0.35 * t),
             width * (1 - 0.25 * t), rng.uniform(0.1, 0.4))
    return finish(bm, "Shoot", green)


def put(scene, mesh, matrix):
    obj = bpy.data.objects.new(mesh.name, mesh)
    obj.matrix_world = matrix
    scene.collection.objects.link(obj)
    return obj


def cushion(scene, rng, shoots, wide, high, count, lean=0.9):
    """A cushion: shoots packed over a low dome, those at its rim lying outwards."""
    placed = []
    tries = 0
    while len(placed) < count and tries < count * 40:
        tries += 1
        r, a = sqrt(rng.random()), rng.uniform(0, 2 * pi)
        x, y = r * cos(a), r * sin(a)
        if any((x - p) ** 2 + (y - q) ** 2 < 0.5 / count for p, q in placed):
            continue
        placed.append((x, y))
        lump = 0.82 + 0.18 * sin(x * 4.1 + wide * 9) * cos(y * 3.3 + high * 7)
        top = high * sqrt(max(0.0, 1 - (0.94 * r) ** 2)) * lump * rng.uniform(0.85, 1.12)
        # Large for the cushion: on the sheet a tuft is a few dozen pixels, and its leaves are to be seen.
        size = rng.choice((rng.uniform(0.85, 1.15), rng.uniform(1.1, 1.6)))
        tilt = Vector((x * lean, y * lean, 1)).normalized()
        turn = tilt.to_track_quat("Z", "Y").to_matrix().to_4x4() @ Matrix.Rotation(rng.uniform(0, 2 * pi), 4, "Z")
        put(scene, rng.choice(shoots), Matrix.Translation((x * wide, y * wide * 0.7, max(top - 0.27 * size, -0.2))) @ turn @ Matrix.Scale(size, 4))
    return placed


def capsules(scene, rng, stalk, cap, count, wide, high):
    """Sporophytes: hair-thin stalks over the cushion, a nodding capsule on each."""
    for _ in range(count):
        bm = bmesh.new()
        x, y = rng.uniform(-0.6, 0.6) * wide, rng.uniform(-0.4, 0.3) * wide
        bend, tall = rng.uniform(-0.22, 0.22), high + rng.uniform(0.45, 0.85)
        points = [Vector((x + bend * t * t, y, high * 0.5 + (tall - high * 0.5) * t)) for t in np.linspace(0, 1, 9)]
        stem(bm, points, 0.014)
        put(scene, finish(bm, "Stalk", stalk), Matrix.Identity(4))
        bm = bmesh.new()
        bmesh.ops.create_uvsphere(bm, u_segments=12, v_segments=8, radius=1)
        nod = Euler((0, radians(35 if bend > 0 else -35), 0)).to_matrix().to_4x4()
        put(scene, finish(bm, "Capsule", cap), Matrix.Translation(points[-1]) @ nod @ Matrix.Diagonal((0.036, 0.036, 0.08, 1)))


def sprout(scene, rng, green, count, high):
    """A seedling that has found a footing: two or three thin stems with round leaves."""
    for i in range(count):
        bm = bmesh.new()
        lean = (i - (count - 1) / 2) * 0.32 + rng.uniform(-0.08, 0.08)
        tall = high + rng.uniform(0.34, 0.66)
        points = [Vector((0.08 * lean + lean * t ** 1.6 * 0.8, -0.05, high * 0.4 + (tall - high * 0.4) * t)) for t in np.linspace(0, 1, 8)]
        stem(bm, points, 0.014)
        for k in range(3, 8):
            for s in ((-1, 1) if k < 7 else (0,)):
                along = Vector((s * 0.9, -0.35 + rng.uniform(-0.2, 0.2), 0.55 if s else 1)).normalized()
                side = along.cross(Vector((0, -1, 0.35))).normalized()
                leaf(bm, points[k], along, side, 0.2 * (1.3 - 0.09 * k), 0.06, 0.35)
        put(scene, finish(bm, "Sprout", green), Matrix.Identity(4))


def flowers(scene, rng, green, petal, heart, count, high):
    """The smallest of white flowers, five petals, on stalks as thin as hair."""
    for i in range(count):
        x = (i - (count - 1) / 2) * 0.42 + rng.uniform(-0.1, 0.1)
        tall = high + rng.uniform(0.2, 0.5)
        bm = bmesh.new()
        points = [Vector((x * (0.5 + 0.5 * t), -0.1, high * 0.4 + (tall - high * 0.4) * t)) for t in np.linspace(0, 1, 6)]
        stem(bm, points, 0.012)
        put(scene, finish(bm, "Stalk", green), Matrix.Identity(4))
        face = Matrix.Translation(points[-1]) @ Euler((radians(48), radians(rng.uniform(-25, 25)), rng.uniform(0, 1))).to_matrix().to_4x4()
        bm = bmesh.new()
        for k in range(5):
            a = 2 * pi * k / 5
            out = Vector((cos(a), sin(a), 0.22)).normalized()
            leaf(bm, out * 0.02, out, Vector((-sin(a), cos(a), 0)), 0.135, 0.12, -0.05)
        put(scene, finish(bm, "Petals", petal), face)
        bm = bmesh.new()
        bmesh.ops.create_uvsphere(bm, u_segments=10, v_segments=6, radius=0.034)
        put(scene, finish(bm, "Heart", heart), face @ Matrix.Translation((0, 0, 0.03)))


def blossoms(scene, rng, green, petal, heart, spots, petals, size, wide):
    """Flowers by themselves, to stand in among the moss: `spots` are where, how tall and how large."""
    for x, tall, scale in spots:
        bm = bmesh.new()
        points = [Vector((x * (0.35 + 0.65 * t ** 1.5), 0, tall * t)) for t in np.linspace(0, 1, 9)]
        stem(bm, points, 0.019)
        for k, s in ((3, -1), (4, 1)):
            along = Vector((s * 0.8, -0.3, 0.7)).normalized()
            leaf(bm, points[k], along, along.cross(Vector((0, -1, 0.3))).normalized(), 0.2 * scale, 0.075, 0.3)
        put(scene, finish(bm, "Stalk", green), Matrix.Identity(4))
        # Turned to whoever looks, each a little its own way.
        face = Matrix.Translation(points[-1]) @ Euler((radians(rng.uniform(42, 62)), radians(rng.uniform(-24, 24)), rng.uniform(0, 1))).to_matrix().to_4x4()
        bm = bmesh.new()
        for k in range(petals):
            a = 2 * pi * (k + rng.uniform(-0.06, 0.06)) / petals
            out = Vector((cos(a), sin(a), 0.3)).normalized()
            leaf(bm, out * 0.03, out, Vector((-sin(a), cos(a), 0)), size * scale * rng.uniform(0.92, 1.08), wide * scale, 0.14)
        put(scene, finish(bm, "Petals", petal), face)
        bm = bmesh.new()
        bmesh.ops.create_uvsphere(bm, u_segments=12, v_segments=8, radius=size * scale * 0.24)
        put(scene, finish(bm, "Heart", heart), face @ Matrix.Translation((0, 0, 0.045)) @ Matrix.Diagonal((1, 1, 0.6, 1)))


def tile(index):
    rng = random.Random(100 + index)
    scene = bpy.data.scenes.new(f"Tile{index}")
    green = material("Moss", (0.022, 0.13, 0.022), (0.17, 0.60, 0.07), 0.45)
    bright = material("Young", (0.05, 0.24, 0.025), (0.46, 0.86, 0.12), 0.55)
    shoots = [shoot(rng, green, leaves=rng.randint(17, 22), width=0.058) for _ in range(4)] + [shoot(rng, bright, leaves=18, width=0.058) for _ in range(3)]
    stalk = material("Stalk", (0.16, 0.05, 0.015), (0.42, 0.15, 0.04), 0.2)
    cap = material("Capsule", (0.3, 0.14, 0.03), (0.46, 0.24, 0.06), 0.1)
    petal = material("Petal", (0.5, 0.52, 0.5), (0.56, 0.57, 0.54), 0.3)
    heart = material("Heart", (0.55, 0.24, 0.01), (0.6, 0.28, 0.015), 0.1)
    violet = material("Violet", (0.22, 0.10, 0.50), (0.30, 0.17, 0.56), 0.3)
    butter = material("Butter", (0.55, 0.33, 0.01), (0.60, 0.42, 0.03), 0.3)
    # wide, high, how many shoots. The first row lie low, the second stand up in a dome.
    if index >= 12:
        (petal_, heart_, spots, petals, size, broad) = (
            (petal, heart, ((-0.42, 0.72, 0.95), (0.06, 1.02, 1.1), (0.46, 0.62, 0.8)), 5, 0.25, 0.2),
            (violet, heart, ((-0.3, 0.92, 1.05), (0.3, 0.66, 0.9)), 5, 0.25, 0.19),
            (butter, heart, ((-0.36, 0.6, 0.85), (0.1, 0.94, 1.0), (0.5, 0.74, 0.8)), 5, 0.21, 0.19),
            (petal, heart, ((-0.2, 0.96, 1.1), (0.36, 0.68, 0.9)), 11, 0.27, 0.095))[index - 12]
        blossoms(scene, rng, bright, petal_, heart_, spots, petals, size, broad)
    elif index < 4:
        wide, high = ((0.78, 0.3), (0.64, 0.25), (0.76, 0.2), (0.48, 0.26))[index]
    elif index < 8:
        wide, high = ((0.7, 0.52), (0.6, 0.6), (0.74, 0.44), (0.46, 0.5))[index - 4]
    else:
        wide, high = ((0.62, 0.4), (0.54, 0.32), (0.46, 0.28), (0.5, 0.26))[index - 8]
    if index < 12:
        cushion(scene, rng, shoots, wide, high, int(135 * wide ** 1.4) + 18)
    if index == 8:
        capsules(scene, rng, stalk, cap, 7, wide, high)
    if index == 9:
        capsules(scene, rng, stalk, cap, 4, wide, high)
    if index == 10:
        sprout(scene, rng, bright, 3, high)
    if index == 11:
        flowers(scene, rng, bright, petal, heart, 3, high)

    scene.world = bpy.data.worlds.new("World")
    scene.world.use_nodes = True
    sky = scene.world.node_tree.nodes.get("Background") or scene.world.node_tree.nodes.new("ShaderNodeBackground")
    sky.inputs[0].default_value = (0.86, 0.93, 1, 1)
    # Plenty of it: in the shade the moss is still green, and not black.
    sky.inputs[1].default_value = 1.15
    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy = 4.2
    sun.data.color = (1, 0.95, 0.86)
    sun.data.angle = radians(6)
    # From the upper left, and from in front of the sheet.
    sun.matrix_world = Vector((-0.6, -0.55, 0.85)).to_track_quat("Z", "Y").to_matrix().to_4x4()
    scene.collection.objects.link(sun)

    camera = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = ACROSS
    rise = radians(24)
    look = Vector((0, -cos(rise), sin(rise)))
    camera.matrix_world = Matrix.Translation(Vector((0, 0, 0)) + look * 10 + Vector((0, sin(rise), cos(rise))) * (ACROSS * (0.5 - FOOT))) \
        @ look.to_track_quat("Z", "Y").to_matrix().to_4x4()
    scene.collection.objects.link(camera)
    scene.camera = camera

    r = scene.render
    r.engine = "CYCLES"
    scene.cycles.samples = 64
    scene.cycles.device = "GPU"
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = 6
    r.film_transparent = True
    r.resolution_x = r.resolution_y = TILE * 2
    r.resolution_percentage = 100
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA"
    r.image_settings.color_depth = "16"
    scene.view_settings.view_transform = "Standard"
    scratch = Path(bpy.app.tempdir) / f"moss{index}.png"
    r.filepath = str(scratch)
    bpy.ops.render.render(scene=scene.name, write_still=True)
    image = bpy.data.images.load(str(scratch))
    image.colorspace_settings.name = "Non-Color"
    px = np.array(image.pixels[:], dtype=np.float32).reshape(TILE * 2, TILE * 2, 4)
    # Halved with the colour weighted by its cover, so that no dark fringe comes in from the clear.
    px[..., :3] *= px[..., 3:]
    px = px.reshape(TILE, 2, TILE, 2, 4).mean(axis=(1, 3))
    px[..., :3] /= np.maximum(px[..., 3:], 1e-4)
    # Softer than it comes out of the light, as bright as it was, and a little to the yellow, so that
    # it stays the green of spring. The flowers keep more of their colour.
    grey = px[..., :3] @ np.array([0.3, 0.59, 0.11], dtype=np.float32)
    px[..., :3] = grey[..., None] + (px[..., :3] - grey[..., None]) * (0.92 if index >= 12 else 0.84)
    if index < 12:
        px[..., :3] *= np.array([1.07, 1.0, 0.92], dtype=np.float32)
    # Nothing touches the tile's edge: one tile is not to show in the next.
    edge = np.minimum.reduce(np.meshgrid(*[np.minimum(np.arange(TILE), np.arange(TILE)[::-1])] * 2))
    px[..., 3] *= np.clip((edge - 3) / 5, 0, 1)
    print("tile", index, "touches the edge:", bool((px[..., 3][edge < 9] > 0.05).any()))
    return px


prefs = bpy.context.preferences.addons["cycles"].preferences
prefs.compute_device_type = "METAL"
prefs.get_devices()
for device in prefs.devices:
    device.use = device.type == "METAL"

atlas = np.zeros((ROWS * TILE, COLS * TILE, 4), dtype=np.float32)
only = [int(i) for i in os.environ.get("TILES", "").split(",") if i]
for i in only or range(COLS * ROWS):
    # Rows run from the bottom of a picture up; the first tile is at the top left.
    x, y = i % COLS * TILE, (ROWS - 1 - i // COLS) * TILE
    atlas[y:y + TILE, x:x + TILE] = tile(i)
out = bpy.data.images.new("MossAtlas", COLS * TILE, ROWS * TILE, alpha=True)
out.colorspace_settings.name = "Non-Color"
out.alpha_mode = "STRAIGHT"
out.pixels.foreach_set(np.clip(atlas, 0, 1).ravel())
folder = Path(os.environ["OUT"]) if os.environ.get("OUT") else CATALOG
folder.mkdir(parents=True, exist_ok=True)
out.filepath_raw = str(folder / "MossAtlas.png")
out.file_format = "PNG"
out.save()
if folder == CATALOG:
    (folder / "Contents.json").write_text(
        '{\n  "images": [\n    {\n      "filename": "MossAtlas.png",\n      "idiom": "universal"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n')
