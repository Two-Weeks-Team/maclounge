"""The lounge motions and Mac pointing action, authored on the Terracotta A rig.

Every room action is placed relative to its spot: x = 0 is the spot's center. The cat walks on
WALK_LINE in front of the props; the cushion top and box floor come from the room set.
Directions: "_r" moves or faces screen right, "from_r" arrives from the right side (walking left).
Frame counts, cyclic flags, start/end coordinates, and yarn contact frames preserve the app manifest.
"""
import math

import bpy
import lounge_motion as M

scene = bpy.context.scene
L = scene["Lounge"]
WALK = L["walk_line"]
PROP = L["prop_line"]
TOP = L["cushion_top"]
# Cushioned settling height: belly & paws press softly into the top pillow of the terracotta cushion
CUSHION_Z = TOP - 0.072
# Box interior floor: keeps folded cat snug, centered, and cleanly inside cardboard walls
BOX_FLOOR = 0.16
FPS = 12

ON_CUSHION = {**M.LOAF, "at": (0, PROP + 0.03, CUSHION_Z)}
SIT_UP = {
    **M.READY,
    "yaw": 18,
    "chest": (-0.15, 0.90), "chest_pitch": -4,
    "pelvis": (0.32, 0.56), "pelvis_pitch": -2,
    "neck": (4, -4), "head": (4, -8, 0),
    "fl": (0.21, -0.64, 0.135), "fr": (-0.21, -0.64, 0.135),
    "tail_mode": "curl",
    "blink": 0.0,
}


def stand(direction, at, **extra):
    """Standing sleekly on four grounded paws facing screen right (+1) or left (-1).
    Matched Chest/Pelvis pitch keeps the back plump and unbroken; head looks naturally ahead
    with a gentle friendly glance toward the room."""
    s = direction
    pose = {
        **M.STAND,
        "at": at,
        "yaw": 90 * s,
        "chest": (-0.23, 0.80), "chest_pitch": -24,
        "pelvis": (0.35, 0.67), "pelvis_pitch": -22,
        "neck": (18, 9 * s),
        "head": (6, 17 * s, 0),
        "fl": (0.17, -0.44, 0.105), "fr": (-0.17, -0.44, 0.105),
        "hl": (0.17, 0.40, 0.095), "hr": (-0.17, 0.40, 0.095),
        "hind_ik": 1,
        "tail_mode": "walk",
        "tail": (0, 0),
        "blink": 0.0,
    }
    pose.update(extra)
    return pose


# Compact cozy tuck inside the box: centered inside walls (paws tucked cleanly behind front wall!),
# shoulders below the front rim, head and calm slate-blue eyes peeking warmly over the top edge.
BOX_LOAF = {
    **M.LOAF,
    "at": (0, PROP + 0.16, BOX_FLOOR),
    "yaw": 12,
    "chest": (-0.06, 0.46), "chest_pitch": -10,
    "pelvis": (0.28, 0.36), "pelvis_pitch": -4,
    "neck": (8, -2), "head": (6, -6, -2),
    "fl": (0.16, -0.24, 0.18), "fr": (-0.16, -0.24, 0.18),
    "tail_mode": "box",
    "tail": (0, 0),
    "blink": 0.06,
}

PEEK = {
    **BOX_LOAF,
    "chest": (-0.10, 0.72), "chest_pitch": -4,
    "pelvis": (0.28, 0.44),
    "neck": (4, 0), "head": (2, 0, 0),
    "fl": (0.17, -0.28, 0.30), "fr": (-0.17, -0.28, 0.30),
    "blink": 0.0,
}


def rest():
    """Calm slow breathing settled into the cushion, eyes softly open."""
    def breath(c):
        return {
            **ON_CUSHION,
            "chest": (-0.11, 0.31 - c),
            "head": (6 + c * 55, -12, -3),
        }
    return M.action("Lounge · rest", [
        (1, breath(0.0)),
        (10, breath(0.015)),
        (19, breath(0.0)),
        (28, breath(0.015)),
        (36, breath(0.0)),
    ], cyclic=True)


def pet():
    """Gentle lean into a pet with a warm slow blink."""
    awake = {**ON_CUSHION, "head": (10, -8, -6), "blink": 0.0}
    happy = {**ON_CUSHION, "head": (14, -6, -9), "chest": (-0.11, 0.33), "blink": 1.0}
    return M.action("Lounge · pet", [
        (1, ON_CUSHION),
        (5, {**ON_CUSHION, "head": (12, -10, -4), "blink": 0.35}),
        (9, awake),
        (14, awake),
        (20, happy),
        (24, happy),
        (27, {**awake, "blink": 0.25}),
        (32, ON_CUSHION),
    ])


