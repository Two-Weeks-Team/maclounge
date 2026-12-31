"""Procedural C9 companions, drawn on the room's 400 x 320 stage.

In a Blender 5.2 background process, runpy.run_path(...)[
    "render_batch"](directory, [("shiba", "walk", 0), ...])
writes one transparent PNG and one pose record per request. Finish with
python3 -B Art/Lounge/cafe_animals.py RENDERS NEW_STRIP_DIRECTORY.

The room generator is a standalone program that renders on import. The
sampled surfaces, swept rings, tapered locks and contact tracks below are
adapted from companion.py so that neither program runs the other's batch.
Only the three local appearance keys go into the art. Their owners and
the cause or timing of any delivery stay with the caller.
"""

import hashlib
import json
import sys
from math import cos, pi, sin
from pathlib import Path
from typing import NamedTuple

import numpy as np


class Coat(NamedTuple):
    base: tuple
    shade: tuple
    iris: tuple
    rim: tuple
    cloth: tuple
    head: tuple
    width: float
    fluff: float


COATS = {
    "shiba": Coat((238, 156, 94), (188, 95, 53), (226, 151, 78), (87, 43, 32),
                  (181, 204, 93), (68, 56, 60), 1.03, 5),
    "charcoal": Coat((100, 88, 94), (53, 48, 60), (255, 197, 71), (134, 69, 21),
                     (253, 147, 108), (71, 56, 59), 1.08, 7),
    "tabby": Coat((247, 167, 96), (166, 74, 36), (191, 211, 95), (58, 89, 56),
                  (116, 184, 223), (65, 55, 57), .96, 9),
}
# Durations at the room's scale. Walking and delivery advance by distance.
CLIPS = {"walk": (16, 610), "sit": (8, 2100), "carry": (16, 610), "listen": (8, 1550), "sleep": (8, 3200)}
SIZE = (400, 320)
GROUND = (200, 302)
CREAM = (255, 248, 232)
CHOCOLATE = (52, 35, 40)
IDENTITY = np.eye(3)


def rot(x=0, y=0, z=0):
    from mathutils import Euler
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


