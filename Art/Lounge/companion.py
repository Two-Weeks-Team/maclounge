"""Build the MacLounge companion in background Blender. Pass a fresh output directory after --."""

import sys
import json
import bpy
import numpy as np
from pathlib import Path
from math import pi, sin, cos
from mathutils import Euler

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
if not bpy.app.background or not args or args[1:] not in ([], ["sheet"]):
    raise SystemExit("Run in background Blender with -- <new-output-directory> [sheet]")
root = Path(args[0]).resolve()
root.mkdir(parents=True)
(root / "renders").mkdir()
s = bpy.data.scenes.new("MacLounge | Milk tea")
s.render.engine = "CYCLES"
s.cycles.samples = 16
s.cycles.use_denoising = False
s.cycles.max_bounces = 0
s.render.film_transparent = True
s.render.resolution_x = 400
s.render.resolution_y = 320
s.render.resolution_percentage = 100
s.render.image_settings.file_format = "PNG"
s.render.image_settings.color_mode = "RGBA"
s.view_settings.view_transform = "Standard"
s.render.fps = 20
cam = bpy.data.cameras.new("Desk")
cam.type = "ORTHO"
cam.ortho_scale = 4
obj = bpy.data.objects.new("Profile", cam)
s.collection.objects.link(obj)
obj.location = (0, -9, 1.42)
obj.rotation_euler = (pi / 2, 0, 0)
s.camera = obj
bpy.context.window.scene = s
ink = bpy.data.materials.new("Chestnut, vanilla, glacier")
ink.use_nodes = True
nodes = ink.node_tree.nodes
nodes.clear()
pigment = nodes.new("ShaderNodeVertexColor")
pigment.layer_name = "Pigment"
emission = nodes.new("ShaderNodeEmission")
out = nodes.new("ShaderNodeOutputMaterial")
ink.node_tree.links.new(pigment.outputs[0], emission.inputs[0])
ink.node_tree.links.new(emission.outputs[0], out.inputs[0])


def rot(x=0, y=0, z=0):
    return np.array(Euler((x, y, z)).to_matrix())


def unit(a):
    return a / np.maximum(np.linalg.norm(a, axis=-1, keepdims=True), 0.00001)


def lerp(a, b, t):
    return np.array(a) + (np.array(b) - a) * t


def smooth(x):
    a = np.clip(x, 0, 1)
    return a * a * (3 - 2 * a)


def tint(a, b, t):
    return lerp(a, b, smooth(t)[..., None])


white = [255, 249, 238]
brown = [101, 78, 78]
tan = [214, 181, 152]
dark = [58, 45, 50]
black = [30, 24, 32]
IDENTITY = np.eye(3)


def add(p, c, idx):
    global count
    pts.append(p.reshape(-1, 3))
    colors.append(np.broadcast_to(c, p.shape).reshape(-1, 3))
    faces.append(idx.reshape(-1, 3) + count)
    count += p.size // 3


def surface(p, n, c, fluff=0, comb=(0, 0, -1), full=True):
    N, M = p.shape[:2]
    n = unit(n)
    v = np.arange((N - 1) * M).reshape(N - 1, M)
    w = np.roll(v, -1, 1)
    ids = np.stack([v, w, w + M, v, w + M, v + M], axis=-1)
    c = np.broadcast_to(c, p.shape)
    if full:
        light = n @ np.array([-0.38, -0.47, 0.8])
        shade = 1.03 - .18 * (1 - light) - .06 * smooth(-light * 4)
        c = c * shade[..., None] + tint([9, 6, 14], [7, 4, 1], light)
        c = tint(c, [60, 45, 55], (.14 + n[:, :, 1]) * 4.1)
    add(p, c, ids)
    if not fluff:
        return

    # Grow tapered locks from fixed mesh coordinates. A lock's root and
    # colour stay attached to the coat as the head and legs turn.
    r = rand.random((N, M, 5))
    mask = (r[:, :, 0] < 0.64) & (n[:, :, 1] < 0.28)
    normal = n[mask]
    flow = np.broadcast_to(comb, p.shape)[mask]
    u, v, w, bend = np.split(r[mask][:, 1:], 4, axis=1)
    axis = unit(flow + normal * .68)
    side = unit(np.cross(axis, normal))
    length = fluff * (.4 + .74 * u) * (1 - .66 * smooth(4 * normal[:, 1:2] + .9))
    # Shorten the undercoat where it compresses against the ground.
    length *= .34 + .66 * smooth((p[mask][:, 2:3] - 6) / 10)
    width = side * (.38 + .2 * fluff * v)
    root = p[mask] + normal * .12 - .6 * axis
    mid = root + length * (.49 * axis + .12 * normal + .18 * (bend - .5) * side)
    tip = root + length * (axis + .28 * (bend - .5) * side) + .66 * normal
    mid_width = width * .72
    lock = np.stack([root - width, root + width, mid - mid_width, mid + mid_width, tip], axis=1)
    hue = c[mask] + (w - .53) * 19
    paint = np.stack([hue, hue, hue - 6, hue + 7, hue - 4], axis=1)
    triangles = np.arange(len(root))[:, None, None] * 5 + [[0, 1, 2], [2, 1, 3], [2, 3, 4]]
    add(lock, paint, triangles)


