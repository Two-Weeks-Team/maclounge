"""Add the lounge room, props, room camera and lounge motions to a working copy of Terracotta A.

Run with the official Blender executable in background mode, on a copy of the approved A v1 file:

    Blender -b Art/Lounge/source/Terracotta-A.blend --python-exit-code 1 --python Art/Lounge/lounge_scene.py -- <output.blend>

The approved rig, face and the two approved actions are not changed; correct_character.py reshapes the body meshes
for the room. This script adds hind-leg IK controls so the same cat can stand and walk, and a room set with separate
props.
"""
from pathlib import Path
import math
import sys

import bpy
from mathutils import Vector, Matrix

OUT = Path(sys.argv[sys.argv.index("--") + 1])
if OUT.is_symlink() or OUT.exists():
    raise FileExistsError(f"Choose a new working copy path: {OUT}")
OUT = OUT.resolve()
scene = bpy.context.scene
rig = bpy.data.objects["Terracotta rig"]
arm = rig.data

# --------------------------------------------------------------------------------------------------- room geometry
ROOM_WIDTH = 5.2          # ortho width in Blender units, 1080 px
SPOTS = (-1.64, 0.0, 1.64)  # x of the three placement spots; the open box stays inside the room
PROP_LINE = 0.25          # y of the props
WALK_LINE = -0.95         # y where the cat walks, in front of the props
CUSHION_TOP = 0.34


def collection(name):
    item = bpy.data.collections.get(name) or bpy.data.collections.new(name)
    if item.name not in scene.collection.children:
        scene.collection.children.link(item)
    return item


ROOM = collection("04  Lounge room")
PROPS = collection("05  Lounge props")


def put(obj, dest):
    for c in list(obj.users_collection):
        c.objects.unlink(obj)
    dest.objects.link(obj)
    return obj


def mat(name, rgb, rough=.85, alpha=None):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (*rgb, 1)
    bsdf.inputs["Roughness"].default_value = rough
    m.diffuse_color = (*rgb, 1)
    return m


def textured(name, rgb, rough, scale, strength, kind="noise"):
    m = mat(name, rgb, rough)
    nt = m.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    coord = nt.nodes.new("ShaderNodeTexCoord")
    if kind == "weave":
        tex = nt.nodes.new("ShaderNodeTexWave")
        tex.inputs["Scale"].default_value = scale
        tex.inputs["Distortion"].default_value = 1.2
    else:
        tex = nt.nodes.new("ShaderNodeTexNoise")
        tex.inputs["Scale"].default_value = scale
        tex.inputs["Detail"].default_value = 6
    nt.links.new(coord.outputs["Object"], tex.inputs["Vector"])
    ramp = nt.nodes.new("ShaderNodeMixRGB")
    ramp.blend_type = "MULTIPLY"
    ramp.inputs["Fac"].default_value = strength
    ramp.inputs["Color1"].default_value = (*rgb, 1)
    nt.links.new(tex.outputs["Fac"] if "Fac" in tex.outputs else tex.outputs[0], ramp.inputs["Color2"])
    nt.links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])
    bump = nt.nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = .18
    nt.links.new(tex.outputs["Fac"] if "Fac" in tex.outputs else tex.outputs[0], bump.inputs["Height"])
    nt.links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])
    return m


def box(name, at, dims, material, bevel=0.0, segments=4, dest=ROOM):
    bpy.ops.mesh.primitive_cube_add(size=1, location=at)
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = dims
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    obj.data.materials.append(material)
    if bevel:
        b = obj.modifiers.new("Soft edges", "BEVEL")
        b.width, b.segments = bevel, segments
    for f in obj.data.polygons:
        f.use_smooth = True
    return put(obj, dest)


# Old preview set stays in the file but never renders in the lounge.
for name in ("Terracotta cushion", "Preview floor"):
    bpy.data.objects[name].hide_render = True
    bpy.data.objects[name].hide_viewport = True

