"""Orthographic cafe model for render_cafe.py. Coordinates are (right, toward viewer, up) in centimetres.

One centimetre projects to one horizontal layout point. No source textures,
sprites, UI, device or activity information are baked into the architecture.
"""

from math import cos, sin, pi, tau, radians, copysign
import random

VIEW = (1170, 844)
WALL = 449
TILT = radians(17)
TIMES = ("day", "dusk", "night")
RUG = (577, 705, 511, 481)


def rgb(hex_code):
    def linear(c):
        v = c / 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4

    return tuple(linear(c) for c in bytes.fromhex(hex_code))


def point(at):
    x, d, h = at
    return (x / 100, -d / 100, h / 100)


def screen(d, h):
    return WALL + sin(TILT) * d - cos(TILT) * h


def ring(steps):
    for j in range(steps):
        yield tau * j / steps


def signed(v, power):
    return copysign(abs(v) ** power, v)


def shader(name, color, rough=.68, metal=False, glow=0, grain=None):
    import bpy

    m = bpy.data.materials.new("MAT-" + name)
    m.use_nodes = True
    tree = m.node_tree
    p = tree.nodes["Principled BSDF"].inputs
    base = (*rgb(color), 1)
    m.diffuse_color = p["Base Color"].default_value = base
    p["Roughness"].default_value = rough
    p["Metallic"].default_value = int(metal)
    if glow:
        p["Emission Color"].default_value = base
        p["Emission Strength"].default_value = glow
        m.cycles.emission_sampling = 'NONE'
    if grain is not None:
        # Anchor actual-scale procedural fibre and wood grain to each object.
        scales, contrast, bump = grain
        texture = tree.nodes.new("ShaderNodeTexCoord")
        scale = tree.nodes.new("ShaderNodeVectorMath")
        scale.operation = "MULTIPLY"
        scale.inputs[1].default_value = scales
        noise = tree.nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = 1
        noise.inputs["Detail"].default_value = 3
        noise.inputs["Distortion"].default_value = .28
        dye = tree.nodes.new("ShaderNodeMixRGB")
        dye.inputs["Color1"].default_value = tuple(c * (1 - contrast) for c in base)
        dye.inputs["Color2"].default_value = tuple(c * (1 + contrast) for c in base)
        normal = tree.nodes.new("ShaderNodeBump")
        normal.inputs["Strength"].default_value = bump
        normal.inputs["Distance"].default_value = .019
        tree.links.new(texture.outputs["Object"], scale.inputs[0])
        tree.links.new(scale.outputs[0], noise.inputs["Vector"])
        texture_value = noise.outputs["Fac"]
        if scales[0] >= 60:
            # Small, irregular loops catch the raking light on the upholstery.
            loops = tree.nodes.new("ShaderNodeTexVoronoi")
            loops.inputs["Scale"].default_value = 1.08
            tree.links.new(scale.outputs[0], loops.inputs["Vector"])
            stitch = tree.nodes.new("ShaderNodeMixRGB")
            stitch.inputs[0].default_value = .64
            tree.links.new(loops.outputs["Distance"], stitch.inputs[2])
            tree.links.new(texture_value, stitch.inputs[1])
            texture_value = stitch.outputs[0]
            p["Sheen Weight"].default_value = .07
        tree.links.new(texture_value, dye.inputs[0])
        tree.links.new(texture_value, normal.inputs["Height"])
        tree.links.new(dye.outputs[0], p["Base Color"])
        tree.links.new(normal.outputs[0], p["Normal"])
    return m