class Animal:
    """One independent mesh, in art pixels. +X right, -Y toward camera, +Z up."""

    def __init__(self, pet, clip, frame):
        self.coat = COATS[pet]
        self.dog = pet == "shiba"
        self.tabby = pet == "tabby"
        self.walk = clip in ("walk", "carry")
        self.carry = clip == "carry"
        self.asleep = clip == "sleep"
        self.sit = not self.walk and not self.asleep
        self.listen = clip == "listen"
        self.frame = frame
        self.t = 2 * pi * frame / CLIPS[clip][0]
        self.R = rot(z=pi / 2 if self.walk else 1.26 if self.asleep else 0)
        self.pts, self.colors, self.faces = [], [], []
        self.count = 0
        self.rand = np.random.default_rng(721)
        self.data = {"key": [pet, clip, frame], "feet": {}}

    def pos(self, x, f, h):
        return self.R @ [x, -f, h]

    def add(self, p, c, idx):
        self.pts.append(p.reshape(-1, 3))
        self.colors.append(np.broadcast_to(c, p.shape).reshape(-1, 3))
        self.faces.append(idx.reshape(-1, 3) + self.count)
        self.count += p.size // 3

    def surface(self, p, n, c, fluff=0, comb=(0, 0, -1), full=True):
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
        self.add(p, c, ids)
        if not fluff:
            return

        # Grow tapered locks from fixed mesh coordinates. A lock's root and
        # colour stay attached to the coat as the head and legs turn.
        r = self.rand.random((N, M, 5))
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
        self.add(lock, paint, triangles)

    def oval(self, o, scale, color, R=IDENTITY, fluff=0, comb=(0, 0, -1), detail=16, full=True, warp=None):
        h = detail
        a, b = np.meshgrid(np.linspace(0, 2 * pi, 2 * h, endpoint=False), np.linspace(-pi / 2, pi / 2, h + 1))
        v = np.stack([np.cos(a) * np.cos(b), np.sin(a) * np.cos(b), np.sin(b)], axis=2)
        c = color(*v.transpose(2, 0, 1)) if callable(color) else color
        u = v if warp is None else warp(v.copy())
        if callable(comb):
            comb = comb(v) @ R.T
        self.surface(o + (u * scale) @ R.T, (v / scale) @ R.T, c, fluff, comb, full)

    def tube(self, control, radii, color, k=6, ring=16, fluff=0, comb=(0, 0, -1), full=True):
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
        # Keep the ring seam stable when the axis crosses vertical.
        ref = self.R[:, 0] if abs(T[0] @ self.R[:, 0]) < .96 else self.R[:, 1]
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
        self.surface(p, n, hue, fluff, comb, full)

    def body(self):
        pos, t = self.pos, self.t
        sit, low = self.sit, self.asleep
        self.hip = pos(0, -54 + sit * 35, 98 - sit * 39 - low * 36)
        self.shoulder = pos(0, 51 - sit * 38, 115 + sit * 6 - low * 53)
        if self.walk:
            self.hip[2] += 4 * cos(2 * t - 3 * pi / 4)
            self.shoulder[2] += 3.4 * cos(2 * t + pi / 4)
        else:
            self.shoulder[2] += (2.2 if low else 1.6) * sin(t)
        hip, sh = self.hip, self.shoulder
        self.data.update(hip=hip.tolist(), shoulder=sh.tolist())
        axis = unit(sh - hip)
        mid = (hip + sh) / 2 + pos(0, 0, 4 * self.walk)

        def bodycolor(u, p):
            # The markings follow the spine parameter, including the breathing motion.
            z = (p - hip - (sh - hip) * u[..., None])[..., 2]
            c = tint(self.coat.base, self.coat.shade, .32 + .005 * z - .15 * u)
            if self.tabby:
                stripes = np.cos(2 * pi * (7.6 * u - .0038 * z + .05 * np.cos(z * .15)))
                c = tint(c, self.coat.shade, smooth((stripes - .28) * 1.6) * smooth(.75 + z / 42) * .88)
            belly = smooth((-z - 14) / 25) * (.4 if sit else .95)
            return tint(c, CREAM, belly) * (1 - .095 * smooth((u - .53) * 4)[..., None])

        self.tube([hip - axis * 51, hip - axis * 34, hip, mid, sh, sh + axis * 34, sh + axis * 49],
                  np.array([.1, 42, 56 - 6 * sit, 48 - 4 * sit, 51, 38, .1]) * self.coat.width,
                  bodycolor, k=14, ring=96, fluff=self.coat.fluff, comb=self.R @ [0, .68, -.76])
        for side in (-1, 1):
            for front in (False, True):
                self.leg(side, front)

        def bib(x, y, z):
            patch = 1.2 - abs(x) - .35 * abs(z) + .035 * np.sin(30 * x)
            return tint(self.coat.base, CREAM, (patch + .04) * (1.32 if self.dog else 1.08))

        def comb(v):
            x, y, z = v.transpose(2, 0, 1)
            return np.stack([x * (.32 + z), -.38 + y * .25, -1 + z * .22], axis=2)

        # Press the bib down under the fabric to avoid stray locks through the fold.
        bib_fluff = self.coat.fluff if low else 2.5
        self.oval(sh + pos(0, 12, -2), [51, 47, 49], bib, self.R, bib_fluff, comb, detail=58)
        if not low:
            self.kerchief()

    def leg(self, side, front):
        pos, sit, low = self.pos, self.sit, self.asleep
        far = side == 1 and not sit
        base = (self.shoulder if front else self.hip) + pos(side * (32 if front else 33), sit * 18 * front, -3)
        foot = pos(side * (19 if front else 42), 56 + 11 * sit + 32 * low if front else -59 + 85 * sit + 25 * low,
                   12 + (6 if far else 0))
        swing = 0
        if self.walk:
            # Offsets 0, 8, 12, 4. Through the wrap the two loaded near paws
            # lose exactly eight pixels of local X for eight gained on the floor.
            phase = (self.frame - (0 if front else 12) - 8 * (side == 1)) % 16
            u = max(0, (phase - 9) / 7)
            swing = sin(pi * u)
            foot += pos(0, 36 - 8 * phase + 128 * smooth(u), (24 if front else 20) * swing ** 2)
            base += pos(0, (foot[0] - base[0]) * .19, 0)
        elif far:
            foot += pos(0, -21 if front else 21, 0)
        key = ("far" if side > 0 else "near") + ("Front" if front else "Hind")
        self.data["feet"][key] = foot.tolist()
        if front:
            elbow = lerp(base, foot, .44) + pos(0, -9 - (13 if self.dog else 9) * swing, 4)
            wrist = lerp(base, foot, .80) + pos(0, -5 - 10 * swing, 1)
            leg = [base, elbow, wrist, foot + pos(0, -3, 4), foot]
            width = [24, 20, 14, 13, 6]
        else:
            def haunch(x, y, z):
                c = tint(self.coat.base, self.coat.shade, .30 + .1 * z)
                if self.tabby:
                    c = tint(c, self.coat.shade, .88 * smooth(1.5 * np.cos(9 * z + y) - .55))
                return tint(c, CREAM, -.5 - z + .55 * y)

            self.oval(lerp(base, foot, .14), [30 * self.coat.width, 38, 44 - 10 * low - 8 * sit],
                      haunch, self.R, self.coat.fluff, comb=self.R @ [0, .45, -1], detail=44)
            knee = lerp(base, foot, .43) + pos(0, 17 + (12 if self.dog else 9) * swing, 6)
            heel = lerp(base, foot, .7) + pos(0, -13 - 4 * swing, 0)
            leg = [base, knee, heel, foot + pos(0, -3, 3), foot]
            width = [26, 21, 13, 12, 6]

        def stockings(u, p):
            c = tint(self.coat.base, self.coat.shade, .25 + .29 * u)
            if self.tabby:
                c = tint(c, self.coat.shade, smooth(1.6 * np.cos(24 * u) - .55) * .92)
            cuff = .35 if self.dog else .48 if self.tabby else .61
            coat = tint(c, CREAM, (u - cuff) * 5.2)
            return coat * (.79 if far else 1) * (.89 + .11 * smooth(u * 3)[..., None])

        self.tube(leg, np.array(width) * self.coat.width, stockings, 9, 42, 3.8)
        paw = np.array(CREAM) * (.82 if far else 1)
        self.oval(foot, [14.5, 17, 12], paw, self.R, 1, detail=20)
        for j in (-1, 0, 1):
            toe = foot + pos(j * 7, 10 - abs(j) * 2, -2)
            self.oval(toe, [6.8, 8.1, 9.1], paw, self.R, detail=14)

    def tail(self):
        t, pos = self.t, self.pos
        if self.asleep:
            # Bring the tip in front of the tucked paws without masking the muzzle.
            path = [self.hip, self.hip + pos(0, -40, 4), pos(-59, -55, 35), pos(-100, -25, 30),
                    pos(-113, 21, 27), pos(-103, 64 + 2 * cos(t), 27 + 1.8 * cos(t - .9))]
            widths = [10, 18, 25, 25, 20, 1]
        elif self.dog:
            # An open spiral over the rump. The tip trails the root as it wags.
            if self.walk:
                def curl(u, r, z):
                    wag = sin(2 * t - 1.6 * u)
                    reach = r + (4 + 8 * u) * wag
                    return pos(-23 - 12 * u + 16 * wag, -reach, z + 7 * u * sin(t - u))

                path = [self.hip, curl(0, 82, 113), curl(.2, 126, 125), curl(.4, 142, 162),
                        curl(.57, 120, 197), curl(.75, 82, 190), curl(.9, 75, 161), curl(1, 104, 152)]
                widths = [12, 17, 23, 25, 25, 21, 14, .6]
            else:
                # Fold the far side toward the floor. Keep the cream tip clear
                # of the cream cheek, even at the peak of a listening turn.
                path = [self.hip]
                for j, (x, z) in enumerate(((60, 43), (111, 45), (146, 72), (136, 111),
                                            (102, 119), (92, 92), (108, 76), (123, 89))):
                    u = j / 7
                    wag = sin(t - u * 1.7)
                    path.append(pos(-x + 4 * wag, -24 + 47 * u + 9 * wag, z + 6 * u * sin(t - u)))
                widths = [12, 20, 23, 23, 21, 18, 15, 11, .6]
        elif self.walk:
            plume = .52 + .09 * sin(t)
            swish = .35 * sin(t - .8)
            path = [self.hip, self.hip + pos(0, -40, 6), pos(-7, -114, 85 + plume * 22),
                    pos(-26, -137, 49 + plume * 32), pos(-46, -151, 25 + plume * 38 + swish * 14),
                    pos(-54, -173, 18 + plume * 38 + swish * 18)]
            if not self.tabby:
                for j in range(2, 6):
                    path[j][2] += (j - 1) * (10 + 4 * sin(t - j * .38))
            widths = [9, 17, 22, 22, 17, 1]
        else:
            sign = -1 if self.tabby else 1
            path = [self.hip, self.hip + pos(0, -40, 6), pos(sign * 71, -49, 33),
                    pos(sign * 117, -8, 29), pos(sign * 119, 18, 33 + 3 * sin(t - .4)),
                    pos(sign * (96 + 4 * sin(t)), 65, 40 + 6 * sin(t - 1))]
            widths = [9, 18, 24, 23, 18, 1]

        def color(u, p):
            if self.dog:
                return tint(self.coat.base, CREAM, (u - .44) * 3 + .10)
            if self.tabby:
                rings = smooth(1.35 * np.sin(u * 8.8 * pi) + .18)
                c = tint(self.coat.base, self.coat.shade, .83 * rings)
                return tint(c, CREAM, 16 * (u - .83))
            return tint(self.coat.base, self.coat.shade, .06 + .84 * u)

        self.data["tail"] = [p.tolist() for p in path]
        self.tube(path, widths, color, 15, 58, 8 if not self.tabby else 11, comb=self.R @ [0, .9, -.34])

    def kerchief(self):
        # Surface of a kerchief draped around the shoulder, in neck coordinates.
        # The back rises into the nape. A shallow fold runs along the rolled rim.
        a, v = np.meshgrid(np.linspace(0, 2 * pi, 120, endpoint=False), np.linspace(0, 1, 27))
        front = np.cos(a)
        point = np.maximum(front, 0) ** 5
        tuck = 2.7 * np.sin(v * pi * 2.8) * (1 - v) + 1.3 * np.cos(4 * a)
        flutter = 2 * sin(2 * self.t - .8) if self.walk else .6 * sin(self.t - .8)
        width = 59.5 + tuck + 1.8 * v
        x = width * np.sin(a)
        f = 10 + (57 + tuck + 2 * np.sin(pi * v)) * front - 6 * point * v ** 2
        high = 14 + (3 if self.walk else 0) - (12 if self.walk else 9) * front
        high -= np.maximum(-front, 0) ** 4 * 12
        if self.walk:
            high -= 4.5 * (1 - np.abs(front))
        z = high - (19 + point * (19 - flutter)) * v
        xyz = self.shoulder + np.stack([x, -f, z], axis=2) @ self.R.T
        normals = np.stack([np.sin(a), -front, .17 * np.cos(2.8 * pi * v) + .11 * front], axis=2)
        cloth = np.array(self.coat.cloth)
        shade = .91 + .12 * v + .075 * np.cos(5 * pi * v) * (1 - v) + .035 * np.cos(7 * a)
        # The inside of the fold is still dyed cloth when a lifted chin reveals it.
        daylight = (normals @ self.R.T) @ np.array([-.38, -.47, .80])
        shade *= .91 + .13 * daylight
        self.surface(xyz, normals @ self.R.T, cloth * shade[..., None], full=False)

        def at(x, f, z):
            return self.shoulder + self.pos(x, f, z + (1 if self.walk else 0))

        self.oval(at(-60, 16, 4), [9, 10, 9], cloth * 1.05, self.R)
        for side in (-1, 1):
            self.oval(at(-62, 16 + 8 * side, -4 + flutter), [5, 6, 13], cloth * (.95 + .09 * side),
                      self.R @ rot(-side * .69, .29, 0))

    def expression(self):
        t = self.t
        if self.walk:
            pitch = (.055 if self.dog else .046) * cos(2 * t) + .04 * self.carry
            yaw = 1.225 + .03 * sin(t - .45)
            roll = .03 * sin(t)
            nod = (2.25 if self.dog else 1.9) * sin(2 * t - .7) - 2 * self.carry
            ears = .055 * sin(t - .4)
            blink, look = 0, .9 + .3 * sin(t)
        elif self.asleep:
            pitch, yaw, roll = .24, .09, -.23
            nod, blink, look = -16 + 1.2 * sin(t - .5), 1, 0
            ears = .17 + .07 * max(0, cos(t + .8)) ** 4
        elif self.listen:
            turn = (1 - cos(t)) * .5
            yaw = (.32 if self.tabby else -.36) * sin(t)
            roll = (.26 if self.dog else -.25 if self.tabby else .28) * turn
            pitch = .021 - .10 * turn
            nod = -1.5 + 4.7 * turn + 1.3 * sin(t)
            blink, look = 0, 1.7 * sin(t + .38)
            ears = -.14 * turn + .05 * sin(t)
        else:
            yaw = .055 * sin(t)
            roll, pitch = .035 * sin(t), .021 * cos(t)
            nod, ears = -1.5 * cos(t), .06 * sin(t) + .05 * sin(2 * t)
            blink = smooth((cos(t - pi) - .62) / .38)
            look = .58 * sin(t)
        head = self.shoulder + self.pos(0, 25 - 12 * self.sit + 13 * self.asleep,
                                        44 + 9 * self.sit - 33 * self.asleep + nod)
        if self.asleep:
            head += self.pos(-32, -27, 0)
            head[2] = 61 + .85 * sin(t - .3)
        self.head = head
        self.H = rot(z=yaw) @ rot(pitch, roll, 0)
        self.blink, self.look, self.yaw = float(blink), look, yaw
        self.ears = ears
        self.data.update(head=head.tolist(), pitch=pitch, yaw=yaw, roll=roll,
                         blink=self.blink, look=look, ears=[], nose=None)

    def at(self, x, y, z):
        return self.head + self.H @ [x, y, z]

    def face(self):
        def fur(x, y, z):
            base, shade = self.coat.base, self.coat.shade
            irregular = .013 * np.sin(41 * x + 23 * z)
            if self.dog:
                # Urajiro cheeks and the two pale spots above the eyes.
                patch = -.12 - z + .1 * abs(x) - .135 * np.exp(-((abs(x) - .43) / .22) ** 2)
                brow = ((abs(x) - .39) / .127) ** 2 + ((z - .44 - .25 * (abs(x) - .39)) / .11) ** 2
                c = tint(base, shade, .32 * np.abs(x) + .10 * z)
                return tint(c, CREAM, np.maximum(1.36 - .94 * brow, (patch + irregular) * 6.5))
            if self.tabby:
                # Stripes narrow toward the brow. The central fork follows the skull.
                brow = abs(x) - .12 * z + irregular
                stripes = np.maximum(np.exp(-((brow - .33) / .074) ** 2),
                                     np.exp(-((brow - .60) / .080) ** 2))
                crown = stripes * smooth((z - .24 - .18 * abs(x)) * 4)
                cheek = smooth(1.45 * np.cos(22 * z - 5 * abs(x)) - .08)
                cheek *= smooth((abs(x) - .54) * 4) * smooth((.34 - z) * 4)
                c = tint(base, shade, np.maximum(crown, .86 * cheek))
                blaze = .40 - abs(x) - .42 * z - .18 * np.cos(3.8 * z)
                return tint(c, CREAM, (blaze + irregular) * 7)
            chin = -.21 - z - 1.6 * x ** 2 + irregular
            c = tint(shade, base, .86 - .33 * abs(x) + .18 * z)
            return tint(c, CREAM, chin * 7)

        def shape(v):
            x, y, z = v.transpose(2, 0, 1)
            cheek = np.exp(-(((z + .28) / .43) ** 2))
            x *= 1 + cheek * (.10 + .016 * np.sin(32 * z + 6 * y))
            y += .11 * cheek * x ** 2
            z -= .09 * cheek * x ** 2
            return v

        def cheeks(v):
            x, y, z = v.transpose(2, 0, 1)
            return np.stack([1.18 * x, .45 + .38 * y, -.84 + .74 * z], axis=2)

        cheek_fluff = self.coat.fluff * (.70 if self.walk else 1)
        self.oval(self.head, self.coat.head, fur, self.H, cheek_fluff, cheeks, detail=84, warp=shape)
        for sign in (-1, 1):
            self.ear(sign)
            if sign * self.yaw < 1.01:
                self.eye(sign)
        self.muzzle()

    def ear(self, sign):
        dog = self.dog
        cue = .060 * sin(self.t - .44 * sign) + self.ears
        if self.asleep:
            cue *= .6
        root = self.at(sign * (38 if dog else 39), 0, 33)
        E = self.H @ rot(.10, sign * ((.19 if dog else .36) + cue), sign * .24)
        self.data["ears"].append((root + E @ [0, 0, 50]).tolist())

        def shape(q):
            q[:, :, 0] *= 1 - (.48 if dog else .68) * q[:, :, 2]
            return q

        def outer(x, y, z):
            return tint(self.coat.base, self.coat.shade, .42 + .52 * z)

        self.oval(root + E @ [0, 2, 10], [24, 15, 39], outer, E, 4, detail=35, warp=shape)
        self.oval(root + E @ [sign, -9, 10], [16, 9, 31],
                  lambda x, y, z: tint((148, 72, 71), (255, 185, 161), .88 - .50 * z),
                  E, detail=32, warp=shape)
        self.oval(root + E @ [0, -14, 1], [15, 5, 12], CREAM if dog else self.coat.base,
                  E, 8, comb=E @ [sign * .7, 0, .9], detail=26, warp=shape)

    def eye(self, sign):
        size = 14.1 if self.dog else 15.8
        W = self.H @ rot(0, sign * -.04, sign * .36)
        center = self.at(sign * (27 if self.dog else 26), -52.8, 1)

        def eye(u, v, w):
            return center + W @ [u, v, w]

        def iris(x, y, z):
            ray = .065 * np.cos(31 * np.arctan2(z, x))
            return tint(self.coat.rim, self.coat.iris, .32 - .87 * z + ray)

        opening = 1 - self.blink
        if opening > .12:
            layers = [(0, 0, size, CHOCOLATE), (0, -1.1, size - 1.5, iris),
                      (self.look, -2.1, size * .66, lambda x, y, z: tint((17, 13, 25), (62, 49, 57), z))]
            for x, y, r, color in layers:
                self.oval(eye(x, y, .6 * opening), [r, 3.5, .91 * r * opening], color, W, detail=34, full=False)
            for u, v, r in [(-4.4, 6, 3.5), (5, -5, 1.6), (-8, 1, 1.1)]:
                self.oval(eye(u + self.look, -5.8, v * opening), [r, 1.5, r * opening],
                          (255, 255, 255), W, detail=14, full=False)
        arc = opening * size * .87 + self.blink * (-4 if self.asleep else 4)
        self.tube([eye(u * size, -6 + abs(u * size) * .21, (1 - u ** 2) * arc)
                   for u in (-1.06, -.69, -.25, .25, .69, 1.06)],
                  [.35, 1.65, 2.0, 2.0, 1.65, .35], (40, 29, 37), full=False)

    def muzzle(self):
        dog = self.dog
        depth = 77 if dog else 65

        def ball(center, scale, color, **kw):
            self.oval(self.at(*center), scale, color, self.H, **kw)

        def line(points, radii, color):
            self.tube([self.at(*v) for v in points], radii, color, 5, 10, full=False)

        # Raise the muzzle and taper its plane into a longer snout for the dog.
        if dog:
            ball((0, -52, -15), (25, 23, 17), CREAM, fluff=2, detail=32)
            if not self.carry and not self.asleep:
                height = 9.7 + 1.4 * sin(2 * self.t - .55)
                ball((0, -59, -27), (19, 15, 11.2), CREAM, fluff=1, detail=28)
                ball((0, -68, -26), (15, 8, height), CHOCOLATE)
                ball((0, -72, -28), (9.5, 4.8, height * .82), (248, 132, 130))
                line([(0, -77, -27), (0, -77.3, -30), (0, -77, -32)], [.65, .64, .16], (203, 85, 92))
        for sign in (-1, 1):
            ball((sign * 10, -depth + 14, -17), (17, 13, 12), CREAM, fluff=2, detail=29)
            line([(0, -depth, -16), (0, -depth, -20), (sign * 7, -depth, -23), (sign * 15, -depth + 1, -18)],
                 [.7, 1.2, 1.1, .3], CHOCOLATE)
            for j in range(3):
                ball((sign * (11 + j * 4), -depth + 1 + j * 1.2, -14 - (j % 2) * 3),
                     (.85, .6, .8), (161, 117, 107), full=False)
            if not dog:
                for j in range(3):
                    strand = [self.at(sign * 19, -57, -15 - j * 4),
                              self.at(sign * 45, -65, -14 - j * 6),
                              self.at(sign * (83 - j * 3), -71, -12 - j * 13)]
                    for point in strand:
                        point[2] = max(point[2], 3)
                    self.tube(strand, [.42, .84, .12], (109, 69, 56) if self.tabby else (232, 206, 184),
                              4, 8, full=False)

        def shape(q):
            q[:, :, 0] *= 1 + .46 * q[:, :, 2]
            return q

        self.data["nose"] = self.at(0, -depth, -13).tolist()
        if dog:
            ball((0, -depth, -12), (9.3, 6, 6.8), CHOCOLATE, detail=22, warp=shape)
            ball((-2, -depth - 5.6, -9.8), (3, 1, 1.2), (184, 154, 142))
            for sign in (-1, 1):
                ball((sign * 4.8, -depth - 4.8, -13), (1.7, .9, 1.7), (23, 16, 22))
        else:
            ball((0, -depth + 2, -13), (6.4, 4, 4.8), CHOCOLATE, detail=18, warp=shape)
            ball((0, -depth - 1, -12), (5.5, 1.7, 3.2), (234, 137, 128), detail=16, warp=shape)
        if self.carry:
            self.letter(self.at(0, -depth, -22))

    def letter(self, bite):
        # Tilt the folded note about the exact point gripped between the lips.
        # Give it enough yaw to show the fold on a 128 pt stage.
        swing = .10 + .13 * sin(2 * self.t - .74)
        M = rot(.10, -swing, .27 + .06 * cos(self.t))
        self.data["bite"] = bite.tolist()
        self.data["swing"] = swing

        def at(x, z, d=0):
            return bite + M @ [x, d, z]

        def triangle(a, b, c, color):
            self.add(np.array([a, b, c]), np.array(color), np.array([[0, 1, 2]]))

        a, b, c, d = at(-30, 0), at(30, 0), at(30, -42), at(-30, -42)
        tip = at(0, -24, -1)
        triangle(a, d, tip, (255, 232, 187))
        triangle(d, c, tip, (255, 247, 222))
        triangle(c, b, tip, (246, 217, 174))
        triangle(a, tip, b, (255, 252, 235))
        for path, radius in [([a, b], .9), ([b, c], 1.4), ([c, d], 1.5), ([d, a], 1.2),
                             ([a, tip], .85), ([b, tip], .85)]:
            self.tube(path, [radius, radius], (162, 100, 58), k=2, ring=8, full=False)
        self.oval(at(0, -23, -2), (6.1, 1.7, 6.1), (199, 69, 44), M)
        self.oval(at(0, -23, -3.4), (4.8, 1, 4.8), (255, 134, 77), M)

    def build(self):
        self.body()
        self.tail()
        self.expression()
        self.face()
        points = np.vstack(self.pts)
        # Only compress the undercoat at contact. Never translate a whole
        # pose to follow moving whiskers, a plume or a twitching ear.
        points[:, 2] = np.maximum(-.35, points[:, 2])
        self.data["bounds"] = [points.min(axis=0).tolist(), points.max(axis=0).tolist()]
        return points, np.vstack(self.colors), np.vstack(self.faces)


