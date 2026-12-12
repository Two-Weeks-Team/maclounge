"""Pose helpers and the lounge motions for the Terracotta A rig.

Coordinates are in the rig's own space before the object transform. 'at' and 'yaw' move the whole cat:
yaw 0 faces the room camera, +90 faces screen right, -90 faces screen left.
"""
import math

import bpy
from mathutils import Vector, Matrix

rig = bpy.data.objects["Terracotta rig"]
P = rig.pose.bones
HIND_IK = [P[f"Shin.{s}"].constraints["Follow hind paw target"] for s in ("L", "R")]
TAIL_BONES = [f"Tail {i}" for i in range(1, 6)]

# Desired rig-local unit tangent directions for Tail 1..5 in each tail posture.
# Solved exactly in bone space so walking/play tails ALWAYS sweep gracefully behind (+Y) and up (+Z),
# and box tails stay compactly curled inside the cardboard box.
TAIL_DIRS = {
    # None = rest pose (plush sitting wrap around cat's left/+X side, matching a-corrected.png)
    "curl": None,
    # Compact inner wrap inside the box (stays high z >= 0.25 and tight x <= 0.45)
    "box": [
        Vector((0.75,  0.55, -0.15)),
        Vector((0.65, -0.55,  0.05)),
        Vector((0.20, -0.95,  0.12)),
        Vector((-0.40, -0.88, 0.15)),
        Vector((-0.65, -0.70, 0.18)),
    ],
    # Low, soft, relaxed Ragdoll trailing tail: sweeps gently behind & slightly across the back,
    # staying compact and well below head height (never stiff or overly long!)
    "walk": [
        Vector((0.08,  0.91, -0.38)),
        Vector((0.18,  0.96, -0.18)),
        Vector((0.26,  0.96,  0.08)),
        Vector((0.28,  0.88,  0.38)),
        Vector((0.24,  0.72,  0.64)),
    ],
    # Gently curved relaxed playful tail — well below head height, compact behind rump
    "play": [
        Vector((0.14,  0.94, -0.26)),
        Vector((0.26,  0.96,  0.06)),
        Vector((0.32,  0.86,  0.38)),
        Vector((0.30,  0.66,  0.68)),
        Vector((0.24,  0.42,  0.87)),
    ],
}

READY = {
    "at": (0, 0, 0), "yaw": 0,
    "chest": (-0.13, 0.99), "chest_pitch": 0, "pelvis": (0.32, 0.62), "pelvis_pitch": 0,
    "neck": (0, 0), "head": (0, 0, 0),
    "fl": (0.24, -0.68, 0.145), "fr": (-0.24, -0.68, 0.145),
    "hl": (0.30, 0.38, 0.15), "hr": (-0.30, 0.38, 0.15), "hind_ik": 0,
    "elbow_r": (-0.28, 0.65, 0.78),
    "tail_mode": "curl",
    "tail": (0, 0), "blink": 0,
}

# Resting low and heavy with body weight settled into the cushion, eyes softly open (slate-blue),
# both front paws nestled forward cleanly under the cream ruff.
LOAF = {
    **READY,
    "yaw": 26,
    "chest": (-0.11, 0.31), "chest_pitch": -15,
    "pelvis": (0.33, 0.25), "pelvis_pitch": -8,
    "neck": (13, -5), "head": (6, -12, -3),
    "fl": (0.15, -0.65, 0.115), "fr": (-0.15, -0.65, 0.115),
    "hind_ik": 0,
    "tail_mode": "curl",
    "tail": (-2, 6),
    "blink": 0.05,
}

# Standing sleekly on all four paws with a plump unbroken horizontal feline back (matched Chest/Pelvis pitch!)
STAND = {
    **READY,
    "chest": (-0.23, 0.80), "chest_pitch": -24,
    "pelvis": (0.35, 0.67), "pelvis_pitch": -22,
    "neck": (18, 0), "head": (6, 0, 0),
    "fl": (0.17, -0.44, 0.105), "fr": (-0.17, -0.44, 0.105),
    "hl": (0.17, 0.40, 0.095), "hr": (-0.17, 0.40, 0.095),
    "hind_ik": 1,
    "tail_mode": "walk",
    "tail": (0, 0),
    "blink": 0.0,
}


def place(name, coords):
    pb = P[name]
    rest = pb.bone.matrix_local
    pb.location = rest.to_3x3().inverted() @ (Vector(coords) - rest.translation)