floor_mat = textured("Lounge · pale oak floor", (.50, .385, .285), .78, 2.2, .22)
floor = box("Lounge · floor", (0, 2.0, -.05), (14, 12, .1), floor_mat)
# Plank seams run across the room as thin darker strips, matte.
seam = mat("Lounge · plank seam", (.36, .27, .19), .9)
for i in range(-12, 12):
    box(f"Lounge · plank seam {i+12:02}", (0, 2.6 - i * .38, .0005), (14, .012, .001), seam)
wall_mats = {
    "terracotta": textured("Lounge · warm gray plaster", (.60, .545, .49), .92, 1.4, .10),
    "sage": textured("Lounge · sage plaster", (.43, .50, .41), .92, 1.4, .10),
}
skirt_mats = {
    "terracotta": textured("Lounge · terracotta wainscot", (.47, .20, .115), .9, 3, .12),
    "sage": textured("Lounge · linen wainscot", (.63, .58, .50), .9, 3, .12),
}
for m in list(wall_mats.values()) + list(skirt_mats.values()):
    m.use_fake_user = True  # The theme not shown is kept in the file for the background renders.
wall = box("Lounge · back wall", (0, 2.65, 3), (14, .1, 6), wall_mats["terracotta"])
skirting = box("Lounge · wainscot", (0, 2.58, .45), (14, .06, .9), skirt_mats["terracotta"], bevel=.01)
rail = box("Lounge · wainscot rail", (0, 2.54, .92), (14, .09, .06), mat("Lounge · oak rail", (.45, .33, .22), .7), bevel=.015)
rug = box("Lounge · oat rug", (0, -.3, .012), (6.6, 2.5, .024), textured("Lounge · oat wool rug", (.60, .53, .45), .95, 18, .2, "weave"), bevel=.012)

# ------------------------------------------------------------------------------------------------------ the props
cushion_mat = textured("Lounge · terracotta linen", (.39, .13, .065), .93, 30, .16, "weave")
cushion = box("Prop · cushion", (0, PROP_LINE, CUSHION_TOP / 2), (1.5, 1.3, CUSHION_TOP), cushion_mat, bevel=.16, segments=8, dest=PROPS)
sub = cushion.modifiers.new("Puff", "SUBSURF")
sub.levels = sub.render_levels = 2
piping = bpy.data.objects.new("Prop · cushion piping", bpy.data.curves.new("piping", "CURVE"))

kraft = textured("Lounge · kraft board", (.55, .38, .22), .88, 40, .12)
kraft_in = textured("Lounge · kraft board inside", (.46, .31, .18), .9, 40, .12)
BOX_W, BOX_D, BOX_H, T = 1.46, 1.12, .80, .035
box_parts = {
    "back": box("Prop · box back wall", (0, PROP_LINE + BOX_D / 2, BOX_H / 2), (BOX_W, T, BOX_H), kraft, .006, 2, PROPS),
    "bottom": box("Prop · box bottom", (0, PROP_LINE, .02), (BOX_W, BOX_D, .03), kraft_in, .004, 2, PROPS),
    "left": box("Prop · box left wall", (-BOX_W / 2, PROP_LINE, BOX_H / 2), (T, BOX_D, BOX_H), kraft, .006, 2, PROPS),
    "right": box("Prop · box right wall", (BOX_W / 2, PROP_LINE, BOX_H / 2), (T, BOX_D, BOX_H), kraft, .006, 2, PROPS),
    "front": box("Prop · box front wall", (0, PROP_LINE - BOX_D / 2, BOX_H / 2), (BOX_W, T, BOX_H), kraft, .006, 2, PROPS),
}


def flap(name, hinge, size, axis, angle):
    obj = box(name, hinge, size, kraft, .004, 2, PROPS)
    # Rotate about the hinge edge.
    obj.data.transform(Matrix.Translation(Vector(axis[1])))
    obj.location = hinge
    obj.rotation_euler = axis[0](angle)
    return obj


box_parts["back flap"] = flap("Prop · box back flap", (0, PROP_LINE + BOX_D / 2, BOX_H), (BOX_W, T, .42),
                              (lambda a: (a, 0, 0), (0, 0, .21)), math.radians(-28))