def oval(o, scale, color, R=IDENTITY, fluff=0, comb=(0, 0, -1), detail=16, full=True, warp=None):
    h = detail
    a, b = np.meshgrid(np.linspace(0, 2 * pi, 2 * h, endpoint=False), np.linspace(-pi / 2, pi / 2, h + 1))
    v = np.stack([np.cos(a) * np.cos(b), np.sin(a) * np.cos(b), np.sin(b)], axis=2)
    c = color(*v.transpose(2, 0, 1)) if callable(color) else color
    u = v if warp is None else warp(v.copy())
    if callable(comb):
        comb = comb(v) @ R.T
    surface(o + (u * scale) @ R.T, (v / scale) @ R.T, c, fluff, comb, full)


def tube(control, radii, color, k=6, ring=16, fluff=0, comb=(0, 0, -1), full=True):
    C = np.array(control)
    c = np.vstack([C[0], C, C[-1]])
    r = np.r_[radii[0], radii, radii[-1]]
    t = np.linspace(0, len(C) - 1, (len(C) - 1) * k + 1)
    i = np.minimum(t.astype(int), len(C) - 2)
    f = t - i

    def curve(A, x):
        a, b, c, d = [A[i + j] for j in range(4)]
        return b + 0.5 * x * ((c - a) + x * ((2 * a - 5 * b + 4 * c - d) + x * (3 * b - a - 3 * c + d)))

    o = curve(c, f[:, None])
    radius = np.maximum(0.04, curve(r, f))
    T = unit(np.gradient(o, axis=0))
    ref = np.eye(3)[np.argmin(abs(T[0]))]
    axes = []
    for tangent in T:
        ref = ref - np.dot(ref, tangent) * tangent
        ref = ref / max(np.linalg.norm(ref), 1e-6)
        axes.append(ref)
    U = np.array(axes)
    V = np.cross(T, U)
    a = np.arange(ring) * 2 * pi / ring
    n = np.cos(a)[None, :, None] * U[:, None] + np.sin(a)[None, :, None] * V[:, None]
    p = o[:, None] + radius[:, None, None] * n
    n = (
        n
        - unit(np.gradient(o, axis=0))[:, None]
        * np.clip(
            np.gradient(radius) / np.maximum(0.1, np.linalg.norm(np.gradient(o, axis=0), axis=1)), -2, 2
        )[:, None, None]
    )
    hue = color(t[:, None] / (len(C) - 1), p) if callable(color) else color
    surface(p, n, hue, fluff, comb, full)


