"""The lounge motions, authored on the Terracotta A rig at 12 frames per second.

Every action is placed relative to its spot: x = 0 is the spot's center. The cat walks on WALK_LINE in front of
the props; the cushion top and the box floor come from the room set. Directions: "_r" moves or faces screen right,
"from_r" arrives from the right side (walking left).
"""
import math

import bpy
import lounge_motion as M

scene = bpy.context.scene
L = scene["Lounge"]
WALK = L["walk_line"]
PROP = L["prop_line"]
TOP = L["cushion_top"]
BOX_FLOOR = .22  # the folded cat reaches .19 below its root
FPS = 12

ON_CUSHION = {**M.LOAF, "at": (0, PROP, TOP)}
SIT_UP = {**M.READY, "head": (4, 0, 0)}


def stand(direction, at, **extra):
    """Standing on four paws facing screen right (1) or left (-1), the head turned toward the room."""
    s = direction
    # The rear stays low, so the folded haunch meets the hind paws and no leg gap shows.
    pose = {**M.STAND, "at": at, "yaw": 90 * s, "chest": (-.30, .86), "chest_pitch": 0,
            "pelvis": (.42, .68), "pelvis_pitch": -12, "hl": (.28, .36, .06), "hr": (-.28, .36, .06),
            "fl": (.20, -.44, .10), "fr": (-.20, -.44, .10),
            "head": (-6, 45 * s, 0), "neck": (-18, 20 * s), "blink": 0}
    pose.update(extra)
    return pose


# In the box the cat folds lower than on the cushion, so the rim hides the body and the face shows.
BOX_LOAF = {**M.LOAF, "at": (0, PROP + .05, BOX_FLOOR), "chest": (-.02, .40), "pelvis": (.32, .34), "head": (16, 0, 0),
            "fl": (.20, -.30, .14), "fr": (-.20, -.30, .14)}
PEEK = {**BOX_LOAF, "chest": (-.10, .70), "head": (2, 0, 0), "blink": 0, "fl": (.20, -.34, .30), "fr": (-.20, -.34, .30)}


def rest():
    breath = lambda c: {**ON_CUSHION, "chest": (-.03, .18 - c)}
    return M.action("Lounge · rest", [(1, breath(0)), (10, breath(.018)), (19, breath(0)), (28, breath(.018)),
                                       (36, breath(0))], cyclic=True)


def pet():
    awake = {**ON_CUSHION, "head": (12, 0, -6), "blink": 0}
    return M.action("Lounge · pet", [(1, ON_CUSHION), (5, {**ON_CUSHION, "head": (16, 0, -4), "blink": .4}),
                                      (9, awake), (14, awake), (20, {**awake, "blink": 1, "head": (18, 0, -8)}),
                                      (24, {**awake, "blink": 1, "head": (18, 0, -8)}),
                                      (27, {**awake, "blink": .3}), (32, {**ON_CUSHION, "blink": 1})])


def cushion_leave(s):
    return M.action(f"Lounge · cushion leave {'r' if s > 0 else 'l'}", [
        (1, ON_CUSHION),
        (5, {**SIT_UP, "at": (0, PROP, TOP), "blink": 0}),
        (10, stand(s, (.30 * s, -.25, .2))),
        (14, stand(s, (.62 * s, WALK + .2, .04))),
        (18, stand(s, (.80 * s, WALK, 0))),
    ])


def cushion_settle(s):
    """Arrives walking toward the cushion from side s, steps on, kneads once, lowers and closes the eyes."""
    return M.action(f"Lounge · cushion settle from {'r' if s > 0 else 'l'}", [
        (1, stand(-s, (.80 * s, WALK, 0))),
        (5, stand(-s, (.55 * s, WALK + .3, .06))),
        (10, stand(-s, (.20 * s, -.1, .26))),
        (15, {**SIT_UP, "at": (0, PROP, TOP), "blink": 0, "fl": (.255, -.62, .2)}),
        (18, {**SIT_UP, "at": (0, PROP, TOP), "blink": 0, "fr": (-.255, -.62, .2)}),
        (22, {**ON_CUSHION, "blink": .5}),
        (28, ON_CUSHION),
    ])


