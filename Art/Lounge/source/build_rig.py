"""Build the editable, scene-independent A character source in Blender."""

from pathlib import Path
import math
import sys

import bpy
from mathutils import Vector

if not bpy.app.background or "--" not in sys.argv:
    raise SystemExit("Run in background mode with -- <new-output-directory>")
arguments = sys.argv[sys.argv.index("--") + 1:]
if len(arguments) != 1 or not arguments[0].strip():
    raise SystemExit("Specify one new output directory after --")

# Reserve a fresh directory before changing the scene. This also rejects
# existing directories and dangling symlinks without following the final link.
OUTPUT = Path(arguments[0]).absolute()
OUTPUT.mkdir(mode=0o700)
sys.path.insert(0, str(Path(__file__).resolve().parent))
from create_head import build_head


def material(name, rgb, roughness=0.66):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*rgb, 1)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    bsdf.inputs["Base Color"].default_value = (*rgb, 1)
    bsdf.inputs["Roughness"].default_value = roughness
    return mat


MATERIAL = {
    label: material(name, rgb, roughness) for label, name, rgb, roughness in (
        ("cream", "Oat milk fur", (.69, .565, .447), .72),
        ("taupe", "Warm gray coat", (.36, .272, .208), .72),
        ("dark", "Charcoal points", (.115, .079, .060), .70),
        ("ivory", "Ivory mittens and ruff", (.88, .777, .639), .71),
        ("blue", "Muted blue irises", (.115, .27, .35), .38),
        ("nose", "Soft charcoal nose", (.065, .041, .033), .63),
    )
}


def collection(name):
    item = bpy.data.collections.new(name)
    bpy.context.scene.collection.children.link(item)
    return item


character = collection("01  Terracotta · character")
set_assets = collection("02  Preview sets")
lights = collection("03  Preview lighting")


def move_to(obj, dest):
    for existing in list(obj.users_collection):
        existing.objects.unlink(obj)
    dest.objects.link(obj)


def smooth(mesh):
    for face in mesh.polygons:
        face.use_smooth = True


def sphere(name, location, scale, surface, group=character):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=40, ring_count=24, location=location)
    obj = bpy.context.object
    obj.name = name
    obj.scale = scale
    obj.data.materials.append(surface)
    smooth(obj.data)
    move_to(obj, group)
    return obj


armature = bpy.data.armatures.new("Terracotta skeleton")
rig = bpy.data.objects.new("Terracotta rig", armature)
character.objects.link(rig)
rig.show_in_front = True
rig["Blink"] = 0.0
rig.id_properties_ui("Blink").update(min=0.0, max=1.0)
rig["Help"] = "Pose Mode: move either Forepaw target with G. Select a clip in the Action Editor."
bpy.context.view_layer.objects.active = rig
rig.select_set(True)
bpy.ops.object.mode_set(mode="EDIT")
controls, deformers = [], []


def bone(name, head, tail, parent=None, control=False, connected=False):
    b = armature.edit_bones.new(name)
    b.head, b.tail = head, tail
    b.use_deform = not control
    b.use_connect = connected
    if parent:
        b.parent = armature.edit_bones[parent]
        b.use_connect = connected
    (controls if control else deformers).append(name)


bone("Root", (0, .25, .02), (0, .25, .32), control=True)
bone("Pelvis", (0, .32, .62), (0, .03, .84), "Root")
bone("Chest", (0, -.13, .99), (0, -.36, 1.32), "Root")
bone("Neck", (0, -.36, 1.27), (0, -.46, 1.57), "Chest")
bone("Head", (0, -.50, 1.63), (0, -.76, 1.72), "Neck")
front_legs, hind_legs = {}, {}
for side, sign in (("L", 1), ("R", -1)):
    shoulder = (.225 * sign, -.36, 1.125)
    elbow = (.255 * sign, -.255, .65)
    wrist = (.255 * sign, -.68, .155)
    toes = (.255 * sign, -.855, .107)
    front_legs[side] = [shoulder, elbow, wrist, (.255 * sign, -.902, .104)]
    bone(f"Upper foreleg.{side}", shoulder, elbow, "Chest")
    bone(f"Lower foreleg.{side}", elbow, wrist, f"Upper foreleg.{side}", connected=True)
    bone(f"Front paw.{side}", wrist, toes, f"Lower foreleg.{side}", connected=True)
    bone(f"Forepaw target.{side}", wrist, toes, "Root", control=True)
    bone(f"Elbow guide.{side}", (.28 * sign, .65, .78), (.28 * sign, .80, .78), "Root", control=True)
    hip = (.32 * sign, .37, .71)
    knee = (.39 * sign, .03, .39)
    hock = (.32 * sign, .38, .16)
    rear_toes = (.32 * sign, .10, .10)
    hind_legs[side] = [hip, knee, hock]
    bone(f"Thigh.{side}", hip, knee, "Pelvis")
    bone(f"Shin.{side}", knee, hock, f"Thigh.{side}", connected=True)
    bone(f"Hind paw.{side}", hock, rear_toes, f"Shin.{side}", connected=True)