box_parts["left flap"] = flap("Prop · box left flap", (-BOX_W / 2, PROP_LINE, BOX_H), (T, BOX_D * .96, .38),
                              (lambda a: (0, a, 0), (0, 0, .19)), math.radians(-24))
box_parts["right flap"] = flap("Prop · box right flap", (BOX_W / 2, PROP_LINE, BOX_H), (T, BOX_D * .96, .38),
                               (lambda a: (0, a, 0), (0, 0, .19)), math.radians(24))
for key, part in box_parts.items():
    # The bottom never shows in front of the cat, but it hides whatever of the cat is below the box floor.
    part["box_holdout"] = key in ("front", "left", "right", "left flap", "right flap", "bottom")
    part["box_layer"] = "front" if part.name.endswith(("front wall", "left wall", "right wall", "left flap", "right flap")) else "back"

yarn = textured("Lounge · sage yarn", (.36, .47, .35), .95, 55, .35, "weave")
bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=24, radius=.17, location=(0, PROP_LINE - .2, .17))
toy = put(bpy.context.object, PROPS)
toy.name = "Prop · yarn ball"
toy.data.materials.append(yarn)
for f in toy.data.polygons:
    f.use_smooth = True
curve = bpy.data.curves.new("Prop · yarn tail", "CURVE")
curve.dimensions = "3D"
curve.bevel_depth = .018
spline = curve.splines.new("BEZIER")
pts = [(.12, PROP_LINE - .25, .05), (.32, PROP_LINE - .34, .012), (.55, PROP_LINE - .28, .012)]
spline.bezier_points.add(len(pts) - 1)
for p, co in zip(spline.bezier_points, pts):
    p.co = co
    p.handle_left_type = p.handle_right_type = "AUTO"
tail = bpy.data.objects.new("Prop · yarn tail", curve)
tail.data.materials.append(yarn)
PROPS.objects.link(tail)


def blob(name, at, size, strength):
    """A soft contact shadow under a prop, rendered into its transparent layer."""
    bpy.ops.mesh.primitive_plane_add(size=1, location=(at[0], at[1], .004))
    obj = put(bpy.context.object, PROPS)
    obj.name = name
    obj.scale = (size[0], size[1], 1)
    m = bpy.data.materials.new(name + " material")
    m.use_nodes = True
    nt = m.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    shade = nt.nodes.new("ShaderNodeBsdfTransparent")
    dark = nt.nodes.new("ShaderNodeEmission")
    dark.inputs["Color"].default_value = (.03, .015, .01, 1)
    mix = nt.nodes.new("ShaderNodeMixShader")
    grad = nt.nodes.new("ShaderNodeTexGradient")
    grad.gradient_type = "SPHERICAL"
    coord = nt.nodes.new("ShaderNodeTexCoord")
    mapping = nt.nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (2, 2, 2)
    nt.links.new(coord.outputs["Object"], mapping.inputs["Vector"])
    nt.links.new(mapping.outputs["Vector"], grad.inputs["Vector"])
    curve_node = nt.nodes.new("ShaderNodeMath")
    curve_node.operation = "POWER"
    curve_node.inputs[1].default_value = 1.6
    nt.links.new(grad.outputs["Fac"], curve_node.inputs[0])
    gain = nt.nodes.new("ShaderNodeMath")
    gain.operation = "MULTIPLY"
    gain.inputs[1].default_value = strength
    nt.links.new(curve_node.outputs[0], gain.inputs[0])
    nt.links.new(gain.outputs[0], mix.inputs["Fac"])
    nt.links.new(shade.outputs[0], mix.inputs[1])
    nt.links.new(dark.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs["Surface"])
    m.surface_render_method = "BLENDED"
    obj.data.materials.append(m)
    return obj


blob("Prop · cushion shadow", (0, PROP_LINE), (1.9, 1.6), .55)
blob("Prop · box shadow", (0, PROP_LINE), (1.7, 1.35), .5)
blob("Prop · yarn shadow", (0, PROP_LINE - .2), (.55, .4), .5)