def stage(samples):
    import bpy

    scene = bpy.data.scenes.new("MacLounge | Cafe")
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.render.threads_mode = "FIXED"
    scene.render.threads = 1
    scene.cycles.samples = samples
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = 0
    scene.render.film_transparent = True
    scene.render.resolution_x, scene.render.resolution_y = SIZE
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    scene.render.image_settings.color_depth = "8"
    scene.view_settings.view_transform = "Standard"
    camera = bpy.data.cameras.new("Cafe | Profile")
    camera.type = "ORTHO"
    camera.ortho_scale = SIZE[0] / 100
    obj = bpy.data.objects.new("Cafe | Camera", camera)
    scene.collection.objects.link(obj)
    obj.location = (0, -9, (GROUND[1] - SIZE[1] / 2) / 100)
    obj.rotation_euler = (pi / 2, 0, 0)
    scene.camera = obj
    ink = bpy.data.materials.new("Cafe | Pigment")
    ink.use_nodes = True
    nodes = ink.node_tree.nodes
    nodes.clear()
    pigment = nodes.new("ShaderNodeVertexColor")
    pigment.layer_name = "Pigment"
    emission = nodes.new("ShaderNodeEmission")
    out = nodes.new("ShaderNodeOutputMaterial")
    ink.node_tree.links.new(pigment.outputs[0], emission.inputs[0])
    ink.node_tree.links.new(emission.outputs[0], out.inputs[0])
    return scene, ink