def cushion_leave(s):
    return M.action(f"Lounge · cushion leave {'r' if s > 0 else 'l'}", [
        (1, ON_CUSHION),
        (5, {**SIT_UP, "at": (0, PROP, CUSHION_Z + 0.03), "yaw": 35 * s}),
        (10, stand(s, (0.30 * s, -0.25, 0.16))),
        (14, stand(s, (0.62 * s, WALK + 0.20, 0.03))),
        (18, stand(s, (0.80 * s, WALK, 0.0))),
    ])


def cushion_settle(s):
    """Arrives walking toward the cushion from side s, steps onto it, kneads once, and settles low."""
    return M.action(f"Lounge · cushion settle from {'r' if s > 0 else 'l'}", [
        (1, stand(-s, (0.80 * s, WALK, 0.0))),
        (5, stand(-s, (0.55 * s, WALK + 0.30, 0.05))),
        (10, stand(-s, (0.20 * s, -0.10, 0.22))),
        (15, {**SIT_UP, "at": (0, PROP + 0.02, CUSHION_Z + 0.03), "fl": (0.20, -0.60, 0.22)}),
        (18, {**SIT_UP, "at": (0, PROP + 0.02, CUSHION_Z + 0.03), "fr": (-0.20, -0.60, 0.22)}),
        (22, {**ON_CUSHION, "blink": 0.35}),
        (28, ON_CUSHION),
    ])


STRIDE = 0.38
CYCLE = 8


def walk(s):
    """Natural diagonal feline walk on z = 0. Planted paws slide back at the exact app travel speed."""
    keys = []
    for f in range(CYCLE + 1):
        phase = f / CYCLE

        def paw(base_y, offset, x, z0, lift):
            p = (phase + offset) % 1.0
            if p < 0.5:  # planted stance: flat on floor, slides cleanly back
                t = p / 0.5
                return (x, base_y - STRIDE / 2 + STRIDE * t, z0)
            t = (p - 0.5) / 0.5  # smooth swing arc forward
            return (x, base_y + STRIDE / 2 - STRIDE * t, z0 + lift * math.sin(math.pi * t))

        bob = 0.020 * math.cos(4 * math.pi * phase)
        sway = 6.0 * math.sin(2 * math.pi * phase)
        pose = stand(
            s, (0, WALK, 0.0),
            fl=paw(-0.44, 0.0, 0.17, 0.105, 0.115),
            hr=paw(0.40, 0.0, -0.17, 0.095, 0.105),
            fr=paw(-0.44, 0.5, -0.17, 0.105, 0.115),
            hl=paw(0.40, 0.5, 0.17, 0.095, 0.105),
            chest=(-0.23, 0.80 + bob),
            pelvis=(0.35, 0.67 - bob * 0.5),
            tail=(3.0 * math.sin(2 * math.pi * phase), sway),
        )
        keys.append((f + 1, pose))
    return M.action(f"Lounge · walk {'r' if s > 0 else 'l'}", keys, cyclic=True)


def box_enter(s):
    """From side s: approach box, front paws on rim to look inside, clean hop over side wall, settle low."""
    side = 1.12
    rim_x = 0.73
    lean = {
        "chest": (-0.18, 1.04), "chest_pitch": 10,
        "pelvis": (0.36, 0.64), "pelvis_pitch": -8,
        "fl": (0.17, -0.44, 0.86), "fr": (-0.17, -0.44, 0.86),
        "neck": (10, 0), "head": (18, 0, 0),
        "tail_mode": "play",
    }
    return M.action(f"Lounge · box enter from {'r' if s > 0 else 'l'}", [
        (1, stand(-s, (side * s, WALK, 0.0))),
        (6, stand(-s, (side * s, PROP - 0.22, 0.0))),
        (10, stand(-s, (side * s, PROP - 0.22, 0.0), **lean)),
        (16, stand(-s, (side * s, PROP - 0.22, 0.0), **{**lean, "head": (24, -10 * s, 0)})),
        (19, stand(-s, ((side - 0.12) * s, PROP - 0.16, 0.0),
                   chest=(-0.22, 0.72), pelvis=(0.36, 0.60))),
        # Clean high arc clearing the box side flap without wall clipping
        (23, {
            **M.READY,
            "at": ((rim_x - 0.16) * s, PROP + 0.04, 1.08),
            "yaw": -55 * s,
            "chest": (-0.22, 0.84), "chest_pitch": -18,
            "pelvis": (0.34, 0.66), "pelvis_pitch": -16,
            "fl": (0.17, -0.58, 0.24), "fr": (-0.17, -0.58, 0.24),
            "hl": (0.20, 0.42, 0.22), "hr": (-0.20, 0.42, 0.22),
            "hind_ik": 1,
            "tail_mode": "walk",
            "neck": (14, 0), "head": (10, 0, 0),
        }),
        (27, {**PEEK, "at": (0, PROP + 0.05, BOX_FLOOR + 0.10)}),
        (31, PEEK),
        (37, {**BOX_LOAF, "blink": 0.45}),
        (42, BOX_LOAF),
    ])