# ------------------------------------------------------------------------------------------------- camera, light
cam_data = bpy.data.cameras.new("Lounge · room camera")
cam_data.type = "ORTHO"
cam_data.ortho_scale = ROOM_WIDTH
cam_data.sensor_fit = "HORIZONTAL"
room_cam = bpy.data.objects.new("Lounge · room camera", cam_data)
ROOM.objects.link(room_cam)
room_cam.location = (0, -14, 8.6)
room_cam.rotation_euler = (Vector((0, .1, 1.62)) - room_cam.location).to_track_quat("-Z", "Y").to_euler()


def area(name, position, color, power, size, target=(0, 0, .6)):
    data = bpy.data.lights.new(name, "AREA")
    obj = bpy.data.objects.new(name, data)
    ROOM.objects.link(obj)
    obj.location = position
    obj.rotation_euler = (Vector(target) - obj.location).to_track_quat("-Z", "Y").to_euler()
    data.energy, data.shape, data.size, data.color = power, "DISK", size, color
    return obj


area("Lounge · window key", (-5.2, -3.6, 5.6), (1, .88, .74), 1500, 3.0)
area("Lounge · ceiling fill", (1.5, -2.5, 6.5), (.92, .94, 1), 420, 6)
area("Lounge · wall bounce", (3.8, 1.0, 2.0), (1, .86, .74), 120, 3, (0, 2.6, 1.5))

# ------------------------------------------------------------------------------------------- hind-leg IK controls
bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="EDIT")
eb = arm.edit_bones
for side, sign in (("L", 1), ("R", -1)):
    hock = eb[f"Hind paw.{side}"].head.copy()
    toes = eb[f"Hind paw.{side}"].tail.copy()
    t = eb.new(f"Hind paw target.{side}")
    t.head, t.tail = hock, toes
    t.parent = eb["Root"]
    t.use_deform = False
    k = eb.new(f"Knee guide.{side}")
    k.head, k.tail = Vector((.19 * sign, -.9, .45)), Vector((.19 * sign, -1.05, .45))
    k.parent = eb["Root"]
    k.use_deform = False
bpy.ops.object.mode_set(mode="OBJECT")
controls = next(c for c in arm.collections if c.name == "Controls")
for side in ("L", "R"):
    for name in (f"Hind paw target.{side}", f"Knee guide.{side}"):
        controls.assign(arm.bones[name])
    pb = rig.pose.bones[f"Hind paw target.{side}"]
    pb.rotation_mode = "XYZ"
    rig.pose.bones[f"Knee guide.{side}"].rotation_mode = "XYZ"
    shin = rig.pose.bones[f"Shin.{side}"]
    ik = shin.constraints.new("IK")
    ik.name = "Follow hind paw target"
    ik.target, ik.subtarget = rig, f"Hind paw target.{side}"
    ik.pole_target, ik.pole_subtarget = rig, f"Knee guide.{side}"
    ik.pole_angle = math.radians(-90)
    ik.chain_count = 2
    ik.use_stretch = False
    ik.iterations = 80
    keep = rig.pose.bones[f"Hind paw.{side}"].constraints.new("COPY_ROTATION")
    keep.name = "Keep hind paw level"
    keep.target, keep.subtarget = rig, f"Hind paw target.{side}"

# The character corrections for the room (see correct_character.py) reshape the meshes only.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import correct_character  # noqa: E402

correct_character.mesh()

scene["Lounge"] = {"room_width": ROOM_WIDTH, "spots": list(SPOTS), "prop_line": PROP_LINE,
                   "walk_line": WALK_LINE, "cushion_top": CUSHION_TOP}
scene.render.engine = "BLENDER_EEVEE"
scene.render.fps = 12
bpy.context.preferences.filepaths.save_version = 0
if OUT.is_symlink() or OUT.exists():
    raise FileExistsError(f"Working copy path is no longer free: {OUT}")
status = bpy.ops.wm.save_as_mainfile(filepath=str(OUT))
if "FINISHED" not in status or not OUT.is_file() or not OUT.stat().st_size:
    raise RuntimeError(f"Working scene was not saved to {OUT}: {status}")
print("LOUNGE_SCENE_SAVED", OUT)