def render(scene, ink, animal, path):
    import bpy

    coords, colors, triangles = animal.build()
    vertices = (coords / 100).astype(np.float32)
    idx = triangles.astype(np.int32)
    col = np.clip(colors / 255, 0, 1) ** 2.18
    mesh = bpy.data.meshes.new(path.stem)
    mesh.vertices.add(len(vertices))
    mesh.vertices.foreach_set("co", vertices.ravel())
    mesh.loops.add(idx.size)
    mesh.loops.foreach_set("vertex_index", idx.ravel())
    mesh.polygons.add(len(idx))
    mesh.polygons.foreach_set("loop_start", np.arange(0, idx.size, 3, dtype=np.int32))
    mesh.update()
    attribute = mesh.color_attributes.new(name="Pigment", type="FLOAT_COLOR", domain="POINT")
    attribute.data.foreach_set("color", np.column_stack([col, np.ones(len(col))]).astype("f").ravel())
    mesh.materials.append(ink)
    obj = bpy.data.objects.new("GEO-" + path.stem, mesh)
    scene.collection.objects.link(obj)
    try:
        scene.view_layers[0].update()
        if scene.camera is None:
            raise RuntimeError("Missing profile camera")
        scene.render.filepath = str(path)
        status = bpy.ops.render.render(scene=scene.name, write_still=True)
        if "FINISHED" not in status or not path.is_file():
            raise RuntimeError(f"Could not render {path}")
    finally:
        bpy.data.objects.remove(obj, do_unlink=True)
        bpy.data.meshes.remove(mesh)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stem(pet, clip, frame):
    if pet not in COATS or clip not in CLIPS or not 0 <= frame < CLIPS[clip][0]:
        raise ValueError((pet, clip, frame))
    return f"cafe-{pet}-{clip}-{frame:02d}"