def box_rest():
    def breath(c):
        return {**BOX_LOAF, "chest": (-0.06, 0.46 - c)}
    return M.action("Lounge · box rest", [
        (1, breath(0.0)),
        (10, breath(0.013)),
        (19, breath(0.0)),
        (28, breath(0.013)),
        (36, breath(0.0)),
    ], cyclic=True)


def box_peek():
    look = lambda turn: {**PEEK, "head": (2, turn, 0), "neck": (4, turn * 0.35)}
    return M.action("Lounge · box peek", [
        (1, BOX_LOAF), (6, PEEK), (11, look(26)), (16, look(26)),
        (21, look(-22)), (26, look(-22)), (30, PEEK), (36, BOX_LOAF),
    ])


LOOK_TURN = 34


def cushion_look(s):
    """Awake on the cushion: lifts head gently, turns toward screen side s, and relaxes again."""
    lift = {**ON_CUSHION, "head": (6, -6, -3), "blink": 0.2}
    turned = {**ON_CUSHION, "neck": (10, -LOOK_TURN * 0.35 * s), "head": (4, -LOOK_TURN * s, 0), "blink": 0.0}
    return M.action(f"Lounge · cushion look {'r' if s > 0 else 'l'}", [
        (1, ON_CUSHION), (5, lift), (9, turned), (18, turned), (22, {**lift, "blink": 0.0}), (26, ON_CUSHION),
    ])


def box_look(s):
    """In the box: rises to peek, looks toward screen side s, and settles back down."""
    turned = {**PEEK, "neck": (4, -LOOK_TURN * 0.35 * s), "head": (2, -LOOK_TURN * s, 0)}
    return M.action(f"Lounge · box look {'r' if s > 0 else 'l'}", [
        (1, BOX_LOAF), (6, PEEK), (10, turned), (18, turned), (22, PEEK), (28, BOX_LOAF),
    ])


def box_pet():
    up = {**PEEK, "head": (6, 0, -6)}
    return M.action("Lounge · box pet", [
        (1, BOX_LOAF), (6, up), (11, up), (17, {**up, "blink": 1.0}),
        (22, {**up, "blink": 1.0}), (26, {**up, "blink": 0.2}), (32, BOX_LOAF),
    ])


def box_leave(s):
    side = 1.12
    return M.action(f"Lounge · box leave {'r' if s > 0 else 'l'}", [
        (1, BOX_LOAF),
        (6, PEEK),
        (10, {
            **M.READY,
            "at": (0.14 * s, PROP + 0.04, BOX_FLOOR + 0.24),
            "yaw": 50 * s,
            "chest": (-0.18, 0.86), "chest_pitch": -10,
            "tail_mode": "box",
            "blink": 0.0,
        }),
        (14, {
            **M.READY,
            "at": (0.76 * s, PROP - 0.06, 1.06),
            "yaw": 82 * s,
            "chest": (-0.22, 0.86), "chest_pitch": -18,
            "pelvis": (0.34, 0.66), "pelvis_pitch": -16,
            "fl": (0.17, -0.58, 0.24), "fr": (-0.17, -0.58, 0.24),
            "hl": (0.20, 0.42, 0.22), "hr": (-0.20, 0.42, 0.22),
            "hind_ik": 1,
            "tail_mode": "walk",
            "blink": 0.0,
        }),
        (18, stand(s, (side * s, PROP - 0.26, 0.0), chest=(-0.22, 0.72), pelvis=(0.36, 0.62))),
        (24, stand(s, (side * s, WALK, 0.0))),
    ])