class Cafe:
    def __init__(self, theme):
        import bpy

        self.scene = bpy.data.scenes.new("MacLounge | Open cafe")
        self.theme = TIMES.index(theme)
        self.rug = self.machine = None
        self.rng = random.Random(12128)
        self.group = self.scene.collection
        self.m = {}
        self.palette()
        self.camera()

    def light_level(self, day, dusk, night):
        return (day, dusk, night)[self.theme]

    def palette(self):
        def mat(key, *args, **kwargs):
            self.m[key] = shader("cafe_" + key, *args, **kwargs)

        plaster = ((45, 45, 45), .10, .24)
        linen = ((62, 62, 62), .49, .33)
        oak = ((1.6, 19, 24), .46, .14)
        bamboo = ((26, 21, 2.1), .51, .24)
        mat("wall", self.light_level("f4dfc6", "f4dfc6", "bbc1ed"), .96, grain=plaster)
        mat("reveal", "fce8cf", .82, grain=plaster)
        mat("nook", "adbcad", .87, grain=plaster)
        mat("birch", "d99d64", .53, grain=oak)
        mat("golden", "efbe84", .54, grain=oak)
        mat("wood", "d39b65", .54, grain=bamboo)
        mat("reeds", "ebb781", .63, grain=bamboo)
        mat("joint", "a57550", .95)
        for i, code in enumerate(("e3b788", "deb385", "e3b382", "dcb184", "e7b88a")):
            mat("oak" + str(i), code, .54, grain=((1.7, 14, 18), .42, .11))
        mat("rug", "f6e4cd", .95, grain=((62, 19, 75), .47, .34))
        mat("welt", "fcecd7", .97, grain=linen)
        mat("trim", "e0be95", .87, grain=linen)
        mat("sheet", "faf2e4", .95, grain=linen)
        mat("lime", "ced55c", .82, grain=linen)
        mat("coral", "eba275", .91, grain=linen)
        mat("wool", "efdacd", .94, grain=linen)
        mat("sage", "9eae90", .94, grain=linen)
        mat("chambray", "9eb7c7", .94, grain=linen)
        mat("rope", "e8bf8c", .85, grain=linen)
        mat("ivory", "fff3da", .33)
        mat("stone", "f7e2c2", .54, grain=plaster)
        mat("glaze", "a4b6aa", .26)
        mat("peach", "eeaa7d", .29)
        mat("apricot", "df885a", .27)
        mat("clay", "a4573e", .43)
        mat("china", "eef0e2", .18)
        mat("pool", "75938c", .47)
        mat("flint", "7d6858", .56)
        mat("brown", "553f34", .5)
        mat("nickel", "d4cdbe", .29, metal=True)
        mat("brass", "ffc283", .34, metal=True)
        mat("wire", "684833", .72)
        mat("shade", "f2ad70", .72, glow=self.light_level(.05, .28, .61), grain=plaster)
        mat("bulb", "ffd481", .47, glow=self.light_level(4, 6, 9))
        mat("tissue", "fff1cb", .73, glow=self.light_level(.9, 1.5, 2.8))
        for i, code in enumerate(("547239", "5e8240", "738f43", "799f48", "8fa74f")):
            mat("leaf" + str(i), code, .49)
        mat("vein", "a0b256", .7)
        mat("soil", "664127", .96)

    def section(self, name):
        import bpy

        self.group = bpy.data.collections.new("Cafe | " + name)
        self.scene.collection.children.link(self.group)

    def add(self, name, at, data, material=None):
        import bpy

        obj = bpy.data.objects.new(name, data)
        obj.location = point(at)
        self.group.objects.link(obj)
        if material is not None:
            data.materials.append(self.m[material])
        return obj

    def mesh(self, name, at, material, vertices, faces, smooth=True):
        import bpy

        mesh = bpy.data.meshes.new("Mesh-" + name)
        mesh.from_pydata([point(v) for v in vertices], [], faces)
        mesh.update()
        if smooth:
            mesh.polygons.foreach_set("use_smooth", [True] * len(mesh.polygons))
        return self.add("GEO-" + name, at, mesh, material)

    @staticmethod
    def bevel(obj, radius, segments=4):
        if radius:
            edge = obj.modifiers.new("Fillet", "BEVEL")
            edge.width = radius / 100
            edge.segments = segments
            edge.harden_normals = True
            normal = obj.modifiers.new("Faces", "WEIGHTED_NORMAL")
            normal.keep_sharp = True
        return obj

    def box(self, name, at, dimensions, material, radius=0):
        w, d, h = (s / 2 for s in dimensions)
        verts = [(x, y, z) for z in (-h, h) for x, y in ((-w, -d), (w, -d), (w, d), (-w, d))]
        faces = [(0, 1, 2, 3), (7, 6, 5, 4)] + [(j, j + 4, (j + 1) % 4 + 4, (j + 1) % 4) for j in range(4)]
        return self.bevel(self.mesh(name, at, material, verts, faces, False), radius)

    def loops(self, name, at, material, rows, caps=True, smooth=True):
        n = len(rows[0])
        faces = [(j + a, j + a + n, j + b + n, j + b)
                 for j in range(0, n * (len(rows) - 1), n)
                 for a in range(n) for b in [(a + 1) % n]]
        if caps:
            faces += [tuple(range(n)), tuple(reversed(range(n * (len(rows) - 1), n * len(rows))))]
        return self.mesh(name, at, material, [p for row in rows for p in row], faces, smooth)

    def turn(self, name, at, material, profile, ratio=1, n=40, caps=True):
        rows = [[(r * cos(t), r * sin(t) * ratio, z) for t in ring(n)] for r, z in profile]
        return self.loops(name, at, material, rows, caps)

    def drum(self, name, at, radius, height, material, edge=.8, ratio=1, n=48):
        edge = min(edge, radius * .94, height * .48)
        r0 = radius - edge
        h0 = height / 2 - edge
        profile = [(r0 + edge * cos(t), s * h0 + edge * sin(t))
                   for s in (-1, 1) for j in range(5) for t in [pi * (j - (4 if s < 0 else 0)) / 8]]
        return self.turn(name, at, material, [(r0 * .5, -height / 2)] + profile + [(r0 * .5, height / 2)], ratio, n)

    def ball(self, name, at, radii, material, power=1, n=24):
        w, d, h = radii
        rows = []
        for j in range(n // 2 + 1):
            a = (2 * j / n - .5) * (pi - .002)
            c = signed(cos(a), power)
            rows.append([(w * c * signed(cos(t), power), d * c * signed(sin(t), power), h * signed(sin(a), power))
                         for t in ring(n)])
        return self.loops(name, at, material, rows)

    def tube(self, name, path, radius, material, closed=False, bevel=2):
        import bpy

        data = bpy.data.curves.new("Tube-" + name, "CURVE")
        data.dimensions = "3D"
        data.bevel_depth = radius / 100
        data.bevel_resolution = bevel
        data.use_fill_caps = not closed
        spline = data.splines.new("POLY")
        spline.points.add(len(path) - 1)
        for p, v in zip(spline.points, path):
            p.co = (*point(v), 1)
        spline.use_cyclic_u = closed
        return self.add("GEO-" + name, (0, 0, 0), data, material)

    def camera(self):
        import bpy

        cam = bpy.data.cameras.new("Cafe projection")
        cam.type, cam.sensor_fit, cam.ortho_scale = "ORTHO", "HORIZONTAL", VIEW[0] / 100
        target_z = (WALL - VIEW[1] / 2) / cos(TILT)
        at = (VIEW[0] / 2, 2200 * cos(TILT), target_z + 2200 * sin(TILT))
        obj = self.add("CAM-Open cafe", at, cam)
        obj.rotation_euler = (pi / 2 - TILT, 0, 0)
        self.scene.camera = obj

    def lamp(self, name, at, target, watts, width, color, kind="AREA"):
        import bpy
        from mathutils import Vector

        data = bpy.data.lights.new("LGT-" + name, kind)
        data.energy = watts
        data.color = color
        if kind == "AREA":
            data.shape, data.size = "DISK", width / 100
        elif kind == "SUN":
            data.angle = radians(width)
        else:
            data.shadow_soft_size = width / 100
        obj = self.add(data.name, at, data)
        obj.rotation_euler = (Vector(point(target)) - obj.location).to_track_quat("-Z", "Y").to_euler()
        return obj

    def light(self):
        import bpy

        self.section("Lighting")
        select = self.light_level
        world = bpy.data.worlds.new("Cafe daylight")
        self.scene.world = world
        world.use_nodes = True
        sky = world.node_tree.nodes["Background"]
        sky.inputs["Color"].default_value = (*select((.95, .94, 1), (1, .7, .6), (.32, .38, .9)), 1)
        sky.inputs["Strength"].default_value = select(.29, .24, .10)
        self.lamp("key", (-62, 540, 665), (560, 0, 105), select(1010, 780, 174), 290,
                  select((1, .89, .76), (1, .66, .41), (.27, .36, 1)))
        self.lamp("fill", (910, 550, 590), (810, 0, 102), select(831, 601, 171), 574,
                  select((.98, .98, 1), (1, .73, .6), (1, .63, .39)))
        self.lamp("nook", (452, -114, 220), (556, -180, 92), select(78, 72, 53), 100, select((1, .89, .78), (1, .79, .58), (1, .63, .34)))
        self.lamp("floor", (1007, 987, 565), (636, 880, 0), select(810, 728, 571), 720,
                  select((1, .95, .91), (1, .80, .68), (1, .62, .56)))
        self.lamp("window", (170, -130, 286), (411, 290, 78), select(340, 274, 94), 186,
                  select((1, .95, .83), (1, .63, .49), (.24, .41, 1)))
        self.lamp("sun", (-260, -500, 283), (0, 0, 0), select(1.1, 1.6, .09), 3.5,
                  select((1, .82, .57), (1, .46, .22), (.29, .48, 1)), "SUN")
        self.lamp("wall", (809, 112, 379), (806, 0, 230), select(27, 35, 42), 154, (1, .69, .37))
        if self.theme == 2:
            self.lamp("indigo", (70, 638, 438), (200, 661, 0), 213, 411, (.32, .34, 1))
            self.lamp("pool", (617, 737, 357), (638, 601, 0), 130, 399, (1, .64, .45))
        self.sunlight()

    def floor(self):
        self.section("Continuous oak floor")
        self.box("Underlay", (580, 590, -2.1), (1620, 1660, 2), "joint")
        for row in range(-4, 28):
            start = -235 - [0, 136, 210][row % 3]
            for j in range(6):
                self.box("Board", (start + 337 * j, 54 * row + 27, -.78), (336.6, 53.6, 1.56),
                         "oak" + str(self.rng.randrange(5)), .27)
        self.section("Wool")
        self.rug = self.group
        x, d, a, b = RUG
        self.drum("Rug", (x, d, 2.4), a, 4.8, "rug", 1.9, b / a, 288)
        for r, z, size, material in ((4.2, 5, 3.8, "welt"), (11, 4.8, 1.24, "trim"), (15, 5.25, 2.23, "welt")):
            self.tube("Bound edge", [(x + (a-r) * cos(t), d + (b-r) * sin(t), z) for t in ring(360)],
                      size, material, closed=True, bevel=3)
        t = .65
        at = (x + (a + 6) * cos(t), d + (b + 6) * sin(t), 1.5)
        self.box("Woven tab", at, (21, 37, 2.8), "lime", 1.3).rotation_euler.z = -t
        for k in (-4, 0, 4):
            u = at[0] + 5 * cos(t) - k * sin(t)
            v = at[1] + 5 * sin(t) + k * cos(t)
            self.box("Thread", (u, v, 2.9), (1.3, 2.3, .4), "sheet", .12).rotation_euler.z = -t

    def walls(self):
        self.section("Architecture")
        # Four pieces around the daylight opening, one arched passage.
        for x1, x2, lo, hi in ((-280, 49, -2, 655), (49, 421, -2, 116), (49, 421, 359, 655),
                              (421, 462, -2, 655), (614, 1450, -2, 655)):
            self.box("Plaster", ((x1 + x2) / 2, -9, (lo + hi) / 2), (x2 - x1, 18, hi - lo), "wall")
        arch = [(538 + 76 * cos(pi * j / 60), 178 + 76 * sin(pi * j / 60)) for j in range(61)]
        shape = arch + [(462, 655), (614, 655)]
        n = len(shape)
        faces = [tuple(range(n)), tuple(reversed(range(n, 2*n)))]
        faces += [(j, j+n, (j+1) % n+n, (j+1) % n) for j in range(n)]
        self.mesh("Arch head", (0, 0, 0), "wall", [(x, d, z) for d in (-18, 0) for x, z in shape], faces, False)
        self.box("Inner plaster", (537, -180, 268), (211, 14, 540), "nook", .8)
        self.box("Inner skirting", (537, -170, 6), (212, 6, 12), "birch", 1)
        self.tube("Rounded reveal", [(614, 1, -1)] + [(x, 1, z) for x, z in arch] + [(462, 1, -1)],
                  8.6, "reveal", bevel=5)
        for x, w in ((215, 480), (910, 574)):
            self.box("Skirt", (x, 2.1, 7.3), (w, 4.2, 14.6), "golden", 1.1)
        for dx in (-1, 1):
            for dz in (-1, 1):
                tile = self.ball("Ceramic petal", (538 + dx*13.1, 3.5, 309 + dz*13.1),
                                 (12.4, 4.6, 12.4), "ivory", .55, n=32)
                tile.rotation_euler.y = .05 * dx * dz

    def window(self):
        self.section("Window")
        for x in (48, 422):
            self.box("Window casing", (x, -3, 237), (12, 28, 249), "reveal", 1.8)
        self.box("Window head", (235, -3, 358), (380, 29, 12), "reveal", 2)
        self.box("Window sill", (235, -1, 117), (389, 36, 13), "ivory", 2.6)
        self.box("Sill edge", (235, 11, 111), (382, 12, 7), "golden", 2.1)
        self.box("Mullion", (189, -7, 237), (7, 12, 234), "ivory", 1.4)
        self.box("Transom", (235, -6, 296), (373, 12, 7), "ivory", 1.4)
        self.tube("Rail", [(20, 23, 373), (450, 23, 373)], 5.8, "birch", bevel=4)
        for x in (18, 452):
            self.ball("Finial", (x, 23, 373), (7, 7, 7), "golden")
        for sign in (1, -1):
            centre = 235 - 180 * sign
            panels = []
            for k in range(65):
                v = k / 64
                gather = min(1, ((v-.74)/.73)**2)
                width = 39 + 32 * gather
                row = []
                for j in range(89):
                    u = j / 88
                    wave = tau * (4.6 * u + .036 * sin(pi * v))
                    x = centre + sign * ((u-.5) * width - 5 + 11 * gather)
                    depth = 19 + (6 + gather) * cos(wave)
                    z = 370 - v * 282 + sin(wave) * v
                    row.append((x, depth, z))
                panels.append(row)
            faces = [(i, i+1, i+90, i+89) for i in range(89*64) if i % 89 < 88]
            cloth = self.mesh("Gathered flax", (0, 0, 0), "sage", [p for r in panels for p in r], faces)
            cloth.modifiers.new("Hem", "SOLIDIFY").thickness = .016
            self.bevel(cloth, .46, 2)
            path = [(centre - sign*5 + 22 * cos(t), 19 + 10.7 * sin(t), 161 + 4 * sign * cos(t)) for t in ring(56)]
            self.tube("Tie", path, 4.8, "golden", closed=True, bevel=4)

    def hills(self):
        import bpy

        self.section("Distant garden")
        select = self.light_level

        def paint(key, color, gradient=None):
            # The tiny model outside is seen through the opening only.
            m = bpy.data.materials.new("MAT-garden_" + key)
            self.m[key] = m
            m.use_nodes = True
            m.cycles.emission_sampling = "NONE"
            tree = m.node_tree
            em = tree.nodes.new("ShaderNodeEmission")
            em.inputs["Strength"].default_value = select(3.31, 3.46, 2.47)
            em.inputs["Color"].default_value = (*rgb(color), 1)
            tree.links.new(em.outputs[0], tree.nodes["Material Output"].inputs["Surface"])
            if gradient:
                xyz = tree.nodes.new("ShaderNodeTexCoord")
                z = tree.nodes.new("ShaderNodeSeparateXYZ")
                ramp = tree.nodes.new("ShaderNodeValToRGB")
                ramp.color_ramp.elements[0].color = (*rgb(color), 1)
                ramp.color_ramp.elements[0].position = select(.32, .46, .29)
                ramp.color_ramp.elements[1].color = (*rgb(gradient), 1)
                ramp.color_ramp.elements[1].position = .94
                tree.links.new(xyz.outputs["Generated"], z.inputs[0])
                tree.links.new(z.outputs["Z"], ramp.inputs[0])
                tree.links.new(ramp.outputs["Color"], em.inputs["Color"])

        paint("sky", select("ffedd6", "ffb080", "2555a9"), select("8dcef9", "8584c5", "101952"))
        paint("far", select("c5cfce", "c49099", "1c3869"))
        paint("bluehill", select("8daeb3", "8e778a", "1e335c"))
        paint("pine", select("86a59a", "856978", "192447"))
        paint("linden", select("91ae78", "975954", "1d2251"))
        paint("moss", select("adc684", "b97f58", "222552"))
        paint("tower", select("8299ab", "715675", "4a4e84"))
        paint("roof", select("f2d8b5", "fbb584", "ffd794"))
        paint("snow", select("fbf2dc", "ffd2a8", "ffdfaf"))
        self.box("Sky", (233, -322, 129), (526, 2, 308), "sky")
        if self.theme == 2:
            stars = random.Random(8429)
            for _ in range(29):
                self.ball("Star", (stars.uniform(78, 383), -296, stars.uniform(138, 252)),
                          (.59, .59, .59), "snow", n=10)
            self.ball("Waxing moon", (301, -284, 191), (11, 11, 11), "snow")
        for depth, level, phase, material in ((242, 154, 1, "far"), (178, 149, 2, "bluehill"),
                                                (132, 126, 3, "pine"), (70, 118, 4, "linden")):
            path = []
            for j in range(209):
                x = j * 2 + 25
                y = level + 12 * cos(j * .054 + phase) + 4.3 * sin(j * .12 + phase) + self.rng.uniform(-.8, .8)
                path.append((x, -depth, y))
            path += [(441, -depth, 20), (25, -depth, 20)]
            self.mesh("Garden ridge", (0, 0, 0), material, path, [tuple(range(len(path)))], False)
        # A narrow observation deck, tapered shaft and antenna break the second ridge.
        self.turn("Lookout", (332, -192, 156), "tower", [(2.7, -17), (1.8, 12), (4.3, 15),
                                                          (4.2, 19), (1.9, 21), (1.2, 23)], n=20)
        self.drum("Deck", (332, -192, 174), 4.4, 1.4, "far", .2, n=20)
        self.drum("Antenna", (332, -192, 187), .52, 20, "tower", .2, n=12)
        self.ball("Beacon", (332, -192, 197), (.85, .85, .85), "roof", n=10)
        for i in range(28):
            x = self.rng.choice([140, 255, 337]) + self.rng.uniform(-26, 26)
            # Separate the fronts of overlapping houses along the camera rays.
            # Preserve each roof's projected height and its position in the skyline.
            retreat = .026 * i
            self.box("Distant house", (x, -100-retreat, self.rng.uniform(119, 126)-retreat*sin(TILT)/cos(TILT)),
                     (self.rng.uniform(3, 6), 4, self.rng.uniform(6, 17)), "roof" if i % 4 == 0 else "far")
        for i in range(127):
            x = self.rng.uniform(36, 423)
            h = 112 + 11 * cos(x / 32) + self.rng.uniform(-8, 4)
            r = self.rng.uniform(3, 11)
            self.ball("Copse", (x, self.rng.uniform(-94, -34), h),
                      (r, r, r * self.rng.uniform(.94, 1.53)), self.rng.choice(("linden", "pine", "moss")), n=12)
        for ob in self.group.objects:
            ob.visible_shadow = ob.visible_diffuse = ob.visible_glossy = False

    def bench(self):
        self.section("Window seat")
        self.box("Kick", (249, 48, 5), (362, 77, 10), "wood", 4.8)
        self.box("Chest", (249, 49, 28), (378, 82, 48), "wood", 11)
        self.box("Bead", (249, 49, 51), (378, 83, 6), "golden", 2.95)
        for i in range(3):
            x = 123 + i * 126
            self.ball("Seat pad", (x, 53, 69), (63.5, 43.4, 16.5), "coral", .40, n=56)
            self.tube("Piping", [(x + 63.1 * signed(cos(t), .4), 53 + 43.4 * signed(sin(t), .4), 65)
                                  for t in ring(100)], .82, "peach", closed=True)
        for x, slant, mat in ((121, -10, "sheet"), (390, 8, "chambray"), (346, 9, "wool")):
            pillow = self.ball("Cushion", (x, 47 + (x == 346)*15, 109), (31, 13, 32), mat, .45, n=40)
            pillow.rotation_euler = (-.2, radians(slant), -.047)
        for t in ring(4):
            self.ball("Linden pillow", (163 + 12 * cos(t), 70, 104 + 12 * sin(t)), (13, 12, 13), "lime")
        self.ball("Button", (163, 80, 104), (4, 2.5, 4), "golden")

    def pendant(self, x, d, z):
        self.section("Pleated pendant")
        self.tube("Flex", [(x, d, z + 49), (x, d, 630)], 1.02, "wire")
        self.drum("Ferrule", (x, d, z + 49), 5, 9, "brass", 1.3)
        # Curved, folded shell and a separate ivory diffuser under the shade.
        rows = []
        for j in range(23):
            t = pi/2 * j/24
            r = 46.4 * cos(t) ** 1.2
            h = 47.5 * sin(t)
            row = []
            for a in ring(168):
                radius = r * (1 + .066 * cos(28 * a))
                row.append((radius * cos(a), radius * sin(a), h))
            rows.append(row)
        shade = self.loops("Pleated linen", (x, d, z), "shade", rows, False)
        shade.modifiers.new("Linen lining", "SOLIDIFY").thickness = .009
        self.drum("Diffuser", (x, d, z-1.6), 46.2, 4.2, "tissue", .77)
        self.ball("Porcelain bulb", (x, d, z - 8.6), (8, 8, 7.3), "bulb")
        self.tube("Brass rim", [(x + 46.3 * cos(t), d + 46.3 * sin(t), z) for t in ring(80)],
                  1.21, "brass", closed=True)
        # Adjustable brass knuckle keeps a sliver of the lit diffuser in view.
        from mathutils import Matrix, Vector

        pivot = Vector(point((x, d, z + 48)))
        spin = Matrix.Rotation(radians(-23), 4, "X")
        for obj in self.group.objects:
            if obj.name.startswith(("GEO-Flex", "GEO-Ferrule")):
                continue
            obj.location = pivot + spin @ (obj.location - pivot)
            obj.rotation_euler.x = radians(-23)
        self.lamp("pendant", (x, d+23, z-12), (x, 23, z-96), self.light_level(20, 42, 68), 40, (1, .57, .22))

    def pill(self, name, at, size, material, radius, bevel):
        w, d, h = size
        outline = [(sx*(w/2-radius) + radius*cos(t), sy*(d/2-radius) + radius*sin(t))
                   for i, (sx, sy) in enumerate(((1, 1), (-1, 1), (-1, -1), (1, -1)))
                   for j in range(17) for t in [(i + j / 16) * pi/2]]
        rows = [[(x, y, z) for x, y in outline] for z in (-h/2, h/2)]
        return self.bevel(self.loops(name, at, material, rows, True, False), bevel, 5)

    def cup(self, at, color="china", size=1, side=1):
        x, d, z = at
        profile = [(6, 0), (7, .2), (9.2, 3), (10.3, 10), (10.7, 17.8), (10.6, 18.4),
                   (9.9, 18.7), (9.3, 18.6), (9, 18), (8.6, 9), (7, 4), (5, 2.7), (3, 2.4)]
        self.turn("Cup", at, color, [(r * size, h * size) for r, h in profile], n=32)
        path = [(x + size*side*(10 + 6 * cos(t)), d, z + size*(10 + 5.5 * sin(t)))
                for i in range(23) for t in [(i-11)*.165]]
        self.tube("Handle", path, 1.21 * size, color)

    def espresso(self):
        self.section("Espresso")
        self.machine = self.group
        x, d, z = 712, 59, 118
        for dx in (-31, 31):
            for dd in (-14, 14):
                self.drum("Foot", (x + dx, d + dd, z + 2), 5, 5, "brown")
        self.box("Body", (x, d - 13, z + 35), (87, 27, 65), "apricot", 7)
        self.box("Back", (x, d + 1, z + 32), (79, 6, 43), "clay", 2.7)
        self.box("Tray", (x, d, z + 10), (87, 56, 14), "peach", 4.7)
        self.box("Slotted rack", (x - 6, d + 15, z + 17.1), (57, 19, 2), "nickel", .98)
        for dx in range(-29, 22, 5):
            self.box("Slot", (x + dx, d + 16, z + 18.16), (1.4, 14, .36), "flint", .15)
        self.box("Tank", (x, d, z + 60), (87, 54, 22), "apricot", 6.4)
        self.box("Hot plate", (x, d, z + 70), (74, 39, 3), "brass", 1.27)
        for dx in (-26, -14):
            self.ball("Dial", (x + dx, d + 28, z + 60), (4.6, 2.7, 4.6), "nickel")
            self.ball("Dial face", (x + dx, d + 29.5, z + 60), (3.2, 1.8, 3.2), "ivory")
            self.tube("Needle", [(x+dx, d+31.2, z+60), (x+dx+1, d+31.2, z+62.2)], .47, "flint")
        self.ball("Switch", (x+28, d+27.5, z+60), (2.7, 2.3, 2.7), "lime")
        for radius, height, size in ((12, 47, 7), (9, 42, 5), (5, 39, 4)):
            self.drum("Group", (x-5, d+14, z+height), radius, size, "nickel", .73)
        self.tube("Handle", [(x-9, d+15, z+42), (x-22, d+28, z+41), (x-31, d+33, z+39.5)], 1.54, "nickel")
        self.tube("Grip", [(x-22, d+28, z+41), (x-34, d+35, z+39)], 2.39, "brown")
        self.drum("Valve", (x+28, d+12, z+46), 4, 6, "brass")
        self.tube("Milk wand", [(x+28, d+12, z+44), (x+28, d+12, z+40),
                                (x+32, d+17, z+36), (x+34, d+20, z+25)], 1.24, "nickel")
        self.cup((x-5, d+16, z+18), "china", .79)
        for dx, side in ((-21, -1), (-1, 1), (21, 1)):
            self.cup((x+dx, d, z+71.6), "ivory", .76, side)

    def cloche(self):
        self.section("Pastry")
        m = self.m["glass"] = shader("bell", "f6f9ed", .14)
        nodes, links = m.node_tree.nodes, m.node_tree.links
        mix = nodes.new("ShaderNodeMixShader")
        edge = nodes.new("ShaderNodeFresnel")
        edge.inputs[0].default_value = 1.36
        clear = nodes.new("ShaderNodeBsdfTransparent")
        links.new(edge.outputs[0], mix.inputs[0])
        links.new(clear.outputs[0], mix.inputs[1])
        links.new(nodes["Principled BSDF"].outputs[0], mix.inputs[2])
        links.new(mix.outputs[0], nodes["Material Output"].inputs[0])
        x, d, z = 828, 67, 118
        self.drum("Stand", (x, d, z+3), 22, 6, "birch", .9)
        self.drum("Lip", (x, d, z+8), 27, 5, "golden", 1.9)
        self.drum("Plate", (x, d, z+11), 22, 2, "ivory", .75)
        self.drum("Sponge", (x, d, z+17), 15.6, 10, "coral", 2.2)
        self.drum("Cream", (x, d, z+23), 15.8, 5, "ivory", 2.4)
        for t in ring(6):
            self.ball("Berry", (x+9*cos(t), d+9*sin(t), z+27), (2.65, 2.65, 3.5), "clay", n=14)
        profile = [(23, 10), (23, 12), (22, 32), (21, 37), (19, 40), (14, 43), (8, 44), (.2, 44)]
        self.turn("Bell", (x, d, z), "glass", profile, n=56, caps=False).visible_shadow = False
        self.ball("Finial", (x, d, z+47), (3.7, 3.7, 3.7), "brass")
        self.tube("Rim", [(x+23*cos(t), d+23*sin(t), z+11) for t in ring(56)], .63, "ivory", True)

    def bar(self):
        self.section("Coffee bar")
        self.pill("Plinth", (826, 62, 6), (340, 110, 12), "birch", 28, 2.4)
        self.pill("Apron", (826, 62, 58), (335, 107, 99), "wood", 29, 2.1)
        for j in range(29):
            self.drum("Reed", (686 + 10*j, 115, 57.4), 4.96, 96, "reeds", .81, .88, n=20)
        for sign in (-1, 1):
            for i in range(1, 5):
                a = i * .342
                self.drum("Reed", (826 + sign * (140 + 28*sin(a)), 87 + 28*cos(a), 57.4),
                          4.96, 96, "reeds", .81, .94, n=20)
        self.pill("Edge", (826, 62, 106), (349, 121, 7), "golden", 34, 1.8)
        self.pill("Stone", (826, 62, 112), (355, 125, 12), "stone", 35, 4)
        for z, x, w in ((224, 813, 278), (292, 822, 315)):
            self.pill("Shelf", (x, 21, z), (w, 44, 11), "birch", 21, 4.5)
            for sign in (-1, 1):
                self.box("Bracket", (x + sign*(w/2-38), 13, z-6), (8, 22, 11), "golden", 3.5)
        for j, color in enumerate(("glaze", "ivory", "peach", "china", "pool")):
            self.cup((713 + j * 33, 23, 229.5), color, 1.07)
        for j, color in enumerate(("glaze", "china", "peach")):
            self.cup((784 + j * 35, 23, 297.5), color, 1.13)
        for start, z in ((686, 297.5), (882, 229.5)):
            for j, color in enumerate(("glaze", "ivory", "peach", "golden", "stone")):
                h = (38, 46, 50, 43, 34)[j]
                self.box("Book", (start + 12*j, 18, z+h/2), (11.5, 27, h), color, 1.8)
                if j in (0, 3):
                    self.box("Band", (start + 12*j, 31.3, z + h - 10), (10.7, .8, 1.6), "golden", .2)

    def tower(self):
        self.section("Cat tree")
        self.drum("Padding", (1091, 60, 9), 67, 18, "wool", 7, .74, n=64)
        for x, d, z, r in ((1120, 71, 65, 14), (1056, 65, 124, 13), (1105, 40, 186, 13)):
            height = z - 18
            times = int(height / 2.47)
            turns = [(r+.65*cos(tau*j/5), height*j/(5*times)) for j in range(5*times+1)]
            self.turn("Sisal post", (x, d, 18), "rope", turns, n=32)
        for x, d, z, r in ((1124, 71, 72, 38), (1058, 68, 131, 39), (1097, 45, 194, 57)):
            self.drum("Landing", (x, d, z), r, 16, "wool", 7.4, .85, n=64)
        self.turn("Slumber basket", (1097, 45, 193), "sheet",
                  [(51, 1), (55, 3), (57, 6), (57, 19), (55, 23), (52, 26), (46, 26),
                   (43, 24), (41, 19), (41, 7), (42, 5), (51, 1)], .85, n=64, caps=False)
        self.drum("Nest", (1097, 45, 203), 41, 8, "coral", 3.8, .85, n=56)

    def pot(self, at, radius, height, material):
        x, d, z = at
        self.turn("Pot", at, material,
                  [(radius*r, height*h) for r, h in ((.67, 0), (.78, .01), (.89, .09), (.96, .23), (1, .7),
                                                       (.995, .93), (.97, .975), (.92, 1), (.84, 1), (.81, .96),
                                                       (.80, .77), (.77, .72), (.60, .68))])
        self.drum("Soil", (x, d, z + .887*height), radius*.82, 1.2, "soil", .4)

    def leaf(self, start, axis, width, arch, roll, material, split=False):
        # The blade bows along both axes and curls toward its tip.
        from mathutils import Vector

        p = Vector(start)
        a = Vector(axis)
        normal = Vector((0, cos(roll), sin(roll)))
        u = normal.cross(a).normalized()
        n = a.cross(u).normalized()
        rows = 32 if split else 16
        verts, faces, vein = [], [], []
        for i in range(rows+1):
            t = i / rows
            bulge = sin(pi * t)
            mid = p + t * a + Vector((0, .16 * arch * bulge, arch * bulge))
            vein.append(mid + n * .23)
            for j in range(7):
                v = j/3 - 1
                slot = 1
                if split and (i if v > 0 else i-2) in (9, 15, 21) and abs(v) > .32:
                    slot = .5 if abs(v) < .8 else .36
                r = max(.019, bulge**.71) * width * slot
                verts.append(mid + u * (v * r) - n * ((.12*abs(v) + .16*v*v)*r))
                if i and j:
                    k = i*7+j
                    faces.append((k-8, k-1, k, k-7))
        leaf = self.mesh("Leaf", (0, 0, 0), material, verts, faces)
        leaf.modifiers.new("Blade", "SOLIDIFY").thickness = .0029
        if width > 8:
            self.tube("Midrib", vein, min(.48, width * .025), "vein", bevel=1)

    def plant(self, at, scale, split):
        x, d, z = at
        self.pot(at, 36*scale, 72*scale, "stone")
        shoots = [(-57, 149, -8, -44, 15), (17, 187, -8, 55, 43), (-19, 195, -10, -8, 61),
                  (3, 121, 13, 49, 34), (-9, 174, 8, -42, 21), (15, 174, 11, 54, 8),
                  (2, 137, 17, -46, -1), (3, 212, -2, 36, 46)]
        if split:
            shoots = [(-15, 193, -3, -73, -36), (19, 149, -2, 65, -37), (6, 242, -11, 48, -40),
                      (-3, 133, 13, -55, -35), (-18, 200, 7, 26, -69), (27, 188, 6, 74, -4),
                      (15, 177, 17, 35, -66), (12, 234, 2, -73, -12)]
        for i, (ox, height, dd, dx, dz) in enumerate(shoots):
            path = []
            for j in range(15):
                t = j / 14
                path.append((x + scale * (ox * (.21+.79*t**1.55)), d + scale*dd*(.4+.6*t),
                             z + scale * (63 + (height-63) * t)))
            self.tube("Stem", path, 1.38*scale, "leaf1")
            lean = self.rng.uniform(-14, 12)
            axis = (dx * scale, lean * scale, dz * scale)
            self.leaf(path[-1], axis, (27 if split else 16)*scale,
                      (14 if split else 12)*scale, .25 + .13*(i%4), "leaf" + str((i+1) % 5), split)

    def plants(self):
        self.section("Leaves")
        self.plant((46, 99, 0), 1.02, False)
        self.plant((592, -112, 0), .48, True)
        self.pot((946, 26, 297.5), 17, 23, "ivory")
        for j in range(3):
            points = []
            for k in range(20):
                u = k/19
                x = 946 + (25+12*j) * sin(min(1, u*3.7)*pi/2) + 8*sin(11*u)
                if j == 2:
                    x = 944 - 33 * sin(pi * u * .85)
                d = 26 + 28 * min(1, u*6)
                z = 319 + 11 * sin(min(1, u*3)*pi) - u*u * (112, 82, 49)[j]
                points.append((x, d, z))
                if (k % 2 == 0 and k < 18) or k == 19:
                    self.leaf((x, d, z), ((-1)**(k//2)*14, 6, 8-28*u), 8.2, 4, .28, "leaf" + str((k+j)%5))
            self.tube("Vine", points, .91, "leaf0")
        self.pot((889, 19, 297.5), 15.2, 23, "stone")
        for i in range(-3, 4):
            self.leaf((889, 19, 318), (10*i, i%2*12, 38-9*abs(i)), 5.8, 10, .65, "leaf" + str(i % 5))
        x, d, z = 930, 61, 118
        self.turn("Vase", (x, d, z), "ivory", [(12, 0), (16, .8), (20, 6), (21, 13), (19, 19),
                                                 (13, 24), (9, 26), (8, 31), (6, 31), (6, 26), (9, 21)])
        for j in range(12):
            a = j * 2.4
            w = 10 + 21 * (j / 11)**.5
            length = 71 - 12 * (w / 31)**2 + self.rng.uniform(-6, 7)
            path = [(x + w * cos(a) * t*t, d + w*sin(a)*t*t, z + 25 + (length-25) * (1-(1-t)**1.5))
                    for i in range(11) for t in [i/10]]
            self.tube("Flower stem", path, .62, "leaf3", bevel=1)
            self.leaf(path[5], (13*cos(a), 4, 4+13*sin(a)), 3.7, 3.8, .27, "leaf2")
            xx, dd, zz = path[-1]
            for t in ring(5):
                self.ball("Petal", (xx + 3 * cos(t), dd, zz+2.8*sin(t)), (2.5, 2, 2.43), "sheet", n=10)
            self.ball("Centre", (xx, dd + 1.3, zz), (2.2, 2, 2.13), "peach", n=10)

    def sunlight(self):
        select = self.light_level
        self.lamp("side light", (-500, -360, 310), (0, 0, 0), select(7.4, 6.1, .42), 2.8,
                  select((1, .89, .66), (1, .63, .32), (.27, .45, 1)), "SUN")
        self.lamp("high window", (-500, 240, 285), (0, 0, 0), select(5.1, 3.6, .08), 3.0,
                  select((1, .92, .75), (1, .69, .43), (.3, .43, 1)), "SUN")
        self.section("West window off camera")
        # This second opening breaks up the daylight on both plaster and wool.
        def screen(d0, d1, z0, z1):
            return self.box("Louvre", (-150, (d0+d1)/2, (z0+z1)/2), (4, d1-d0, z1-z0), "wall")

        for low, high in ((-200, 80), (635, 2200)):
            screen(-1500, 2900, low, high)
        for low, high in ((-1500, -8), (1290, 2900)):
            screen(low, high, 79, 636)
        screen(230, 1290, 474, 636)
        for d in (164, 370, 762, 990):
            screen(d-21, d+21, 80, 429)
        for h in (436, 484, 535):
            screen(-8, 230, h-13, h+13)
        # A high transom lights only the upper wall, not the floor.
        self.box("Parapet", (-1280, 1834, 962), (3, 2170, 1980), "wall")
        # Silhouettes of a branch just outside the west window.
        self.tube("Branch", [(-135, d, 140+.62*d+15*sin(d/49)) for d in range(-5, 357, 12)],
                  4.2, "leaf0")
        for j in range(10):
            d = 20 + j*32
            z = 140 + .62*d + 15*sin(d/49)
            for sign in (-1, 1):
                self.ball("Canopy", (-136, d+sign*23, z-sign*25), (3, 13+j%3, 38), "leaf2", n=14
                          ).rotation_euler.x = .55 + .49*sign + .12*(j%3)


    def relief(self):
        self.section("Coffee and hills")
        x, d, z = 516, -168, 121
        self.box("Relief frame", (x, d, z), (64, 11, 76), "birch", 4.6)
        self.box("Inlay", (x, d+5.7, z), (55, 3.6, 66), "ivory", 1.75)
        self.ball("Sun", (x+10, d+7.6, z+15), (10, 1.55, 10), "apricot", n=36)
        for i, (height, material) in enumerate(((3, "glaze"), (-5, "pool"))):
            edge = [(u, d+8.2+i, z+height + (-1)**i*6.5*cos((u-490)*pi/50)) for u in range(490, 543)]
            path = edge + [(542, d+8.2+i, z-31), (490, d+8.2+i, z-31)]
            relief = self.mesh("Hills", (0, 0, 0), material, path, [tuple(reversed(range(len(path))))], False)
            relief.modifiers.new("Clay", "SOLIDIFY").thickness = .007
        self.ball("Saucer", (x, d+10, z-21), (16, 1.86, 2), "ivory")
        self.ball("Teacup", (x-1.4, d+10, z-14), (10, 2, 7), "ivory", .58, n=32)
        self.ball("Espresso", (x-1.4, d+11, z-8.8), (9, 1.5, 1.2), "flint")
        self.tube("Ear", [(x+10+4*cos(t), d+11, z-13+4*sin(t)) for t in ring(32)], 1.43, "ivory", True)


    def build(self):
        self.hills()
        self.floor()
        self.walls()
        self.window()
        self.relief()
        self.bench()
        self.bar()
        self.espresso()
        self.cloche()
        self.tower()
        self.plants()
        self.pendant(538, 58, 384)
        self.pendant(789, 83, 393)
        self.pendant(1033, 65, 359)
        self.light()
        return self.scene