def render_batch(directory, keys, samples=16):
    """Background Blender only. Request a small batch, with a fresh directory per revision."""
    import bpy

    if not bpy.app.background:
        raise RuntimeError("Use a background Blender session")
    root = Path(directory).resolve()
    root.mkdir(parents=True, exist_ok=True)
    scene, ink = stage(samples)
    version = {"generator": digest(Path(__file__)), "samples": samples,
               "blender": bpy.app.version_string, "numpy": np.__version__}
    done, skipped = [], []
    for key in keys:
        name = stem(*key)
        path, record = root / (name + ".png"), root / (name + ".json")
        if path.exists() or record.exists():
            data = json.loads(record.read_text())
            if data["version"] != version or data["png"] != digest(path) or data["key"] != list(key):
                raise ValueError(f"Stale or partial output at {path}")
            skipped.append(name)
            continue
        animal = Animal(*key)
        render(scene, ink, animal, path)
        record.write_text(json.dumps(dict(animal.data, version=version, png=digest(path))))
        done.append(name)
    return {"status": "ok", "version": version, "directory": str(root), "done": done,
            "skipped": skipped, "threads": scene.render.threads}


def keys():
    for pet in COATS:
        for clip, (frames, _) in CLIPS.items():
            for i in range(frames):
                yield pet, clip, i