tail_points = [(0, .61, .58), (.31, .75, .38), (.53, .50, .23),
               (.60, .12, .15), (.43, -.31, .13), (.30, -.48, .16)]
for i, (start, end) in enumerate(zip(tail_points, tail_points[1:])):
    bone(f"Tail {i+1}", start, end, f"Tail {i}" if i else "Pelvis", connected=bool(i))

bpy.ops.object.mode_set(mode="OBJECT")

control_collection = armature.collections.new("Controls")
deform_collection = armature.collections.new("Deformation bones")
for name in controls:
    b = armature.bones[name]
    control_collection.assign(b)
    b.color.palette = "THEME04" if name.startswith("Forepaw") else "THEME03"
for name in deformers:
    deform_collection.assign(armature.bones[name])
for pb in rig.pose.bones:
    pb.rotation_mode = "XYZ"
    pb.ik_stretch = 0.0

for side, sign in (("L", 1), ("R", -1)):
    lower = rig.pose.bones[f"Lower foreleg.{side}"]
    solver = lower.constraints.new("IK")
    solver.name = "Follow forepaw target"
    solver.target, solver.subtarget = rig, f"Forepaw target.{side}"
    solver.pole_target, solver.pole_subtarget = rig, f"Elbow guide.{side}"
    solver.pole_angle = math.radians(90)
    solver.chain_count = 2
    solver.use_stretch = False
    solver.iterations = 80
    paw = rig.pose.bones[f"Front paw.{side}"]
    rotate = paw.constraints.new("COPY_ROTATION")
    rotate.name = "Keep paw aligned with target"
    rotate.target, rotate.subtarget = rig, f"Forepaw target.{side}"

# Wire shapes keep the paw controls easy to pick even with meshes in front.
def control_shape(name, vertices, edges):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vertices, edges, [])
    obj = bpy.data.objects.new(name, mesh)
    obj.use_fake_user = True
    return obj


ring = control_shape("Forepaw control ring",
                     [(math.cos(i*math.tau/24), 0, math.sin(i*math.tau/24)) for i in range(24)],
                     [(i, (i+1)%24) for i in range(24)])
for side in ("L", "R"):
    goal = rig.pose.bones[f"Forepaw target.{side}"]
    goal.custom_shape = ring
    goal.custom_shape_scale_xyz = (.78, .78, .78)


def attach(obj, to):
    bpy.context.view_layer.update()
    world = obj.matrix_world.copy()
    obj.parent, obj.parent_type, obj.parent_bone = rig, "BONE", to
    obj.matrix_world = world
    return obj


def skin(obj, weight_at):
    bpy.context.view_layer.update()
    obj.data.transform(obj.matrix_world)
    from mathutils import Matrix
    obj.matrix_world = Matrix.Identity(4)
    groups = {}

    for vertex in obj.data.vertices:
        for label, weight in weight_at(vertex.co):
            if weight <= 0.00001:
                continue
            if label not in groups:
                groups[label] = obj.vertex_groups.new(name=label)
            groups[label].add([vertex.index], weight, "REPLACE")
    obj.parent = rig
    modifier = obj.modifiers.new("Terracotta skin", "ARMATURE")
    modifier.object = rig
    modifier.use_deform_preserve_volume = True
    return obj


def rib_weight(co):
    amount = max(0, min(1, (.36 - co.y) / .68))
    amount = amount * amount * (3 - 2*amount)
    return [("Chest", amount), ("Pelvis", 1-amount)]


skin(sphere("Coat · torso", (0, .14, .89), (.49, .69, .60), MATERIAL["cream"]), rib_weight)
attach(sphere("Coat · folded haunch", (0, .47, .58), (.48, .47, .50), MATERIAL["taupe"]), "Pelvis")
ruff = sphere("Ruff · continuous ivory contour", (0, -.43, 1.28), (.415, .31, .39), MATERIAL["ivory"])
for vertex in ruff.data.vertices:
    q = vertex.co
    forward = max(0, -q.y)
    lower = max(0, -q.z)
    theta = math.atan2(q.z + .08, q.x)
    tuft = .17 + .14 * math.cos(7*theta + 3*q.z + .38)
    q.z -= tuft * forward * (lower+.25)
    q.y -= (.13 + .07 * math.cos(7*theta + 3*q.z)) * lower * forward
