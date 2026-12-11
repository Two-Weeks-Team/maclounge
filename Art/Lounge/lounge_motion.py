"""Pose helpers and the lounge motions for the Terracotta A rig.

Coordinates are in the rig's own space before the object transform. 'at' and 'yaw' move the whole cat:
yaw 0 faces the room camera, +90 faces screen right, -90 faces screen left.
"""
import math

import bpy
from mathutils import Vector

rig = bpy.data.objects["Terracotta rig"]
P = rig.pose.bones
HIND_IK = [P[f"Shin.{s}"].constraints["Follow hind paw target"] for s in ("L", "R")]

READY = {
    "at": (0, 0, 0), "yaw": 0,
    "chest": (-.13, .99), "chest_pitch": 0, "pelvis": (.32, .62), "pelvis_pitch": 0,
    "neck": (0, 0), "head": (0, 0, 0),
    "fl": (.255, -.68, .155), "fr": (-.255, -.68, .155),
    "hl": (.32, .38, .16), "hr": (-.32, .38, .16), "hind_ik": 0,
    "tail": (0, 0), "blink": 0,
}
# Resting low and at ease, eyes open and soft, the head only a little lowered.
LOAF = {**READY, "yaw": 34, "chest": (-.03, .18), "pelvis": (.30, .20), "head": (12, 0, 0),
        "fl": (.15, -.50, .05), "fr": (-.15, -.50, .05), "blink": .15}

# Standing on four paws. The paws reach the floor at z = 0 of the rig's space.
STAND = {**READY, "chest": (-.30, .80), "chest_pitch": -38, "pelvis": (.42, .74), "pelvis_pitch": -12,
         "neck": (-8, 0), "head": (6, 0, 0),
         "fl": (.20, -.58, .10), "fr": (-.20, -.58, .10),
         "hl": (.24, .48, .06), "hr": (-.24, .48, .06), "hind_ik": 1, "tail": (-25, 0)}


def place(name, coords):
    pb = P[name]
    rest = pb.bone.matrix_local
    pb.location = rest.to_3x3().inverted() @ (Vector(coords) - rest.translation)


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
    place("Hind paw target.L", p["hl"])
    place("Hind paw target.R", p["hr"])
    for c in HIND_IK:
        c.influence = p["hind_ik"]
    P["Tail 1"].rotation_euler = (math.radians(p["tail"][0]), 0, math.radians(p["tail"][1]))
    rig["Blink"] = p["blink"]


KEYED = ["Chest", "Pelvis", "Neck", "Head", "Forepaw target.L", "Forepaw target.R",
         "Hind paw target.L", "Hind paw target.R", "Tail 1"]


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


def lerp(a, b, t):
    if isinstance(a, (int, float)):
        return a + (b - a) * t
    return tuple(lerp(x, y, t) for x, y in zip(a, b))


def mix(a, b, t):
    a, b = {**READY, **a}, {**READY, **b}
    return {k: lerp(a[k], b[k], t) for k in READY}


def action(name, keys, cyclic=False):
    """keys: [(frame, pose)] at 12 fps."""
    rig.animation_data_create()
    act = bpy.data.actions.get(name) or bpy.data.actions.new(name)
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