def face(origin, yaw, tilt, roll, blink, mood, ears, look, mouth, floor=None):
    R = rot(0, 0, yaw) @ rot(tilt, roll, 0)

    def at(x, y, z):
        return origin + R @ np.array([x, y, z])

    def ball(center, scale, c, **kw):
        oval(at(*center), scale, c, R, **kw)

    def line(pts, widths, c):
        tube([at(*v) for v in pts], widths, c, 4, 8, full=False)

    def fur(x, y, z):
        blaze = .19 - .21 * z + .045 * np.cos(6 * z) + .018 * np.sin(55 * z + 24 * x)
        cape = smooth((abs(x) - blaze + .07) * 6) * smooth(1.34 - 1.36 * z)
        cape *= smooth(1.14 + 2.24 * z - .38 * x * x + .10 * np.sin(14 * x + 2 * z))
        base = tint([247, 224, 193], white, .78 - z)
        point = tint([67, 52, 62], [163, 118, 98], z + .34 + .32 * abs(x))
        brow = np.exp(-(((abs(x) - .49) / .23) ** 2 + ((z - .37) / .08) ** 2))
        return tint(base, point, cape) + 26 * brow[..., None]

    def shape(v):
        # Sweep the cheek fur back into the neck instead of sticking
        # separate tufts on top of the mask.
        x, y, z = v.transpose(2, 0, 1)
        cheek = np.exp(-(((z + .31) / .37) ** 2))
        x *= 1 + cheek * (.15 + .038 * np.sin(32 * z + 6 * y))
        y += .13 * cheek * x**2
        z -= .12 * cheek * x**2
        return v

    def cheeks(v):
        x, y, z = v.transpose(2, 0, 1)
        return np.stack([1.18 * x, .45 + .38 * y, -.84 + .74 * z], axis=2)

    ball([0, 0, 0], [66, 55, 57], fur, fluff=8, comb=cheeks, detail=72, warp=shape)
    whiskers = []
    for sign in (-1, 1):
        base = at(sign * 38, 0, 32)
        E = R @ rot(0.06, sign * (0.37 + ears), sign * .23)

        if floor is not None:
            # Bend each ear along the floor, preserving its pointed silhouette.
            tip = base + E[:, 2] * 50
            fold = max(0, floor + 6 - tip[2]) / 50
            E[2, 2] += fold
            E[0, 2] += sign * cos(roll) * .8 * fold

        def earshape(q):
            q[:, :, 0] *= 1.0 - 0.7 * q[:, :, 2]
            return q

        oval(base + E @ [0, 1, 11], [24, 15, 39], brown, E, 4, detail=30, warp=earshape)
        oval(base + E @ [sign * 1, -9, 10], [17, 9, 32],
             lambda x, y, z: tint([164, 89, 100], [255, 185, 174], z + .62), E, detail=28, warp=earshape)
        oval(
            base + E @ [0, -14, 0],
            [16, 5, 13],
            [254, 235, 212],
            E,
            10,
            comb=E @ [sign * 0.7, 0, 0.9],
            detail=24,
            warp=earshape,
        )
        for j in range(3):
            tube([base + E @ [sign * (4 - 5 * j), -16, 0],
                  base + E @ [sign * 5, -17, 7 + 3 * j],
                  base + E @ [sign * (14 - 5 * j), -14, 13 + 5 * j]],
                 [4, 2, .08], white, fluff=2, ring=10)
        W = R @ rot(0, sign * (-0.04), sign * 0.36)
        eye_center = at(sign * 26, -52.3, 1)

        def eye(u, v, w):
            return eye_center + W @ [u, v, w]

        def iris(x, y, z):
            rays = np.cos(33 * np.arctan2(z, x))
            return tint([31, 45, 88], [112, 211, 238], .28 - .78 * z + rays * .1)

        aperture = max(.025, 1 - blink)
        far = sign * yaw > 1.01
        if aperture > .17 and not far:
            for g, j, rad, hue in [
                (0, 0, 15.9, black),
                (0, -1.1, 14.4, iris),
                (look, -2.1, 10.4, lambda x, y, z: tint([11, 13, 29], [50, 60, 94], z)),
            ]:
                oval(eye(g, j, .6 * aperture), [rad, 3.5, rad * .88 * aperture], hue, W, detail=32, full=False)
            for u, v, size in [(-4.4, 6, 3.6), (5, -5, 1.5), (-8, 1, 1.2)]:
                oval(eye(u + look, -5.8, v * aperture), [size, 1.5, size * aperture],
                     [255, 255, 255], W, detail=12, full=False)
        arc = (1 - blink) * 13.5 + blink * (5 if mood > 0 else -4)
        if not far:
            tube(
                [eye(u, -6 + abs(u) * 0.21, (1 - (u / 16) ** 2) * arc) for u in [-17, -11, -4, 4, 11, 17]],
                [0.35, 1.65, 2.0, 2.0, 1.65, 0.35],
                black,
                full=False,
            )
        ball([sign * 10, -51, -17], [17, 13, 12], white, fluff=2, detail=26)
        line([(0, -65, -16), (0, -65, -19), (sign * 6, -65, -22), (sign * 13, -64, -18)],
             [.7, 1.2, 1.1, .3], dark)
        for j in range(3):
            ball([sign * (11 + 4 * j), -64 + j * 1.2, -14 - (j % 2) * 3],
                 [.85, .6, .8], [161, 117, 107], full=False)
        for j in range(3):
            whiskers.append([at(sign * 19, -57, -15 - j * 4),
                             at(sign * 45, -65, -14 - j * 6),
                             at(sign * (83 - j * 3), -71, -12 - j * 13)])

    if mouth > 0.05:
        ball([0, -57, -24], [7, 4, 8 * mouth], [177, 77, 91])
        ball([0, -60, -25], [6, 3, 6 * mouth], [255, 142, 144])

    def nose(v):
        v[:, :, 0] *= 1 + .54 * v[:, :, 2]
        return v

    ball([0, -63, -13], [6.4, 4, 4.8], dark, detail=18, warp=nose)
    ball([0, -66, -12], [5.5, 1.7, 3.2], [218, 127, 121], detail=12, warp=nose)
    return whiskers


def start():
    global pts, colors, faces, count, rand
    pts = []
    colors = []
    faces = []
    count = 0
    rand = np.random.default_rng(721)


def render(name, whiskers):
    # The body supports the cat. Whiskers flex against the floor.
    lowest = min(part[:, 2].min() for part in pts)
    floor = lowest if name.startswith("roll-") or lowest < -9 else 0
    for strand in whiskers:
        for point in strand:
            point[2] = max(point[2], floor + 3)
        tube(strand, [.36, .78, .1], [87, 64, 69], 4, 8, full=False)
    p = np.vstack(pts).astype("f") / 100
    p[:, 2] -= floor / 100
    if name.startswith("reach-") or (name.startswith("pivot-") and int(name[6:]) > 8):
        p[:, 0] *= -1
    col = np.clip(np.vstack(colors) / 255, 0, 1) ** 2.18
    idx = np.vstack(faces).astype(np.int32)
    mesh = bpy.data.meshes.new(name)
    mesh.vertices.add(len(p))
    mesh.vertices.foreach_set("co", p.ravel())
    mesh.loops.add(idx.size)
    mesh.loops.foreach_set("vertex_index", idx.ravel())
    mesh.polygons.add(len(idx))
    mesh.polygons.foreach_set("loop_start", np.arange(0, idx.size, 3, dtype=np.int32))
    mesh.update()
    A = mesh.color_attributes.new(name="Pigment", type="FLOAT_COLOR", domain="POINT")
    A.data.foreach_set("color", np.column_stack([col, np.ones(len(col))]).astype("f").ravel())
    mesh.materials.append(ink)
    o = bpy.data.objects.new(name, mesh)
    s.collection.objects.link(o)
    s.render.filepath = str(root / "renders" / (name + ".png"))
    bpy.ops.render.render(scene=s.name, write_still=True)
    bpy.data.objects.remove(o, do_unlink=True)
    bpy.data.meshes.remove(mesh)


