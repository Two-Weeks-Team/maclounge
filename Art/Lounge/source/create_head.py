import math

import bpy


def build_head(materials):
    """Build the feline head. Animate each eye's Blink shape key from 0 to 1."""
    head_objects = []
    blink_eyes = []

    def clamp(value):
        return min(1.0, max(0.0, value))

    def smooth(low, high, value):
        t = clamp((value - low) / (high - low))
        return t * t * (3.0 - 2.0 * t)

    def mix(a, b, weight):
        return tuple(left + (right - left) * weight for left, right in zip(a, b))

    def gaussian(value, center, width):
        return math.exp(-((value - center) / width) ** 2)

    def srgb(values):
        return tuple((v / 12.92) if v < 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in values)

    def painted(name, roughness, fur=False):
        material = bpy.data.materials.new(name)
        material.use_nodes = True
        tree = material.node_tree
        shader = tree.nodes.get('Principled BSDF')
        shader.inputs['Roughness'].default_value = roughness
        pigment = tree.nodes.new('ShaderNodeVertexColor')
        pigment.layer_name = 'Pigment'
        tree.links.new(pigment.outputs['Color'], shader.inputs['Base Color'])
        if fur:
            shader.inputs['Sheen Weight'].default_value = 0.18
            coord = tree.nodes.new('ShaderNodeTexCoord')
            grain = tree.nodes.new('ShaderNodeTexNoise')
            grain.inputs['Scale'].default_value = 115
            grain.inputs['Detail'].default_value = 2.0
            bump = tree.nodes.new('ShaderNodeBump')
            bump.inputs['Strength'].default_value = 0.16
            bump.inputs['Distance'].default_value = 0.006
            tree.links.new(coord.outputs['Generated'], grain.inputs['Vector'])
            tree.links.new(grain.outputs['Fac'], bump.inputs['Height'])
            tree.links.new(bump.outputs['Normal'], shader.inputs['Normal'])
        return material

    def make_mesh(name, vertices, faces, material, colors=None, origin=(0.0, 0.0, 0.0)):
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata(vertices, [], faces)
        mesh.update()
        mesh.materials.append(material)
        if colors is not None:
            color_attribute = mesh.color_attributes.new(name='Pigment', type='FLOAT_COLOR', domain='POINT')
            for item, color in zip(color_attribute.data, colors):
                item.color = (*color, 1.0)
        obj = bpy.data.objects.new(name, mesh)
        obj.location = origin
        bpy.context.scene.collection.objects.link(obj)
        for polygon in mesh.polygons:
            polygon.use_smooth = True
        head_objects.append(obj)
        return obj

    def ring_faces(ring_count, sides, reverse=False):
        faces = []
        for ring in range(ring_count - 1):
            for side in range(sides):
                a = ring * sides + side
                b = ring * sides + (side + 1) % sides
                face = (a, a + sides, b + sides, b)
                faces.append(face[::-1] if reverse else face)
        return faces

    def strand(name, points, radii, thickness, material):
        curve = bpy.data.curves.new(name, type='CURVE')
        curve.dimensions = '3D'
        curve.resolution_u = 8
        curve.bevel_depth = thickness
        curve.bevel_resolution = 2
        curve.materials.append(material)
        spline = curve.splines.new('BEZIER')
        spline.bezier_points.add(len(points) - 1)
        for anchor, point, radius in zip(spline.bezier_points, points, radii):
            anchor.co = point
            anchor.radius = radius
            anchor.handle_left_type = 'AUTO'
            anchor.handle_right_type = 'AUTO'
        obj = bpy.data.objects.new(name, curve)
        bpy.context.scene.collection.objects.link(obj)
        head_objects.append(obj)

    fur = painted('A | Marked short face fur', 0.68, fur=True)
    enamel = painted('A | Iris and cornea', 0.22)
    cream = srgb((0.79, 0.70, 0.62))
    face_mask = srgb((0.34, 0.28, 0.26))
    white = srgb((0.92, 0.87, 0.79))
    ear_back = srgb((0.47, 0.39, 0.34))
    ear_shell = srgb((0.66, 0.56, 0.48))
    ear_well = srgb((0.44, 0.33, 0.31))

    def stripe(x, z, bottom, top, lower_x, upper_x, max_width):
        t = clamp((z - bottom) / (top - bottom))
        center = lower_x + (upper_x - lower_x) * t - 0.014 * math.sin(2.0 * math.pi * t)
        width = max_width * math.sin(math.pi * t) ** 0.72
        edge = width - abs(x - center) + 0.0025 * math.sin(145 * z + 38 * x)
        return smooth(-0.011, 0.009, edge) * smooth(0.0, 0.10, t) * (1.0 - smooth(0.89, 1.0, t))

    def head_color(x, z, front):
        irregularity = 0.031 * math.sin(45 * x + 57 * z) + 0.020 * math.sin(94 * x - 76 * z)
        oval = math.hypot((x - 0.018) / 0.286, (z - 1.695) / 0.242)
        coverage = (1.0 - smooth(0.64, 1.16, oval + irregularity)) * smooth(0.28, 0.69, front)
        color = mix(cream, face_mask, coverage)
        broad_stripe = stripe(x, z, 1.573, 1.976, -0.035, -0.124, 0.036)
        upper_stripe = stripe(x, z, 1.796, 2.028, -0.012, -0.067, 0.016)
        white_muzzle = 1.0 - smooth(0.66, 1.08, math.hypot((x + 0.067) / 0.073, (z - 1.578) / 0.060))
        white_chin = 1.0 - smooth(0.54, 1.0, math.hypot((x - 0.011) / 0.127, (z - 1.484) / 0.061))
        pale = max(broad_stripe, upper_stripe, white_muzzle, white_chin * 0.88)
        return mix(color, white, pale * smooth(0.50, 0.83, front))

    skull_vertices = []
    skull_colors = []
    sides, rings = 120, 85
    for ring in range(rings):
        theta = 0.003 + (math.pi - 0.006) * ring / (rings - 1)
        nz, circumference = math.cos(theta), math.sin(theta)
        for side in range(sides):
            angle = math.tau * side / sides
            nx, ny = circumference * math.cos(angle), circumference * math.sin(angle)
            front = max(0.0, -ny)
            z = 1.704 + 0.324 * nz
            x = nx * (0.370 + 0.047 * gaussian(nz, -0.22, 0.58))
            y = -0.509 + 0.271 * ny
            sockets = gaussian(abs(x), 0.142, 0.059) * gaussian(z, 1.740, 0.041)
            brows = gaussian(abs(x), 0.137, 0.099) * gaussian(z, 1.805, 0.036)
            muzzle = gaussian(abs(x), 0.069, 0.059) * gaussian(z, 1.580, 0.060)
            bridge = gaussian(x, 0.0, 0.041) * gaussian(z, 1.654, 0.079)
            chin = gaussian(x, 0.0, 0.110) * gaussian(z, 1.504, 0.039)
            y += front ** 2 * (0.023 * sockets - 0.024 * brows - 0.056 * muzzle - 0.034 * bridge - 0.022 * chin)
            skull_vertices.append((x, y, z))
            skull_colors.append(head_color(x, z, front))
    skull_faces = ring_faces(rings, sides)
    skull_faces.extend((tuple(range(sides)), tuple(reversed(range((rings - 1) * sides, rings * sides)))))
    make_mesh('A | Sculpted head', skull_vertices, skull_faces, fur, skull_colors)

    for sign, side_name in ((-1, 'left'), (1, 'right')):
        ear_vertices, ear_colors = [], []
        sections, sections_sides = 27, 48
        for section in range(sections):
            t = section / (sections - 1)
            center_x = 0.234 + 0.194 * t ** 1.12
            center_y = -0.497 + 0.050 * t - 0.016 * math.sin(math.pi * t)
            center_z = 1.917 + 0.219 * t
            width = 0.129 * (1.0 - t) ** 0.81 + 0.001
            depth = 0.065 * (1.0 - t) ** 1.05 + 0.001
            for step in range(sections_sides):
                phi = math.tau * step / sections_sides
                dx, dy = math.cos(phi), math.sin(phi)
                front = max(0.0, -dy)
                recess = front ** 6 * 0.026 * math.sin(math.pi * t) ** 0.75
                ear_vertices.append((sign * (center_x + 0.89 * width * dx), center_y + depth * dy + recess, center_z - 0.46 * width * dx))
                shell = mix(cream, ear_shell, smooth(0.03, 0.45, t))
                shell = mix(shell, ear_back, smooth(0.42, 0.98, t))
                inside = smooth(0.56, 0.93, front) * smooth(0.05, 0.23, t) * (1.0 - smooth(0.83, 0.97, t))
                ear_colors.append(mix(shell, ear_well, inside))
        ear_faces = ring_faces(sections, sections_sides, reverse=sign == 1)
        make_mesh(f'A | {side_name.title()} tapered ear', ear_vertices, ear_faces, fur, ear_colors)

    nose_vertices = []
    nose_faces = []
    nose_profile = ((-0.815, 0.82), (-0.842, 1.00), (-0.858, 0.88), (-0.872, 0.53), (-0.876, 0.035))
    for y, radius in nose_profile:
        for step in range(48):
            theta = math.tau * step / 48
            height = math.sin(theta)
            width = 0.042 * (0.91 + 0.40 * height)
            x = radius * width * math.cos(theta)
            z = 1.626 + radius * height * (0.020 if height > 0 else 0.030)
            nose_vertices.append((x, y, z))
    nose_faces.extend(ring_faces(len(nose_profile), 48, reverse=True))
    nose_faces.append(tuple(reversed(range(48))))
    nose_faces.append(tuple(range(48 * (len(nose_profile) - 1), 48 * len(nose_profile))))
    make_mesh('A | Rounded feline nose', nose_vertices, nose_faces, materials['nose'])
    strand('A | Philtrum', [(0.0, -0.850, 1.608), (-0.002, -0.841, 1.587), (0.001, -0.834, 1.571)], [0.78, 1, 0.48], 0.004, materials['dark'])

    iris_edge = srgb((0.19, 0.26, 0.31))
    iris_inner = srgb((0.39, 0.55, 0.63))
    iris_outer = srgb((0.33, 0.47, 0.54))
    eye_border = srgb((0.30, 0.25, 0.24))
    eye_white = srgb((0.32, 0.30, 0.27))
    pupil = srgb((0.085, 0.105, 0.119))
    glint = srgb((0.73, 0.85, 0.88))

    for sign, side_name in ((-1, 'left'), (1, 'right')):
        origin = (sign * 0.145, -0.752, 1.733)
        eye_vertices, eye_colors = [], []
        eye_rings, eye_sides = 37, 72
        for ring in range(eye_rings):
            radius = 0.001 + 0.999 * ring / (eye_rings - 1)
            for step in range(eye_sides):
                phi = math.tau * step / eye_sides
                c, s = math.cos(phi), math.sin(phi)
                x = 0.071 * radius * c
                z = (0.045 * radius * s * (0.73 + 0.27 * abs(s)) + sign * x * 0.22)
                y = (-0.029 * (1.0 - radius ** 2) ** 0.70 + sign * x * 0.23)
                eye_vertices.append((x, y, z))
                ix, iz = (x + sign * 0.010) / 0.051, (z - 0.001) / 0.050
                iris_distance = math.hypot(ix, iz)
                spoke = math.sin(52.0 * math.atan2(iz, ix) + 7.0 * iris_distance)
                iris = mix(iris_inner, iris_outer, clamp(iris_distance * 0.52 + spoke * 0.18))
                iris = mix(iris, iris_edge, smooth(0.78, 0.97, iris_distance))
                reach = smooth(0.92, 1.04, iris_distance)
                color = mix(iris, eye_white, reach)
                pupil_distance = math.hypot(ix / 0.46, iz / 0.67)
                color = mix(pupil, color, smooth(0.86, 1.05, pupil_distance))
                color = mix(color, eye_border, smooth(0.89, 1.0, radius))
                shine = 1.0 - smooth(0.04, 0.22, math.hypot(ix + 0.19, iz - 0.29))
                eye_colors.append(mix(color, glint, shine * 0.72))
        eye = make_mesh(f'A | {side_name.title()} blue eye', eye_vertices, ring_faces(eye_rings, eye_sides), enamel, eye_colors, origin=origin)
        blink_eyes.append(eye)
        eye.shape_key_add(name='Basis')
        blink = eye.shape_key_add(name='Blink')
        for point in blink.data:
            slope = sign * point.co.x * 0.22
            point.co.z = slope + (point.co.z - slope) * 0.055 - 0.003
            point.co.y += 0.042 * (1.0 - abs(point.co.x) / 0.084)

        strand(f'A | {side_name.title()} mouth', [(0.0, -0.833, 1.572), (sign * 0.032, -0.833, 1.556), (sign * 0.069, -0.815, 1.552), (sign * 0.100, -0.798, 1.560)], [0.91, 0.80, 0.57, 0.10], 0.0031, materials['dark'])
        for index in range(4):
            z = 1.620 - index * 0.021
            strand(f'A | {side_name.title()} whisker {index + 1}',
                   [(sign * 0.081, -0.818, z), (sign * 0.170, -0.834, z + 0.020),
                    (sign * (0.271 + 0.010 * index), -0.819, z + 0.025 - index * 0.009),
                    (sign * (0.349 + 0.014 * index), -0.776 + 0.013 * index, z + 0.019 - index * 0.022)],
                   [0.7, 1.0, 0.51, 0.05], 0.0019, materials['ivory'])

    return head_objects, blink_eyes
