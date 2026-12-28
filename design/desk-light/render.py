"""Render the light that falls across the desk (特效：光影). See README.md.

Each picture is the shadow real things throw under a real sun: a window's bars, the leaves of a
bamboo outside it. Things far from the desk throw soft shadows and things near it sharp ones,
which is what a drawn shadow never has. The pictures are grey, white where the sun falls; the
app multiplies the desk by them.
"""

import random
from math import cos, pi, radians, sin
from pathlib import Path

import bmesh
import bpy
import numpy as np
from mathutils import Euler, Matrix, Vector

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskLight"
SIZE = 1280     # pixels a side
DESK = 100      # the square of desk the picture covers
# The sun: from the upper left, a little past noon, where the app's own light comes from.
SUN = Euler((radians(34), radians(-16), radians(-38)))
RAY = SUN.to_matrix() @ Vector((0, 0, -1))


def over(x, y, z):
    """The point at height `z` whose shadow falls on the desk at (x, y)."""
    return Vector((x, y, 0)) + RAY * (z / RAY.z)


def mesh_object(scene, name, bm):
    mesh = bpy.data.meshes.new(name)
    bm.to_mesh(mesh)
    bm.free()
    obj = bpy.data.objects.new(name, mesh)
    scene.collection.objects.link(obj)
    return obj


def slab(bm, x0, y0, x1, y1, matrix):
    bm.faces.new([bm.verts.new(matrix @ Vector(p)) for p in ((x0, y0, 0), (x1, y0, 0), (x1, y1, 0), (x0, y1, 0))])


def window(scene, w=50, h=70, bar=2.2, cols=3, rows=4, slats=0, deep=0.62, turn=0.45):
    """A wall with a window in it, standing well off the desk: `cols` panes by `rows`, or, with
    `slats`, a blind of that many slats let down in it, each `deep` of the way across to
    the next and turned by `turn` (0 is flat in the window, and its shadow as wide as itself)."""
    bm = bmesh.new()
    # The wall is laid flat above the desk and turned, the sun skews it the rest of the way.
    m = Matrix.Translation(over(-4, 2, 70)) @ Euler((radians(8), radians(-6), radians(24))).to_matrix().to_4x4()
    big = 600
    slab(bm, -big, -big, -w / 2, big, m)
    slab(bm, w / 2, -big, big, big, m)
    slab(bm, -w / 2, h / 2, w / 2, big, m)
    slab(bm, -w / 2, -big, w / 2, -h / 2, m)
    for i in range(1, cols):
        x = -w / 2 + w * i / cols
        slab(bm, x - bar / 2, -h / 2, x + bar / 2, h / 2, m)
    for j in range(1, rows):
        y = -h / 2 + h * j / rows
        slab(bm, -w / 2, y - bar / 2, w / 2, y + bar / 2, m)
    for k in range(slats):
        # A slat: as deep as the gap to the next, turned so the sun comes through between.
        y = -h / 2 + h * (k + 0.5) / slats
        across = h / slats * deep
        bm.faces.new([bm.verts.new(m @ Vector(p)) for p in (
            (-w / 2, y - across / 2, -across * turn), (w / 2, y - across / 2, -across * turn),
            (w / 2, y + across / 2, across * turn), (-w / 2, y + across / 2, across * turn))])
    return mesh_object(scene, "Window", bm)


# Leaves, each an outline from its stalk (0, 0) to its tip (1, 0), half its width 1 either way.
# A bamboo leaf is a blade, widest a third of the way along.
BLADE = [(0, 0), (0.12, 0.5), (0.34, 1), (0.62, 0.78), (0.86, 0.36), (1, 0), (0.86, -0.36), (0.62, -0.78), (0.34, -1), (0.12, -0.5)]
# A plain leaf, of a camphor or a ficus: an oval drawn out to a point.
OVAL = [(0, 0), (0.08, 0.42), (0.22, 0.82), (0.4, 1), (0.58, 0.9), (0.76, 0.56), (0.9, 0.22), (1, 0),
        (0.9, -0.22), (0.76, -0.56), (0.58, -0.9), (0.4, -1), (0.22, -0.82), (0.08, -0.42)]