def draw(
    name,
    heading=0,
    sit=1,
    low=0,
    curl=0,
    tilt=0,
    nod=0,
    yaw=0,
    blink=0,
    mood=0,
    ears=0,
    look=0,
    mouth=0,
    step=None,
    pivot=None,
    stride_in=1,
    swish=0,
    plume=0,
    up=0,
    breathe=0,
    spread=0,
    reach=None,
    roll=0,
    stretch=0,
    hang=0,
    food=0,
    wrist_angle=0,
):
    start()
    R = rot(0, 0, heading)

    def pos(x, f, h):
        return R @ [x, -f, h]

    hip = pos(0, -54 + sit * 35, 98 - sit * 39 - low * 36 + up + hang * 22)
    sh = pos(0, 51 - sit * 38, 115 + sit * 6 - low * 53 + up - 52 * stretch + hang * 24 + breathe)
    if step is not None:
        hip[2] += stride_in * 4 * cos((step - 3) * pi / 4)
        sh[2] += stride_in * 3.4 * cos((step + 1) * pi / 4)
    shift = sin(roll)

    def rollup(p):
        if not roll:
            return p
        return rot(0, 0, heading) @ rot(0, roll, 0) @ rot(0, 0, -heading) @ (p - [0, 0, 58]) + [
            0,
            0,
            58 + 6 * abs(shift) + 23 * (1 - cos(roll)) * 0.5,
        ]

    RR = R @ rot(0, roll, 0)
    head = sh + pos(0, 25 - 12 * sit + 13 * low, 44 + 9 * sit - 33 * low + nod)
    head[2] = max(head[2], 57)
    head += pos(-curl * 32, -curl * 27, 0)
    tail = [
        hip,
        hip + pos(0, -40, 6),
        pos(-7, -114 + 57 * sit, 85 + plume * 22 - sit * 46 - low * 42 + up + hang * 10),
        pos(-26 - 32 * sit, -137 + 126 * sit, 49 + plume * 32 - 32 * sit - low * 28 + up),
        pos(-46 - 48 * sit, -151 + 197 * sit, 25 + plume * 38 + swish * 14 - sit * 26 - low * 25 + up),
        pos(-54 - 23 * sit, -173 + 247 * sit, 18 + plume * 38 + swish * 18 - sit * 25 - low * 26 + up),
    ]
    if name.startswith(("spring-", "land-", "watch-", "sniff-", "swat-")):
        # A crouch keeps the tail behind the body instead of wrapping it like a nap.
        for j in range(2, 6):
            tail[j][2] += low * 24
    elif sit > 0 or low > 0:
        for j in range(2, 6):
            t = (j - 1) / 4
            rest = pos(
                -116 * sin(t * 2.16),
                -92 + 153 * t + swish * 21 * t + curl * 3 * t,
                30 + (1 - t) * 7 + swish * t * 15,
            )
            tail[j] = lerp(tail[j], rest, max(sit, low))
    if stretch:
        # Lift the plume from its root as the shoulders sink.
        for j in range(2, 6):
            f, z = [(-108, 119), (-134, 160), (-130, 192), (-101, 203)][j - 2]
            tail[j] = lerp(tail[j], pos(-12, f, z), stretch)
    if pivot is not None:
        for j in range(2, 6):
            tail[j][0] *= 1 - (pivot / 8) ** 3
    if name.startswith(("watch-", "sniff-")):
        tail[-1][0] += 16 * low
    for j in range(2, 6):
        tail[j][2] = max(tail[j][2], 30 - max(0, j - 3) * 4)
    tail = list(map(rollup, tail))
    if roll:
        # Swing the plume out behind the hips as the body rolls over it.
        for j in range(2, 6):
            t = (j - 1) / 4
            behind = pos(-44 * t, -82 - 83 * t, 46 + 20 * t)
            tail[j] = lerp(tail[j], behind, smooth(-shift * 1.3))
    tube(
        tail,
        [9, 18, 26, 28, 22, 1],
        lambda t, p: tint([179, 132, 109], [68, 52, 65], t * 1.05),
        11,
        54,
        10,
        comb=RR @ [0, .9, -.34],
    )

    def bodycolor(t, p):
        coat = tint([255, 245, 225], [176, 135, 119], .19 + p[:, :, 2] * .0046 - t * .46)
        return coat - 17 * smooth((t - .52) * 4)[..., None]

    delta = sh - hip
    mid = (hip + sh) / 2 + pos(0, 0, 4 * (1 - sit) * (1 - low))
    tube(
        [
            rollup(p)
            for p in [
                hip - unit(delta) * 51,
                hip - unit(delta) * 34,
                hip,
                mid,
                sh,
                sh + unit(delta) * 34,
                sh + unit(delta) * 49,
            ]
        ],
        [0.1, 42, 56 - 6 * sit, 50 - 4 * sit, 51, 38, 0.1],
        bodycolor,
        10,
        84,
        12,
        comb=RR @ [0, .68, -.76],
    )
    for side in [-1, 1]:
        for front in [False, True]:
            base = (sh if front else hip) + pos(side * (32 if front else 33), sit * 18 if front else 0, -3)
            far = side == 1 and heading > 0.5
            z = 12 + (6 if far else 0)
            foot = pos(
                side * (19 if front else 42),
                (56 + 11 * sit + 32 * low + (66 if far else 82) * stretch if front else -59 + 85 * sit + 25 * low),
                z,
            )
            h = 0
            if step is not None:
                t = (step - (0 if front else 12) - (8 if side == 1 else 0)) % 16
                swing = max(0, (t - 9) / 7)
                h = sin(pi * swing) * stride_in
                lift = 9 * sin(pi * stride_in) if front else 0
                foot += pos(0, (36 - 8 * t + 128 * smooth(swing)) * stride_in, (24 if front else 20) * h**2 + lift)
                if pivot is not None:
                    # Two alternating diagonal supports per quarter turn. Move each
                    # paw between world-space anchors while the shoulders keep turning.
                    offset = 2 if (side == 1) == front else 0
                    def anchor(k):
                        angle = (1 - k / 2) * pi / 2
                        stride = (36 - 8 * t + 128 * smooth(swing)) * (1 - k / 2)
                        depth = (56 if front else -59) + stride
                        return rot(0, 0, angle) @ [side * (19 if front else 38), -depth, 12 + (6 if side == 1 else 0) * (1 - k / 2)]
                    k = int(pivot >= offset + 4)
                    u = float(smooth((pivot - offset - k * 4) / 2))
                    foot = lerp(anchor(k), anchor(k + 1), u)
                    h = sin(pi * u)
                    foot[2] += 13 * h
                base += pos(0, (foot[0] - base[0]) * 0.19 * stride_in, 0)
            if roll:
                # Let the paws clear the belly on the back, with a staggered curl.
                reach_up = (1 - cos(roll)) / 2
                foot += pos(-side * 5 * reach_up, (18 if front else -7) * reach_up,
                            -(29 + 6 * side * sin(2 * roll)) * reach_up)
            if hang:
                foot = base + pos(0, 6 * side, -88 if front else -69)
            if front and reach and side in reach:
                foot = pos(*reach[side])
            if not front and reach and 2 * side in reach:
                foot = pos(*reach[2 * side])
            # Reveal the far paws in profile. Fade the offset out over
            # stride entry so the planted walking tracks stay unchanged.
            if far:
                stance = (1 - stride_in if step is not None else 1) * smooth((heading - .5) * 1.3)
                foot += pos(0, (-21 if front else 21) * stance, 0)
            joint = lerp(base, foot, 0.5)
            if not front:
                oval(
                    rollup(lerp(base, joint, 0.28)),
                    [30, 38, 44 - 10 * low - 8 * sit],
                    lambda x, y, z: tint([254, 239, 219], [208, 172, 149], .38 + .55 * z),
                    RR,
                    11,
                    comb=RR @ [0, .45, -1],
                    detail=36,
                )
                knee = lerp(base, foot, 0.43) + pos(0, 17 + 9 * h, 6)
                heel = lerp(base, foot, 0.7) + pos(0, -13, 0)
                leg = [base, knee, heel, foot + pos(0, -3, 3), foot]
                width = [26, 21, 13, 12, 6]
            else:
                elbow = lerp(base, foot, 0.44) + pos(0, -9 - 9 * h, 4)
                wrist = lerp(base, foot, 0.8) + pos(0, -5 - 10 * h, 1)
                if name.startswith(("groom-", "wash-", "happy-", "wave-")):
                    # Fold the elbow below the chest rather than foreshortening
                    # the whole foreleg into a circle behind a raised paw.
                    bend = smooth((foot[2] - 22) / 76)
                    elbow = lerp(elbow, pos(side * 43, 54, 68 + max(0, foot[2] - 112) * .43), bend)
                    wrist = lerp(wrist, foot + pos(side * 6, -9, -26), bend)
                leg = [base, elbow, wrist, foot + pos(0, -3, 4), foot]
                width = [24, 20, 14, 13, 6]

            def legcolor(t, p):
                # Blend the upper foreleg into the coat at the shoulder.
                top = [232, 207, 191] if front else [247, 230, 211]
                return tint(top, [101, 77, 81], (t - .14) * 1.37) * (0.82 if far else 1.0)

            tube([rollup(k) for k in leg], width, legcolor, 8, 38, 3.8)
            sole = rollup(foot)
            bend_paw = wrist_angle if front and foot[2] > 20 else 0
            if roll:
                bend_paw = .56 * (1 - cos(roll))
            paw = RR @ rot(-bend_paw) if bend_paw else RR
            oval(sole, [14.5, 17, 12], np.array(white) * (0.84 if far else 1), paw, 1, detail=20)
            if bend_paw:
                oval(sole + paw @ [0, 2, -11], [7, 5, 1.5], [226, 143, 142], paw, detail=12)
            for j in [-1, 0, 1]:
                toe = sole + paw @ [j * 7, -10 + abs(j) * 2, -2]
                oval(
                    toe,
                    [6.8, 8.1, 9.1],
                    np.array(white) * (0.84 if far else 1),
                    paw,
                    detail=12,
                )
                if bend_paw:
                    oval(toe + paw @ [0, -2, -8.6], [2.6, 3, 1], [246, 168, 157], paw, detail=10)

    def ruff(v):
        x, y, z = v.transpose(2, 0, 1)
        return np.stack([x * (.28 + z), -.38 + y * .25, -1 + z * .22], axis=2)

    # Flatten the bib under the chin as the cat rolls onto its back.
    fold = smooth(1 - cos(roll))
    oval(
        rollup(sh + pos(0, 14 - 26 * fold, -2 - 8 * fold)),
        [56, 53, 52],
        lambda x, y, z: tint([228, 204, 186], white, 1.0 - 0.58 * abs(x) - 0.78 * abs(z)),
        RR,
        10,
        comb=ruff,
        detail=53,
    )
    # The front bib is laid in overlapping curved locks, centred on the sternum.
    for row, count in enumerate((15, 17)):
        for j in range(count):
            u = 2 * j / (count - 1) - 1
            sway = sin(2.7 * j + 4 * row)
            x = 51 * u + sway * 1.4
            f = 14 + 49 * (1 - u**2) ** .5 + 1.6 * cos(5 * j)
            z = 23 * abs(u) - 18 + row * 16 + 4 * sway

            if roll:
                x *= 1 - fold
                f = lerp(f, 15, fold)
                z *= 1 - fold

            def lock(dx, df, dz):
                return rollup(sh + pos(x + dx, f + df, z + dz))
            tube([lock(0, -12, 18), lock(0, -3, 1), lock(-3 * u, 1, -10),
                  lock(-13 * u + 4 * sway, -1, -22 + 6 * sway)],
                 [10, 9, 5.5, .24], lambda t, p: tint([238, 215, 200], white, .27 + .8 * t),
                 k=5, ring=14, fluff=5, comb=RR @ [-u * .72, -.45, -1])
    head = rollup(head)
    floor = None
    if roll:
        floor = min(part[:, 2].min() for part in pts)
        head[2] = max(head[2], floor + 70 + 10 * abs(shift))
    whiskers = face(head, heading * .835 + yaw, tilt, roll or spread, blink, mood, ears, look, mouth, floor)
    if food:
        bowl = rot(0, 0, .44)
        oval(bowl @ [0, -112, 14], [44, 34, 14], [93, 166, 143], bowl, detail=30)
        oval(bowl @ [0, -112, 22], [38, 29, 6], [194, 116, 66], bowl, detail=20)
    render(name, whiskers)