STRIDE = .38
CYCLE = 8


def walk(s):
    """An in-place diagonal walk. The planted paws slide back at the speed the app moves the cat."""
    keys = []
    for f in range(CYCLE + 1):
        phase = f / CYCLE

        def paw(base_y, offset, x, z0):
            p = (phase + offset) % 1
            if p < .5:   # planted: slides back
                t = p / .5
                return (x, base_y - STRIDE / 2 + STRIDE * t, z0)
            t = (p - .5) / .5  # swinging forward and up
            return (x, base_y + STRIDE / 2 - STRIDE * t, z0 + .13 * math.sin(math.pi * t))
        bob = .025 * math.cos(4 * math.pi * phase)
        pose = stand(s, (0, WALK, 0), fl=paw(-.44, 0, .20, .10), hr=paw(.36, 0, -.28, .06),
                     fr=paw(-.44, .5, -.20, .10), hl=paw(.36, .5, .28, .06),
                     chest=(-.30, .86 + bob), pelvis=(.42, .68 + bob),
                     tail=(-25 + 6 * math.sin(2 * math.pi * phase), 8 * math.sin(2 * math.pi * phase)))
        keys.append((f + 1, pose))
    return M.action(f"Lounge · walk {'r' if s > 0 else 'l'}", keys, cyclic=True)


def box_enter(s):
    """From side s: paws on the rim, a look inside, a hop over the wall, a turn to the room and a low fold."""
    rim_x = .73
    side = 1.10
    lean = {"chest": (-.20, 1.10), "chest_pitch": 30, "pelvis": (.40, .70), "pelvis_pitch": 0,
            "fl": (.18, -.42, .86), "fr": (-.18, -.42, .86), "head": (35, 0, 0), "neck": (25, 0)}
    return M.action(f"Lounge · box enter from {'r' if s > 0 else 'l'}", [
        (1, stand(-s, (side * s, WALK, 0))),
        (6, stand(-s, (side * s, PROP - .25, 0))),
        (10, stand(-s, (side * s, PROP - .25, 0), **lean)),
        (16, stand(-s, (side * s, PROP - .25, 0), **{**lean, "head": (42, -12 * s, 0)})),
        (19, stand(-s, ((side - .1) * s, PROP - .2, 0), chest=(-.25, .75), pelvis=(.45, .62))),
        (23, {**M.READY, "at": ((rim_x - .2) * s, PROP, 1.15), "yaw": -60 * s, "fl": (.2, -.75, .3),
              "fr": (-.2, -.75, .3), "chest": (-.3, .95), "chest_pitch": -20}),
        (27, {**PEEK, "at": (0, PROP, BOX_FLOOR + .1)}),
        (31, PEEK),
        (37, {**BOX_LOAF, "blink": .5}),
        (42, BOX_LOAF),
    ])


def box_rest():
    breath = lambda c: {**BOX_LOAF, "chest": (-.02, .40 - c)}
    return M.action("Lounge · box rest", [(1, breath(0)), (10, breath(.015)), (19, breath(0)), (28, breath(.015)),
                                          (36, breath(0))], cyclic=True)


def box_peek():
    look = lambda turn: {**PEEK, "head": (2, turn, 0)}
    return M.action("Lounge · box peek", [(1, BOX_LOAF), (6, PEEK), (11, look(28)), (16, look(28)),
                                           (21, look(-24)), (26, look(-24)), (30, PEEK), (36, BOX_LOAF)])


def cushion_look(s):
    """Awake on the cushion: lifts the head, turns it toward screen side s for a moment and lies down again."""
    lift = {**ON_CUSHION, "head": (14, 0, -4), "blink": .3}
    turned = {**ON_CUSHION, "head": (10, -LOOK_TURN * s, 0), "blink": 0}
    return M.action(f"Lounge · cushion look {'r' if s > 0 else 'l'}", [
        (1, ON_CUSHION), (5, lift), (9, turned), (18, turned), (22, {**lift, "blink": 0}), (26, ON_CUSHION)])


