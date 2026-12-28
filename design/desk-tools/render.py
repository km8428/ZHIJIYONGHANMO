"""Render the desk tools from the checked-in Blender projects. See README.md."""

from pathlib import Path

import bpy

HERE = Path(__file__).resolve().parent
CATALOG = HERE.parents[1] / "apps/ios/Hanmo/Assets.xcassets/DeskTools"


def strip_render_metadata(path):
    """Discard Blender's local file paths and render times without re-encoding pixels."""
    png = path.read_bytes()
    clean = bytearray(png[:8])
    offset = 8
    while offset < len(png):
        # Each chunk contains its length, type, payload and CRC.
        size = int.from_bytes(png[offset : offset + 4], "big")
        end = offset + 12 + size
        if png[offset + 4 : offset + 8] not in (b"tEXt", b"iTXt", b"zTXt", b"eXIf"):
            clean.extend(png[offset:end])
        offset = end
    path.write_bytes(clean)


def render(scene, asset, layer=""):
    path = CATALOG / f"{asset}.imageset" / f"{asset}.png"
    if not (path.parent / "Contents.json").is_file():
        raise ValueError(f"Missing image set for {asset}")
    for view in scene.view_layers:
        view.use = not layer or view.name == layer
    scene.render.filepath = str(path)
    bpy.ops.render.render(scene=scene.name, layer=layer, write_still=True)
    strip_render_metadata(path)


def image_set(asset):
    folder = CATALOG / f"{asset}.imageset"
    folder.mkdir(exist_ok=True)
    (folder / "Contents.json").write_text(
        '{\n  "images": [\n    {\n      "filename": "%s.png",\n      "idiom": "universal"\n    }\n  ],\n'
        '  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n' % asset
    )


def whole(scene):
    """Frame the tool from end to end, at the same pixels to a unit: for where it lies whole in
    the tray and does not run off the screen's edge."""
    from mathutils import Vector

    xs = [(o.matrix_world @ Vector(c)).x for o in scene.objects if o.type in ("MESH", "CURVE") for c in o.bound_box]
    per_unit = scene.render.resolution_x / scene.camera.data.ortho_scale
    # As much room past its end as it has before its tip.
    extent = max(xs) + min(xs)
    scene.camera.data.ortho_scale = extent
    scene.camera.location.x = extent / 2
    scene.render.resolution_x = round(extent * per_unit)
    print("whole", scene.name, scene.render.resolution_x, scene.render.resolution_y)


bpy.ops.wm.open_mainfile(filepath=str(HERE / "brushes.blend"))
for kind in ("xiaokai", "zhongkai", "dakai", "dou"):
    brush = bpy.data.scenes[kind]
    render(brush, f"Brush-{kind}", "Dry")
    render(brush, f"Brush-{kind}-ink", "Ink")
    whole(brush)
    for asset in (f"Brush-{kind}-whole", f"Brush-{kind}-whole-ink"):
        image_set(asset)
    render(brush, f"Brush-{kind}-whole", "Dry")
    render(brush, f"Brush-{kind}-whole-ink", "Ink")

bpy.ops.wm.open_mainfile(filepath=str(HERE / "eraser.blend"))
eraser = bpy.data.scenes["eraser"]
render(eraser, "Eraser")
whole(eraser)
image_set("Eraser-whole")
render(eraser, "Eraser-whole")