frames = {}


def frame(clip, i, **kw):
    name = f"{clip}-{i}"
    frames[name] = kw


for i in range(16):
    t = 2 * pi * i / 16
    frame(
        "walk",
        i,
        sit=0,
        heading=pi / 2,
        step=i,
        swish=0.35 * sin(t - 0.8),
        plume=0.52 + 0.09 * sin(t),
        nod=1.9 * sin(t * 2 - 0.7),
        tilt=0.046 * cos(2 * t),
        ears=0.04 * sin(t),
    )
for i in range(17):
    phase = 8 - abs(i - 8)
    turn = phase / 8
    frame("pivot", i, sit=0, heading=(1 - turn) * pi / 2, pivot=phase, step=0,
          yaw=(-0.29 if i < 8 else 0.29) * sin(pi * turn),
          nod=-1.22 - 4 * sin(phase * pi / 4) ** 2, tilt=0.046,
          swish=-0.25 + 0.45 * sin(turn * pi), plume=0.52)

for i in range(8):
    t = 2 * pi * i / 8
    c = cos(t)
    b = sin(t)
    frame("sit", i, breathe=1.6 * b, swish=0.18 * b, nod=-1.5 * c, tilt=0.021 * c)
    # Finish the flick before the next seated gesture.
    flick = 2 * pi * i / 7
    turn = 1 - cos(flick)
    frame("tail", i, swish=1.45 * sin(flick), ears=.42 * turn, yaw=-.29 * turn,
          spread=.15 * sin(flick), blink=.4 * turn)
    frame(
        "listen",
        i,
        spread=0.34 * sin(t * 0.5),
        yaw=0.42 * b,
        look=1.3 * b,
        ears=-0.21 + 0.12 * c,
        nod=2 + 2 * b,
    )
    # Both paws plant between strokes. The shoulder follows the loaded leg.
    beat = (0, .68, 1, .42, 0, -.72, -1, 0)[i]
    pulse = sin(pi * i / 7) ** 2
    for clip, height, depth in [("type", 44, 16), ("knead", 32, 8)]:
        knead = clip == "knead"
        frame(clip, i,
              reach={side: (side * (19 + 5 * lift), 67 + depth * lift, 12 + height * lift)
                     for side, lift in [(-1, max(0, -beat)), (1, max(0, beat))]},
              nod=-6 * abs(beat), spread=.085 * beat, swish=-.24 * beat,
              tilt=(.1 if knead else .22) * abs(beat), look=1.4 * beat,
              blink=pulse if knead else 0, mood=pulse if knead else 0)
    # The elbow bends first. Meet the tongue, then wipe past the ear and release.
    for clip, path in [
        ("groom", [(19, 12), (25, 25), (32, 54), (30, 82), (22, 102), (14, 105), (12, 108), (15, 112)]),
        ("wash", [(15, 112), (34, 145), (49, 171), (54, 181), (55, 145), (50, 94), (32, 39), (19, 12)]),
    ]:
        x, z = path[i]
        weight = (z - 12) / 100
        touch = min(1, weight)
        frame(clip, i, reach={-1: (-x, 67 + 28 * touch, z)},
              nod=-12 * touch + 5 * pulse * (1 if clip == "wash" else -1),
              tilt=.18 * touch, yaw=-.15 * weight, spread=-.13 * weight,
              blink=touch, ears=.12 * touch, swish=.36 * touch,
              mouth=(0, 0, 0, 0, .3, 1, .8, 0)[i] if clip == "groom" else 0)
    bite = sin(2 * pi * i / 7)
    frame(
        "eat",
        i,
        heading=0.44,
        low=0.61,
        sit=0,
        nod=-16 + 11 * bite,
        tilt=0.42 + 0.16 * cos(2 * pi * i / 7),
        blink=(1 - bite) * 0.46,
        mouth=0.75,
        food=1,
    )
    frame(
        "sleep",
        i,
        sit=0,
        low=1,
        heading=1.26,
        curl=1,
        yaw=-1.0,
        blink=1,
        tilt=0.26,
        spread=-0.3,
        nod=-16 + 1.5 * b,
        breathe=2 * b,
        swish=0.13 * c,
    )
    frame(
        "tuck",
        i,
        sit=0,
        low=1,
        heading=1.26,
        curl=(1 - c) / 2,
        yaw=-0.79 - 0.2 * (1 - c) / 2,
        blink=(1 - c) * 0.5,
        tilt=0.26 * (1 - c) / 2,
        spread=-0.3 * (1 - c) / 2,
        nod=-8 * (1 - c),
    )
    frame("purr", i, tilt=-.2 * pulse, nod=4 * pulse, spread=.22 * b * pulse,
          blink=min(1, 2 * pulse), mood=pulse, ears=.26 * pulse, swish=-.32 * b * pulse, mouth=.7 * pulse)
    frame(
        "carry",
        i,
        sit=0.2,
        hang=1,
        wrist_angle=.55,
        reach={side: (side * 29, 45, 35 + side * 9 * b) for side in [-1, 1]},
        spread=0.13 * b,
        swish=0.6 * c,
        ears=0.45,
        mouth=0.46,
    )
    # Enter and leave these actions in the same planted profile as stand-5.
    dip = sin(pi * i / 7) ** 2 / sin(3 * pi / 7) ** 2
    frame(
        "watch",
        i,
        heading=pi / 2 - .35 * dip,
        sit=0,
        low=.45 * dip, plume=.42, yaw=.08 * b * dip, look=1.6 * c * dip,
        swish=.72 * b * dip, nod=(-5 + 4 * b) * dip, ears=-.08 * dip, spread=.095 * c * dip,
    )
    frame(
        "sniff",
        i,
        sit=0,
        heading=pi / 2 - .3 * dip,
        low=.57 * dip, plume=.42, tilt=(.45 + .12 * b) * dip,
        nod=(-20 + 6 * c) * dip, yaw=.12 * b * dip, swish=.32 * b * dip,
    )
    lift = (0, .21, .68, 1, .97, .83, .35, 0)[i]
    frame("wave", i, tilt=-.09 * lift, wrist_angle=1.45 * lift,
          reach={1: (19 + (55 + 16 * sin(i * 2.6)) * lift, 67 + 18 * lift, 12 + 139 * lift)},
          blink=pulse, mood=lift, mouth=.65 * lift, spread=-.12 * lift, swish=-.35 * lift)
    frame("think", i, yaw=.29 * pulse, look=-2 * pulse, spread=.24 * pulse,
          swish=.48 * b * pulse, ears=-.13 * pulse, tilt=-.16 * pulse)
    frame(
        "alert",
        i,
        nod=6 * b,
        ears=0.2 + 0.28 * (1 - c),
        mouth=0.95 * (1 - c) / 2,
        tilt=-0.09,
        spread=0.18 * c,
    )
    rub = (0, .28, .82, 1, .77, 1, .35, 0)[i]
    frame("scratch", i, reach={-2: (-42 - 25 * rub, 26 + 19 * rub, 12 + 120 * rub)},
          tilt=-.14 * lift, spread=-.34 * lift, blink=lift, mood=lift, ears=.24 * rub)
    frame(
        "stretch",
        i,
        sit=0,
        heading=pi / 2,
        stretch=dip,
        plume=0.42,
        tilt=.28 * dip,
        nod=-7 * b * dip,
        blink=dip,
        mouth=.92 * dip,
    )