attach(ruff, "Chest")


# Silhouette, not strand fur, stays readable at the status-apple scale.
def tube(name, points, rings, weights_at, surfaces, coat_colors=None):
    coords, polygons, vertex_weights = [], [], []
    points = list(map(Vector, points))
    ring_vertices = 20
    for k, (segment, fraction, radius, depth) in enumerate(rings):
        center = points[segment].lerp(points[segment+1], fraction)
        direction = (points[segment+1]-points[segment]).normalized()
        if fraction == 0 and segment > 0:
            direction = (direction+(points[segment]-points[segment-1]).normalized()).normalized()
        across = Vector((1, 0, 0)) - direction*direction.x
        if across.length < .05:
            across = Vector((0, 0, 1)) - direction*direction.z
        across.normalize()
        normal = direction.cross(across).normalized()
        for q in range(ring_vertices):
            theta = q*math.tau/ring_vertices
            coords.append(center + across*radius*math.cos(theta) + normal*depth*math.sin(theta))
            vertex_weights.append(weights_at(segment, fraction))
            if k:
                start = (k-1)*ring_vertices
                nxt = (q+1)%ring_vertices
                polygons.append((start+q, start+nxt, start+nxt+ring_vertices, start+q+ring_vertices))
    polygons.extend((tuple(reversed(range(ring_vertices))),
                     tuple(range(len(coords)-ring_vertices, len(coords)))))
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(coords, [], polygons)
    mesh.update()
    for mat in surfaces:
        mesh.materials.append(mat)
    if coat_colors:
        color = mesh.color_attributes.new(name="Coat", type="FLOAT_COLOR", domain="POINT")
        for vertex, datum in zip(mesh.vertices, color.data):
            datum.color = coat_colors[vertex.index // ring_vertices]
    smooth(mesh)
    obj = bpy.data.objects.new(name, mesh)
    character.objects.link(obj)
    groups = {}
    for idx, entries in enumerate(vertex_weights):
        for label, weight in entries:
            if weight <= 0:
                continue
            if label not in groups:
                groups[label] = obj.vertex_groups.new(name=label)
            groups[label].add([idx], weight, "REPLACE")
    obj.parent = rig
    mod = obj.modifiers.new("Skin · preserve joint volume", "ARMATURE")
    mod.object = rig
    mod.use_deform_preserve_volume = True
    sub = obj.modifiers.new("Smooth contours", "SUBSURF")
    sub.levels = 2
    return obj


def foreleg_weights(side):
    bones = [f"Upper foreleg.{side}", f"Lower foreleg.{side}", f"Front paw.{side}"]

    def weights(segment, fraction):
        if fraction < .30 and segment > 0:
            amount = .5 + fraction/.60
            return [(bones[segment-1], 1-amount), (bones[segment], amount)]
        if fraction > .70 and segment < len(bones)-1:
            amount = (fraction-.70)/.60
            return [(bones[segment], 1-amount), (bones[segment+1], amount)]
        return [(bones[segment], 1)]
    return weights


leg_coat = material("Foreleg coat · per-vertex color", (.35, .27, .21), .73)
leg_nodes = leg_coat.node_tree
color_attribute = leg_nodes.nodes.new("ShaderNodeVertexColor")
color_attribute.layer_name = "Coat"
leg_nodes.links.new(color_attribute.outputs["Color"], leg_nodes.nodes.get("Principled BSDF").inputs["Base Color"])
taupe = Vector((.36, .272, .208, 1))
dark = Vector((.116, .084, .070, 1))
ivory = Vector((.88, .777, .639, 1))
leg_colors = [taupe, taupe, taupe.lerp(dark,.65), dark, dark, dark, dark,
              dark.lerp(ivory,.18), dark.lerp(ivory,.8), ivory, ivory, ivory]
for side, sign in (("L", 1), ("R", -1)):
    leg_rings = [(0, 0, .155, .185), (0, .25, .145, .14), (0, .58, .113, .11),
                 (0, .84, .097, .09), (1, 0, .091, .085), (1, .28, .083, .078),
                 (1, .66, .077, .070), (2, 0, .077, .069), (2, .24, .092, .074),
                 (2, .54, .103, .070), (2, .85, .081, .057), (2, 1, .009, .009)]
    tube(f"Coat · front leg {side}", front_legs[side], leg_rings,
         foreleg_weights(side), [leg_coat], leg_colors)
    attach(sphere(f"Coat · folded rear leg {side}", (.342*sign, .242, .38),
                  (.229, .34, .349), MATERIAL["taupe"]), f"Thigh.{side}")
    attach(sphere(f"Folded hind paw {side}", (.292*sign, .308, .082),
                  (.098, .141, .068), MATERIAL["taupe"]), f"Hind paw.{side}")

tail_rings = [(0, 0, .106, .106), (0, .54, .15, .147),
              (1, 0, .18, .164), (1, .50, .195, .17),
              (2, 0, .194, .163), (2, .50, .18, .154),
              (3, 0, .161, .137), (3, .60, .133, .113),
              (4, 0, .098, .092), (4, .70, .055, .053), (4, 1, .012, .011)]


def tail_weights(segment, fraction):
    last = max(1, segment)
    primary = segment + 1
    following = min(5, segment+2)
    if fraction < .33 and primary != last:
        mix = .45*(1-fraction/.33)
        return [(f"Tail {last}", mix), (f"Tail {primary}", 1-mix)]
    if fraction > .67 and primary != following:
        mix = .45*(fraction-.67)/.33
        return [(f"Tail {primary}", 1-mix), (f"Tail {following}", mix)]
    return [(f"Tail {primary}", 1)]


tube("Coat · wrapped plume tail", tail_points, tail_rings, tail_weights, [MATERIAL["taupe"]])
head_objects, blinking_eyes = build_head(MATERIAL)
for obj in head_objects:
    move_to(obj, character)
    bpy.context.view_layer.update()
    attach(obj, "Head")
for obj in blinking_eyes:
    blink = obj.data.shape_keys.key_blocks["Blink"]
    driver = blink.driver_add("value").driver
    variable = driver.variables.new()
    variable.name = "blink_amount"
    variable.targets[0].id = rig
    variable.targets[0].data_path = '["Blink"]'
    driver.expression = "blink_amount"


def position_in_rig(name, coords):
    pb = rig.pose.bones[name]
    rest = pb.bone.matrix_local
    pb.location = rest.to_3x3().inverted() @ (Vector(coords) - rest.translation)


def pose(chest=0, pelvis=0, head_angle=0, head_turn=0, left=None, right=None, blink=0):
    position_in_rig("Chest", (0, -.13+.15*chest, .99-chest))
    position_in_rig("Pelvis", (0, .32, .62-pelvis))
    rig.pose.bones["Head"].rotation_euler.x = math.radians(head_angle)
    rig.pose.bones["Head"].rotation_euler.z = math.radians(head_turn)
    position_in_rig("Forepaw target.L", left or (.255, -.68, .155))
    position_in_rig("Forepaw target.R", right or (-.255, -.68, .155))
    rig["Blink"] = blink


KEYS = ["Chest", "Pelvis", "Head", "Forepaw target.L", "Forepaw target.R"]


def create_action(name, poses, seconds):
    rig.animation_data_create()
    rig.animation_data.action = bpy.data.actions.new(name)
    action = rig.animation_data.action
    action.use_fake_user = True
    action.use_frame_range = True
    action.frame_start = 1
    action.frame_end = round(seconds*24)+1
    for frame, values in poses:
        pose(**values)
        for name in KEYS:
            control = rig.pose.bones[name]
            control.keyframe_insert(data_path="location", frame=frame, group=name)
            control.keyframe_insert(data_path="rotation_euler", frame=frame, group=name)
        rig.keyframe_insert(data_path='["Blink"]', frame=frame, group="Expression")
    return action


point_low = (-.34, -.99, .57)
point_high = (-.47, -1.14, .86)
point = create_action("Mac Point", [
    (1, {}),
    (9, {"head_angle": 3, "head_turn": -5, "right": (-.265, -.77, .25)}),
    (17, {"head_angle": 6, "head_turn": -9, "right": point_low}),
    (24, {"head_angle": 4, "head_turn": -12, "right": point_high}),
    (41, {"head_angle": 4, "head_turn": -12, "right": point_high}),
    (52, {"head_angle": 3, "head_turn": -5, "right": (-.263, -.85, .31)}),
    (65, {}),
], 2.667)

loaf = {"chest": .47, "pelvis": .20, "head_angle": 24, "left": (.20, -.58, .145),
        "right": (-.20, -.58, .145), "blink": 1.0}
rest = create_action("Lounge Rest", [
    (1, loaf),
    (25, {**loaf, "chest": .445, "head_angle": 22}),
    (48, {**loaf, "chest": .467}),
    (73, loaf),
], 3)
rest.use_cyclic = True


def pose_asset(name, values):
    action = create_action(name, [(1, values)], 0)
    action.asset_mark()
    return action


pose_asset("Pose · Ready", {})
pose_asset("Pose · Reach", {"right": point_high, "head_angle": 4, "head_turn": -12})
pose_asset("Pose · Curled", loaf)


def rounded_box(name, at, dims, mat, bevel):
    bpy.ops.mesh.primitive_cube_add(size=1, location=at)
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = dims
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    obj.data.materials.append(mat)
    rounded = obj.modifiers.new("Rounded fabric edges", "BEVEL")
    rounded.width, rounded.segments = bevel, 8
    move_to(obj, set_assets)
    return obj


cushion = rounded_box("Terracotta cushion", (0, .18, -.173), (2.2, 2.00, .36),
                      material("Terracotta woven cotton", (.39, .118, .057), .92), .17)
stage = rounded_box("Preview floor", (0, 0, -.388), (200, 200, .10),
                   material("Warm neutral preview", (.47, .422, .375), .9), .01)


def camera(name, at, target, scale):
    data = bpy.data.cameras.new(name)
    obj = bpy.data.objects.new(name, data)
    lights.objects.link(obj)
    obj.location = at
    obj.rotation_euler = (Vector(target)-obj.location).to_track_quat("-Z", "Y").to_euler()
    data.type, data.ortho_scale = "ORTHO", scale
    return obj


mac_camera = camera("Mac · pointing preview", (3, -6.2, 2.03), (0, -.15, 1.06), 2.65)
rest_camera = camera("iPhone · cushion preview", (3.1, -5.9, 3.1), (0, .05, .73), 3.36)


def area(name, position, color, power, size):
    data = bpy.data.lights.new(name, "AREA")
    obj = bpy.data.objects.new(name, data)
    lights.objects.link(obj)
    obj.location = position
    obj.rotation_euler = (Vector((0,0,1))-obj.location).to_track_quat("-Z", "Y").to_euler()
    data.energy, data.shape, data.size, data.color = power, "DISK", size, color


area("Large soft key", (1.6,-3.8,5.6), (1,.89,.76), 320, 4.1)
area("Quiet cool fill", (-3.4,-1.6,2.9), (.71,.83,1), 165, 3.5)
area("Coat separation", (2.0,3.2,3.8), (1,.91,.78), 202, 3.4)
scene = bpy.context.scene
scene.name = "Terracotta · master"
scene.world = bpy.data.worlds.new("Soft neutral studio")
scene.world.use_nodes = True
scene.world.node_tree.nodes.get("Background").inputs[0].default_value = (.25,.22,.20,1)
scene.world.node_tree.nodes.get("Background").inputs[1].default_value = .4
scene.render.engine = "BLENDER_EEVEE"
scene.render.resolution_x, scene.render.resolution_y = (640,640)
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.render.fps = 24
scene.render.film_transparent = True
scene.view_settings.view_transform = "AgX"
scene.render.filepath = str(OUTPUT / "frames")
scene["Instructions"] = "Master scene. The rig's Action Editor has Mac Point and Lounge Rest. Move either ring in Pose Mode."
scene["Mac visible target width (pt)"] = 35


def choose(action, frame, iph=False):
    rig.animation_data.action = action
    scene.frame_start = 1
    scene.frame_end = int(action.frame_end)
    scene.camera = rest_camera if iph else mac_camera
    cushion.hide_render = not iph
    cushion.hide_set(not iph)
    stage.hide_render = not iph
    stage.hide_set(not iph)
    scene.render.film_transparent = not iph
    scene.frame_set(frame)
    bpy.context.view_layer.update()


choose(point, 31)
bpy.ops.object.select_all(action="DESELECT")
bpy.context.view_layer.objects.active = rig
rig.select_set(True)
bpy.ops.object.mode_set(mode="POSE")
for screen in bpy.data.screens:
    for area_obj in screen.areas:
        if area_obj.type == "VIEW_3D":
            space = area_obj.spaces.active
            space.region_3d.view_perspective = "CAMERA"
            space.shading.color_type = "MATERIAL"
            space.overlay.show_floor = False
if "FINISHED" not in bpy.ops.wm.save_as_mainfile(filepath=str(OUTPUT / "Terracotta-A.blend")):
    raise RuntimeError("Blender could not save the reference rig")
