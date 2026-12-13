"""Writes a copy of the approved character with only its scene data.

The window, file browser and recent-file state of the approved file name local folders, so the copy in this
repository keeps only the scenes and what they use, with the render path set relative to the file.

    Blender -b --factory-startup <approved Terracotta-A.blend> --python Art/Lounge/strip_source.py -- <out.blend>
"""
import sys

import bpy

out = sys.argv[sys.argv.index("--") + 1]
for scene in bpy.data.scenes:
    scene.render.filepath = "//frames/"
blocks = set(bpy.data.scenes) | {m for m in bpy.data.materials if m.use_fake_user} | set(bpy.data.texts)
bpy.data.libraries.write(out, blocks, path_remap="RELATIVE_ALL", compress=True)
print("SCRUBBED", len(blocks))