for i in range(6):
    b = i / 5
    frame("stride", i, sit=0, heading=pi / 2, step=0, stride_in=b,
          swish=-.251 * b, plume=.42 + .10 * b, nod=-1.224 * b, tilt=.046 * b)
    frame("repose", i, sit=0, low=1, heading=1.26, yaw=-0.79, blink=b, tilt=-0.15 * b, nod=b * 3, mood=1)
    frame("blink", i, blink=b)
    frame("settle", i, sit=1 - b, heading=b * 1.26, low=b, yaw=-0.79 * b, nod=-6 * sin(pi * b))
    frame(
        "stand",
        i,
        sit=1 - b,
        heading=b * pi / 2,
        plume=0.42 * b,
        nod=-7 * sin(pi * b),
        yaw=-0.2 * sin(pi * b),
    )
    frame(
        "happy",
        i,
        sit=1,
        tilt=-0.08 * b,
        reach={side: (side * (19 + 8 * b), 67 + 14 * b, 12 + 108 * b) for side in [-1, 1]},
        wrist_angle=1.3 * b,
        blink=b,
        mood=1,
        mouth=b,
        nod=5 * b,
    )
    frame(
        "swat",
        i,
        heading=pi / 2 - .23 * b,
        sit=0,
        low=.58 * b, plume=.42,
        reach={-1: (-19 - 11 * b, 56 + b * 96, 12 + 31 * sin(pi * b))},
        nod=-5 * b,
    )
    frame("bow", i, sit=1, tilt=0.27 * b, ears=0.32 * b, blink=b, nod=-24 * b)