def _apply_tail(p):
    """Orient Tail 1..5 cleanly in bone local space so each mode produces exact anatomical curves."""
    mode = p.get("tail_mode", "curl")
    tx, tz = p.get("tail", (0, 0))
    dirs = TAIL_DIRS.get(mode) if isinstance(mode, str) else mode
    if dirs is None:
        # Rest curled wrap + subtle expressive root wave
        for i, name in enumerate(TAIL_BONES):
            if i == 0:
                P[name].rotation_euler = (math.radians(tx), 0.0, math.radians(tz))
            else:
                P[name].rotation_euler = (0.0, 0.0, 0.0)
        return

    # Apply subtle sway/pitch to target directions in rig-local space
    rot_sway = Matrix.Rotation(math.radians(tz), 3, "Z") @ Matrix.Rotation(math.radians(tx), 3, "X")
    # Track cumulative parent orientation in rig-local space starting from Pelvis pose rotation
    pelvis_pb = P["Pelvis"]
    pelvis_rest = pelvis_pb.bone.matrix_local.to_3x3()
    pelvis_pose = pelvis_rest @ pelvis_pb.rotation_euler.to_matrix()
    parent_rot_delta = pelvis_pose @ pelvis_rest.inverted()

    for i, (name, target_dir) in enumerate(zip(TAIL_BONES, dirs)):
        pb = P[name]
        desired = (rot_sway @ target_dir.normalized()).normalized()
        # Current rest bone +Y axis in rig space, transformed by cumulative parent pose delta
        bone_rest_m = pb.bone.matrix_local.to_3x3()
        cur_y = (parent_rot_delta @ bone_rest_m @ Vector((0, 1, 0))).normalized()
        # Shortest-arc rotation in rig space from cur_y to desired
        q_delta = cur_y.rotation_difference(desired)
        # Convert rig-space delta into bone's local rotation matrix
        bone_cur_m = parent_rot_delta @ bone_rest_m
        local_m = bone_cur_m.inverted() @ q_delta.to_matrix() @ bone_cur_m
        pb.rotation_euler = local_m.to_euler("XYZ")
        # Update cumulative pose delta for next child bone
        parent_rot_delta = q_delta.to_matrix() @ parent_rot_delta


def apply(p):
    p = {**READY, **p}
    rig.location = p["at"]
    rig.rotation_euler = (0, 0, math.radians(p["yaw"]))
    place("Chest", (0, *p["chest"]))
    P["Chest"].rotation_euler = (math.radians(p["chest_pitch"]), 0, 0)
    place("Pelvis", (0, *p["pelvis"]))
    P["Pelvis"].rotation_euler = (math.radians(p["pelvis_pitch"]), 0, 0)
    P["Neck"].rotation_euler = (math.radians(p["neck"][0]), 0, math.radians(p["neck"][1]))
    P["Head"].rotation_euler = tuple(math.radians(v) for v in (p["head"][0], p["head"][2], p["head"][1]))
    place("Forepaw target.L", p["fl"])
    place("Forepaw target.R", p["fr"])
    place("Elbow guide.R", p["elbow_r"])
    place("Hind paw target.L", p["hl"])
    place("Hind paw target.R", p["hr"])
    for c in HIND_IK:
        c.influence = p["hind_ik"]
    _apply_tail(p)
    rig["Blink"] = p["blink"]


KEYED = ["Chest", "Pelvis", "Neck", "Head", "Forepaw target.L", "Forepaw target.R",
         "Elbow guide.R", "Hind paw target.L", "Hind paw target.R"] + TAIL_BONES


def key(frame):
    rig.keyframe_insert("location", frame=frame, group="Object")
    rig.keyframe_insert("rotation_euler", frame=frame, group="Object")
    for name in KEYED:
        P[name].keyframe_insert("location", frame=frame, group=name)
        P[name].keyframe_insert("rotation_euler", frame=frame, group=name)
    rig.keyframe_insert('["Blink"]', frame=frame, group="Expression")
    for side, c in zip(("L", "R"), HIND_IK):
        rig.keyframe_insert(f'pose.bones["Shin.{side}"].constraints["Follow hind paw target"].influence',
                            frame=frame, group="Hind legs")


def action(name, keys, cyclic=False):
    """keys: [(frame, pose)] at 12 fps (or custom frame indices)."""
    rig.animation_data_create()
    act = bpy.data.actions.get(name)
    if act is not None:
        bpy.data.actions.remove(act)
    act = bpy.data.actions.new(name)
    act.use_fake_user = True
    rig.animation_data.action = act
    for frame, pose in keys:
        apply(pose)
        key(frame)
    act.use_frame_range = True
    act.frame_start = keys[0][0]
    act.frame_end = keys[-1][0]
    act.use_cyclic = cyclic
    return act