def _play_poses(s):
    """Natural feline crouch beside the yarn ball facing it cleanly with an unbroken back."""
    near = "fr" if s > 0 else "fl"
    near_x = -0.18 if s > 0 else 0.18
    by = (-0.86 * s, PROP - 0.20, 0.0)
    crouch = {
        "yaw": 82 * s,
        "chest": (-0.23, 0.70), "chest_pitch": -24,
        "pelvis": (0.35, 0.63), "pelvis_pitch": -22,
        "neck": (18, 6 * s), "head": (12, 12 * s, 0),
        "fl": (0.17, -0.44, 0.105), "fr": (-0.17, -0.44, 0.105),
        "hl": (0.17, 0.40, 0.095), "hr": (-0.17, 0.40, 0.095),
        "tail_mode": "play",
        "tail": (4, 8 * s),
    }

    def bat(reach, lift):
        return {
            **crouch,
            near: (near_x, -0.52 - reach, 0.105 + lift),
            "head": (15, 10 * s, -4 * s),
            "tail": (8, -10 * s),
        }

    return by, crouch, bat


def paw(s):
    """Facing the yarn ball from side -s: crouch, bat it twice with the near forepaw, stand again."""
    start = (-1.0 * s, WALK, 0.0)
    by, crouch, bat = _play_poses(s)
    return M.action(f"Lounge · play {'r' if s > 0 else 'l'}", [
        (1, stand(s, start)),
        (6, stand(s, by, **crouch)),
        (9, stand(s, by, **bat(0.04, 0.24))),
        (11, stand(s, by, **bat(0.20, 0.04))),   # first touch (index 10)
        (14, stand(s, by, **bat(0.02, 0.21))),
        (16, stand(s, by, **bat(0.20, 0.04))),   # second touch (index 15)
        (20, stand(s, by, **crouch)),
        (26, stand(-s, start)),
    ])


def tap(s):
    """Facing the yarn ball from side -s: one gentle touch with the near forepaw, stand again."""
    start = (-1.0 * s, WALK, 0.0)
    by, crouch, bat = _play_poses(s)
    return M.action(f"Lounge · tap {'r' if s > 0 else 'l'}", [
        (1, stand(s, start)),
        (5, stand(s, by, **crouch)),
        (8, stand(s, by, **bat(0.04, 0.24))),
        (10, stand(s, by, **bat(0.20, 0.04))),   # the touch (index 9)
        (13, stand(s, by, **crouch)),
        (18, stand(s, start)),
    ])


def mac_point():
    """Refined Mac Finder pointing gesture (65 source frames -> 33 rendered frames at 12fps,
    touching held cleanly on frames 24..41). Matches a-corrected.png's compact plush seated
    proportion (~1.12:1 aspect at 35pt width), planted left mitten, wrapped plush tail,
    and smooth gentle right-paw reach to screen left."""
    base = {
        **M.READY,
        "at": (0, 0, 0), "yaw": 0,
        "chest": (-0.13, 0.86), "chest_pitch": 0,
        "pelvis": (0.31, 0.55), "pelvis_pitch": 0,
        "neck": (2, 0), "head": (3, -4, 0),
        "fl": (0.21, -0.64, 0.135),
        "fr": (-0.22, -0.64, 0.135),
        "elbow_r": (-0.28, 0.65, 0.78),
        "hind_ik": 0,
        "tail_mode": "curl",
        "tail": (0, 0),
        "blink": 0.0,
    }
    # Compact graceful diagonal reach matching a-corrected.png's 35pt visible width & silhouette
    reach_elbow = (-0.54, 0.35, 0.50)
    point_low = (-0.42, -0.88, 0.50)
    point_high = (-0.62, -0.96, 0.70)
    return M.action("Mac Point", [
        (1, base),
        (9, {**base, "head": (4, -8, -2), "fr": (-0.28, -0.74, 0.26), "elbow_r": (-0.40, 0.45, 0.64)}),
        (17, {**base, "head": (5, -11, -3), "fr": point_low, "elbow_r": reach_elbow}),
        (24, {**base, "head": (4, -13, -4), "neck": (3, -3), "fr": point_high, "elbow_r": reach_elbow}),
        (41, {**base, "head": (4, -13, -4), "neck": (3, -3), "fr": point_high, "elbow_r": reach_elbow}),
        (52, {**base, "head": (3, -7, -2), "fr": (-0.27, -0.78, 0.28), "elbow_r": (-0.40, 0.45, 0.64)}),
        (65, base),
    ], cyclic=False)


def build():
    mac_point()
    made = [rest(), pet(), box_rest(), box_peek(), box_pet()]
    for s in (1, -1):
        made += [cushion_leave(s), cushion_settle(s), walk(s), box_enter(s), box_leave(s), paw(s),
                 cushion_look(s), box_look(s), tap(s)]
    return made


# What the app needs to know about each action: where the paw contacts the yarn ball.
CONTACTS = {"Lounge · play r": [11, 16], "Lounge · play l": [11, 16], "Lounge · tap r": [10], "Lounge · tap l": [10]}