def maple_outline():
    """A maple leaf: five lobes about the head of the stalk, each to a point, toothed between."""
    lobes = [(0, 1.0), (52, 0.92), (-52, 0.92), (112, 0.62), (-112, 0.62)]
    points = []
    for angle in range(-150, 151, 6):
        reach = 0.2
        for at, far in lobes:
            off = abs(angle - at)
            reach = max(reach, far * max(0, 1 - off / 26) ** 0.8 + 0.2)
        # Teeth along the lobes' sides.
        reach *= 1 + 0.06 * sin(radians(angle * 9))
        points.append((0.36 + 0.64 * reach * cos(radians(angle)) / 1.2, 1.25 * reach * sin(radians(angle)) / 1.2))
    return [(0, 0), (0.3, 0.03)] + points[::-1] + [(0.3, -0.03)]


MAPLE = maple_outline()


def leaf(bm, at, heading, pitch, length, width, outline=BLADE):
    m = Matrix.Translation(at) @ Euler((0, pitch, heading)).to_matrix().to_4x4()
    bm.faces.new([bm.verts.new(m @ Vector((x * length, y * width / 2, 0))) for x, y in outline])


def bamboo(scene, seed, stems, outline=BLADE, long=(12, 21), wide=(2.3, 3.6), fan=(3, 6), reaches=(6, 16), spaced=False):
    """Stems leaning in over the desk from outside the picture, in leaf: bamboo, or a branch of
    whatever tree has leaves of `outline`, so long and so wide, so many at the end of a twig, or,
    `spaced`, set one after another down the twig's length to either side, as broad leaves grow."""
    rng = random.Random(seed)
    bm = bmesh.new()
    for x, y, heading, height in stems:
        along = Vector((cos(heading), sin(heading), 0))
        across = Vector((-along.y, along.x, 0))
        for k in range(rng.randint(6, 8)):
            # A twig off the stem, and a fan of leaves at its end. Some hang nearer the desk
            # than others, and throw the sharper shadow.
            t = 10 + k * rng.uniform(12, 17)
            side = rng.choice((-1, 1))
            z = height * rng.uniform(0.45, 1.1)
            at = Vector((x, y, 0)) + along * t
            twig = heading + side * rng.uniform(0.5, 1.2)
            reach = rng.uniform(*reaches)
            end = at + Vector((cos(twig), sin(twig), 0)) * reach
            root, tip = over(at.x, at.y, height), over(end.x, end.y, z)
            bm_twig(bm, root, tip, 0.2)
            count = rng.randint(*fan)
            for i in range(count if spaced else 0):
                # Broad leaves would lie one over another in a fan: they alternate down the twig.
                u = (i + 1) / count
                way = twig + (0 if i == count - 1 else (-1) ** i * rng.uniform(0.9, 1.3))
                leaf(bm, root.lerp(tip, u), way, rng.uniform(0.05, 0.4), rng.uniform(*long), rng.uniform(*wide), outline)
            for _ in range(0 if spaced else count):
                leaf(bm, tip + Vector((rng.uniform(-1, 1), rng.uniform(-1, 1), 0)), twig + rng.uniform(-0.8, 0.8),
                     rng.uniform(0.05, 0.45), rng.uniform(*long), rng.uniform(*wide), outline)
        end = Vector((x, y, 0)) + along * 130
        bm_twig(bm, over(x, y, height), over(end.x, end.y, height), 0.38)
    return mesh_object(scene, "Bamboo", bm)


def bm_twig(bm, a, b, width):
    side = (b - a).cross(Vector((0, 0, 1))).normalized() * width
    bm.faces.new([bm.verts.new(p) for p in (a - side, a + side, b + side, b - side)])