def validate_tile(image, key):
    _, clip, frame = key
    name = stem(*key)
    if image.size != SIZE or image.mode != "RGBA":
        raise ValueError(f"Wrong size or color mode at {name}")
    bounds = image.getchannel("A").getbbox()
    if not bounds or min(bounds[:2]) <= 0 or bounds[2] >= SIZE[0] or bounds[3] >= SIZE[1]:
        raise ValueError(f"Blank or cropped tile at {name}")
    # At 10 and 11 both near paws are up. The two loaded far paws sit
    # six pixels higher in the room's perspective. Never crop to the bbox.
    moving = clip in ("walk", "carry")
    far_only = moving and frame in (10, 11)
    floor = GROUND[1] - (6 if far_only else 0)
    alpha = np.asarray(image.getchannel("A"))
    band = alpha[floor - 3:floor + 1]
    if not floor <= bounds[3] <= GROUND[1] + 2 or np.count_nonzero(band >= 128) <= 25:
        raise ValueError(f"Off the floor at {name}")
    if moving:
        for start, x0 in ((0, 293), (12, 178)):
            phase = (frame - start) % 16
            if phase <= 9:
                x = x0 - 8 * phase
                contacts = np.nonzero(band[:, x - 22:x + 23] >= 128)[1]
                if len(contacts) <= 25 or abs(contacts.mean() - 22) > 1:
                    raise ValueError(f"Sliding paw at {name}")