def box_look(s):
    """In the box: rises to peek, looks toward screen side s for a moment and folds down again."""
    turned = {**PEEK, "head": (2, -LOOK_TURN * s, 0)}
    return M.action(f"Lounge · box look {'r' if s > 0 else 'l'}", [
        (1, BOX_LOAF), (6, PEEK), (10, turned), (18, turned), (22, PEEK), (28, BOX_LOAF)])


def box_pet():
    up = {**PEEK, "head": (8, 0, -7)}
    return M.action("Lounge · box pet", [(1, BOX_LOAF), (6, up), (11, up), (17, {**up, "blink": 1}),
                                          (22, {**up, "blink": 1}), (26, {**up, "blink": .2}), (32, BOX_LOAF)])


def box_leave(s):
    side = 1.10
    return M.action(f"Lounge · box leave {'r' if s > 0 else 'l'}", [
        (1, BOX_LOAF),
        (6, PEEK),
        (10, {**M.READY, "at": (.15 * s, PROP, BOX_FLOOR + .2), "yaw": 50 * s, "blink": 0}),
        (14, {**M.READY, "at": (.75 * s, PROP - .1, 1.1), "yaw": 80 * s, "fl": (.2, -.75, .3),
              "fr": (-.2, -.75, .3), "chest": (-.3, .95), "chest_pitch": -20, "blink": 0}),
        (18, stand(s, (side * s, PROP - .3, 0), chest=(-.25, .75), pelvis=(.45, .62))),
        (24, stand(s, (side * s, WALK, 0))),
    ])


def paw(s):
    """Facing the toy from side -s: crouch, bat it twice with the near forepaw and stand again."""
    start = (-1.0 * s, WALK, 0)
    near = "fr" if s > 0 else "fl"
    # Beside the ball, on its line: the forepaw tip reaches the near side of the ball.
    by = (-.86 * s, PROP - .2, 0)
    crouch = {"chest": (-.32, .70), "pelvis": (.42, .60), "pelvis_pitch": -20, "head": (14, 30 * s, 0)}
    bat = lambda reach, lift: {**crouch, near: ((-.20 if s > 0 else .20), -.58 - reach, .10 + lift)}
    return M.action(f"Lounge · play {'r' if s > 0 else 'l'}", [
        (1, stand(s, start)),
        (6, stand(s, by, **crouch)),
        (9, stand(s, by, **bat(.04, .26))),
        (11, stand(s, by, **bat(.16, .04))),   # first touch
        (14, stand(s, by, **bat(.0, .22))),
        (16, stand(s, by, **bat(.16, .04))),   # second touch
        (20, stand(s, by, **crouch)),
        (26, stand(-s, start)),
    ])


def tap(s):
    """Facing the toy from side -s, close to it: one touch with the near forepaw, then standing again."""
    start = (-1.0 * s, WALK, 0)
    near = "fr" if s > 0 else "fl"
    by = (-.86 * s, PROP - .2, 0)
    crouch = {"chest": (-.32, .70), "pelvis": (.42, .60), "pelvis_pitch": -20, "head": (14, 30 * s, 0)}
    bat = lambda reach, lift: {**crouch, near: ((-.20 if s > 0 else .20), -.58 - reach, .10 + lift)}
    return M.action(f"Lounge · tap {'r' if s > 0 else 'l'}", [
        (1, stand(s, start)),
        (5, stand(s, by, **crouch)),
        (8, stand(s, by, **bat(.04, .26))),
        (10, stand(s, by, **bat(.16, .04))),   # the touch
        (13, stand(s, by, **crouch)),
        (18, stand(s, start)),
    ])


# How far the head turns toward the yarn ball when the cat only looks at it. A positive head yaw turns the face
# toward screen left on this rig, so side s turns by -LOOK_TURN * s.
LOOK_TURN = 38


def build():
    made = [rest(), pet(), box_rest(), box_peek(), box_pet()]
    for s in (1, -1):
        made += [cushion_leave(s), cushion_settle(s), walk(s), box_enter(s), box_leave(s), paw(s),
                 cushion_look(s), box_look(s), tap(s)]
    return made


# What the app needs to know about each action: where the cat starts and ends, relative to the spot.
CONTACTS = {"Lounge · play r": [11, 16], "Lounge · play l": [11, 16], "Lounge · tap r": [10], "Lounge · tap l": [10]}