def render(name, build, ambient, sun_angle, fade=None):
    """`fade` is for light that comes in at one corner and dies away across the desk: how far
    from the upper left to the lower right (0…1) it begins to fail, and where it is gone."""
    scene = bpy.data.scenes.new(name)
    bpy.context.window.scene = scene
    scene.world = bpy.data.worlds.new(name)
    scene.world.color = (0, 0, 0)

    bm = bmesh.new()
    slab(bm, -DESK, -DESK, DESK, DESK, Matrix.Identity(4))
    desk = mesh_object(scene, "Desk", bm)
    white = bpy.data.materials.new("White")
    white.diffuse_color = (0.8, 0.8, 0.8, 1)
    desk.data.materials.append(white)
    build(scene)
    # Only their shadows are in the picture.
    for obj in scene.objects:
        if obj is not desk:
            obj.visible_camera = False

    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy = 3
    sun.data.angle = radians(sun_angle)
    sun.rotation_euler = SUN
    scene.collection.objects.link(sun)

    camera = bpy.data.objects.new("Camera", bpy.data.cameras.new("Camera"))
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = DESK
    camera.location = (0, 0, 20)
    camera.data.clip_end = 30
    scene.collection.objects.link(camera)
    scene.camera = camera

    r = scene.render
    r.engine = "CYCLES"
    scene.cycles.samples = 400
    scene.cycles.use_denoising = True
    scene.cycles.max_bounces = 0
    r.resolution_x = r.resolution_y = SIZE
    r.resolution_percentage = 100
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "BW"
    scene.view_settings.view_transform = "Standard"
    scratch = Path(bpy.app.tempdir) / f"{name}.png"
    r.filepath = str(scratch)
    bpy.ops.render.render(scene=scene.name, write_still=True)

    image = bpy.data.images.load(str(scratch))
    image.colorspace_settings.name = "Non-Color"
    lit = np.array(image.pixels[:], dtype=np.float32).reshape(SIZE, SIZE, 4)[..., 0]
    lit = np.clip(lit / np.percentile(lit, 99.5), 0, 1)
    if fade:
        # Rows run from the bottom of the picture up.
        across, up = np.meshgrid(np.linspace(0, 1, SIZE), np.linspace(0, 1, SIZE))
        far = np.clip(((across + 1 - up) / 2 - fade[0]) / (fade[1] - fade[0]), 0, 1)
        lit = (lit * (1 - far * far * (3 - 2 * far))).astype(np.float32)
    # The room is never dark where the sun does not reach: `ambient` is how light it stays.
    grey = ambient + (1 - ambient) * lit
    out = bpy.data.images.new(name, SIZE, SIZE)
    out.colorspace_settings.name = "Non-Color"
    out.pixels.foreach_set(np.dstack([grey, grey, grey, np.ones_like(grey)]).ravel())
    folder = CATALOG / f"{name}.imageset"
    folder.mkdir(parents=True, exist_ok=True)
    out.filepath_raw = str(folder / f"{name}.jpg")
    out.file_format = "JPEG"
    scene.render.image_settings.quality = 88
    out.save()
    (folder / "Contents.json").write_text(
        '{\n  "images": [\n    {\n      "filename": "%s.jpg",\n      "idiom": "universal"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n' % name)
    print(name, "lit", float(lit.mean()))


def window_and_bamboo(scene):
    window(scene)
    bamboo(scene, 7, [(-60, 38, radians(-30), 120)])


ONLY = __import__("os").environ.get("LIGHTS", "").split(",") if __import__("os").environ.get("LIGHTS") else None
_render = render


def render(name, *args, **more):
    """`LIGHTS=Light-maple,Light-blinds` renders only those."""
    if ONLY is None or name in ONLY:
        _render(name, *args, **more)


BRANCHES = [(-60, 30, radians(-22), 44), (-58, -34, radians(24), 70), (30, 60, radians(-112), 56)]
render("Light-window", window_and_bamboo, 0.62, 2.2)
render("Light-window-tian", lambda scene: window(scene, w=58, h=58, bar=3.4, cols=2, rows=2), 0.62, 2.2)
render("Light-blinds", lambda scene: window(scene, w=260, h=180, cols=1, rows=1, slats=26, deep=0.54, turn=0), 0.62, 2.8, fade=(0.16, 0.66))
render("Light-maple", lambda scene: bamboo(scene, 11, BRANCHES, MAPLE, (11, 17), (11, 17), (2, 4)), 0.62, 2.6)
render("Light-broadleaf", lambda scene: bamboo(scene, 5, BRANCHES, OVAL, (8, 11), (4.2, 5.6), (3, 5), (40, 60), True), 0.62, 2.6)
render("Light-leaves", lambda scene: bamboo(scene, 3, [(-60, 30, radians(-22), 44), (-58, -34, radians(24), 70), (30, 60, radians(-112), 56)]), 0.62, 2.6)
CATALOG.mkdir(parents=True, exist_ok=True)
(CATALOG / "Contents.json").write_text('{\n  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n')