def pack(renders, destination):
    """Pack only a complete, same-version take. Keep the room and previous outputs intact."""
    from PIL import Image

    version = None
    for key in keys():
        name = stem(*key)
        record = json.loads((renders / (name + ".json")).read_text())
        if version is None:
            version = record["version"]
            if version["samples"] != 16 or version["generator"] != digest(Path(__file__)):
                raise ValueError(f"Use this revision and 16 samples at {name}")
        if record["version"] != version or record["key"] != list(key):
            raise ValueError(f"Mixed or misordered take at {name}")
        path = renders / (name + ".png")
        if digest(path) != record["png"]:
            raise ValueError(f"Altered frame at {name}")
        with Image.open(path) as image:
            validate_tile(image, key)
    destination.mkdir(parents=True)
    manifest = {
        "version": 1,
        "tilePixels": list(SIZE),
        "feetPixels": list(GROUND),
        "appearances": list(COATS),
        "actions": {clip: {"frames": count, "cyclic": True, "durationMs": ms,
                           "advancePixels": 128 if clip in ("walk", "carry") else 0}
                    for clip, (count, ms) in CLIPS.items()},
        "strips": {},
    }
    width, height = SIZE
    for pet in COATS:
        for clip, (frames, _) in CLIPS.items():
            strip = Image.new("RGBA", (frames * width, height))
            for i in range(frames):
                with Image.open(renders / (stem(pet, clip, i) + ".png")) as image:
                    strip.paste(image, (i * width, 0))
            name = f"cafe-{pet}-{clip}"
            path = destination / (name + ".webp")
            strip.save(path, quality=91, alpha_quality=95, method=6)
            with Image.open(path) as decoded:
                if decoded.size != strip.size or decoded.n_frames != 1:
                    raise ValueError(f"Invalid horizontal strip at {name}")
                for i in range(frames):
                    tile = decoded.crop((i * width, 0, (i + 1) * width, height))
                    validate_tile(tile, (pet, clip, i))
            manifest["strips"][name] = digest(path)
    (destination / "cafe-animals.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: cafe_animals.py RENDERS NEW_STRIP_DIRECTORY")
    pack(*map(Path, sys.argv[1:]))
