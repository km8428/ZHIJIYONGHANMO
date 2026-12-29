"""Render the light a polished slab of jade gives back. See README.md.

    blender -b --python design/desk-jade/light.py

A slab lies under a window to its upper left. What is kept is only what its polish mirrors, white
on black: the app lays it over the stone. The polish was done by hand, and is not quite flat: the
window's edges waver in it.
"""
from math import atan, radians
from pathlib import Path

import bpy

OUT = Path(__file__).resolve().parents[2] / "apps/ios/Hanmo/Assets.xcassets/DeskSurfaces/Jade-gloss.imageset"

scene = bpy.data.scenes.new("gloss")
bpy.context.window.scene = scene
scene.world = bpy.data.worlds.new("Dark")
scene.world.color = (0, 0, 0)


def node(tree, kind, **values):
    made = tree.nodes.new(kind)
    for key, value in values.items():
        made.inputs[key.replace("_", " ")].default_value = value
    return made


stone = bpy.data.materials.new("Polish")
tree = stone.node_tree
tree.nodes.clear()
place = tree.nodes.new("ShaderNodeTexCoord")
wide = node(tree, "ShaderNodeTexNoise", Scale=2.6, Detail=1.0)
near = node(tree, "ShaderNodeTexNoise", Scale=13.0, Detail=2.0)
soft = node(tree, "ShaderNodeBump", Strength=1.0, Distance=0.0035)
fine = node(tree, "ShaderNodeBump", Strength=1.0, Distance=0.00035)
out = tree.nodes.new("ShaderNodeOutputMaterial")
link = lambda a, b: tree.links.new(a, b)
for noise, bump in ((wide, soft), (near, fine)):
    link(place.outputs["Object"], noise.inputs["Vector"])
    link(noise.outputs[0], bump.inputs["Height"])
link(soft.outputs["Normal"], fine.inputs["Normal"])
# The clear mirror of the polish, and under it the haze of a stone that is not glass.
clear = node(tree, "ShaderNodeBsdfAnisotropic", Roughness=0.15)
haze = node(tree, "ShaderNodeBsdfAnisotropic", Roughness=0.42)
both = node(tree, "ShaderNodeMixShader", Fac=0.38)
for shader in (clear, haze):
    link(fine.outputs["Normal"], shader.inputs["Normal"])
link(clear.outputs[0], both.inputs[1])
link(haze.outputs[0], both.inputs[2])
link(both.outputs[0], out.inputs["Surface"])

bpy.ops.mesh.primitive_plane_add(size=1.2)
slab = bpy.context.object
slab.data.materials.append(stone)

eye = bpy.data.objects.new("Eye", bpy.data.cameras.new("Eye"))
eye.location = (0, 0, 2.2)
eye.data.angle = 2 * atan(0.5 / 2.2)
scene.collection.objects.link(eye)
scene.camera = eye

# The window: mirrored about a quarter in from the left and the top.
lamp = bpy.data.lights.new("Window", "AREA")
lamp.shape = "RECTANGLE"
lamp.size, lamp.size_y = 0.62, 0.20
lamp.energy = 2.6
window = bpy.data.objects.new("Window", lamp)
window.location = (-0.47, 0.50, 2.2)
window.rotation_euler = (0, 0, radians(-34))
scene.collection.objects.link(window)

render = scene.render
render.engine = "CYCLES"
scene.cycles.samples = 128
scene.cycles.use_denoising = True
render.resolution_x = render.resolution_y = 768
render.image_settings.file_format = "JPEG"
render.image_settings.quality = 94
render.image_settings.color_mode = "RGB"
scene.view_settings.view_transform = "Standard"
OUT.mkdir(parents=True, exist_ok=True)
render.filepath = str(OUT / "Jade-gloss.jpg")
bpy.ops.render.render(scene=scene.name, write_still=True)
(OUT / "Contents.json").write_text('{\n  "images": [\n    {\n      "filename": "Jade-gloss.jpg",\n      "idiom": "universal"\n    }\n  ],\n  "info": {\n    "author": "xcode",\n    "version": 1\n  }\n}\n')