for i in range(8):
    amount = float(smooth(i / 7))
    frame("lower", i, sit=0, heading=pi / 2 + (.44 - pi / 2) * amount,
          low=.61 * amount, plume=.42 * (1 - amount), nod=-16 * amount,
          tilt=.58 * amount, blink=.46 * amount, mouth=.75 * amount, food=i > 0)

for clip, compression in [("spring", [0, .14, .42, .62, .66, .54, .31, 0]),
                          ("land", [0, .35, .56, .61, .45, .23, .08, 0])]:
    for i, amount in enumerate(compression):
        lift = max(0, (i - 4) / 3) ** 2 if clip == "spring" else 0
        frame(clip, i, sit=0, heading=pi / 2, low=amount, nod=3 * lift - 8 * amount,
              plume=.42 + .1 * lift, tilt=-.12 * lift,
              reach={side: (side * 19, 56 + (42 if side < 0 else 30) * lift, 12 + 36 * lift + (6 if side > 0 else 0)) for side in [-1, 1]}
              | {side * 2: (side * 42, -59, 12 + (6 if side > 0 else 0)) for side in [-1, 1]})
for i in range(9):
    t = i / 8
    arc = sin(pi * t)
    frame("leap", i, sit=0, heading=pi / 2, plume=.52 - .10 * t,
          nod=3 * (1 - t), tilt=-.12 * (1 - t) + .18 * arc,
          reach={side: (side * 19, 56 + (42 if side < 0 else 30) * (1 - t) + (28 if side < 0 else 7) * arc,
                        12 + 36 * (1 - t) + (20 * arc if side < 0 else 6)) for side in [-1, 1]}
          | {side * 2: (side * 42, -59 - (23 if side < 0 else 5) * arc,
                        12 + (6 if side > 0 else 0) + 28 * arc) for side in [-1, 1]})

frame("repose", "ear", sit=0, low=1, heading=1.26, yaw=-0.79, ears=0.32, look=-1)
frame("repose", "breath", sit=0, low=1, heading=1.26, yaw=-0.79, breathe=2.7, nod=-0.9)
for i in range(4):
    b = i / 3
    frame(
        "rise",
        i,
        sit=0,
        heading=1.26 + 0.31 * b,
        yaw=-0.79 * (1 - b),
        low=1 - b,
        plume=0.47 * b,
        nod=-6 * sin(b * pi),
    )
    frame(
        "reach",
        i,
        sit=0,
        heading=1.2,
        low=0.85,
        yaw=-0.72 + 0.33 * b,
        reach={-1: (-27, 91 + 76 * b, 12 + 16 * sin(pi * b))},
        nod=-4 * b,
    )
for i in range(17):
    t = (i % 16) * pi / 8
    frame(
        "roll",
        i,
        heading=1.16,
        sit=0,
        low=1,
        roll=t,
        blink=sin(t / 2),
        mood=1,
        yaw=-0.5,
        mouth=0.7 * sin(t / 2),
    )


def batch(names):
    for name in names:
        draw(name, **frames[name])
    (root / "poses.json").write_text(json.dumps({name: frames[name] for name in names}))


sheet = "stand-0 stand-3 stand-5 pivot-8 walk-0 walk-5 leap-4 sleep-0".split()
batch(sheet if args[1:] else frames)
