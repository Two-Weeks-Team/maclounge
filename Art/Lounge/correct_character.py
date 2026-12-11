"""Rebuild the Terracotta A character meshes and fur shaders on a working copy for MacLounge.

Replaces the old separate primitive spheres and voxel remesh with clean, editable, smoothly
skinned Blender meshes and velvety fur shaders matched to the approved A character reference
(`a-corrected.png`):
  - One continuous anatomical body mesh (neck -> shoulders -> torso -> waist -> haunch)
    so standing, walking, crouching, loafing, and box poses flow as a single silhouette.
  - A sculpted, sleekly feathered cream-ivory chest ruff hugging the throat and shoulders.
  - Connected seal-brown forelegs and taupe-brown hind legs ending in plush rounded ivory
    mittens with flat grounded soles and gentle toe creases.
  - A plush, gracefully proportioned warm taupe-brown plume tail.
  - A softly rounded plush Ragdoll head with warm cheeks, outward-angled dark chocolate ears,
    velvety dark chocolate mask with the cat's exact asymmetric ivory blaze, recessed calm
    grayish-blue (slate-blue) eyes with smooth animated eyelids, cute button nose, serene
    mouth, and delicate silk whiskers.

Run inside Blender on a copy of `Terracotta-A.blend` before lounge actions are built.
"""
import math
import bpy
from mathutils import Vector

rig = bpy.data.objects["Terracotta rig"]
bones = rig.data.bones


# -------------------------------------------------------------------------------------- helpers
def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else (hi if v > hi else v)


def smoothstep(lo, hi, v):
    if hi == lo:
        return 0.0 if v < lo else 1.0
    t = clamp((v - lo) / (hi - lo))
    return t * t * (3.0 - 2.0 * t)


def lerp(a, b, t):
    return a + (b - a) * t


def mix_rgb(a, b, t):
    t = clamp(t)
    return (a[0] + (b[0] - a[0]) * t,
            a[1] + (b[1] - a[1]) * t,
            a[2] + (b[2] - a[2]) * t)


def gaussian(v, center, width):
    return math.exp(-((v - center) / width) ** 2)


def srgb(rgb, gain=0.80):
    """Convert target sRGB (0..1) from the approved A artwork into linear RGB calibrated for
    the bright lounge room lighting under AgX so rendered tones match a-corrected.png."""
    out = []
    for c in rgb:
        lin = (c / 12.92) if c < 0.04045 else ((c + 0.055) / 1.055) ** 2.4
        out.append(clamp(lin * gain, 0.0, 1.0))
    return tuple(out)


# Approved A Ragdoll palette — warm biscuit-oat coat, creamy ivory ruff & mittens,
# velvety dark seal-chocolate ears/mask/forelegs, calm muted slate-blue (회청색) eyes.
PALETTE = {
    "oat_light":     srgb((0.79, 0.70, 0.61), 0.78),
    "oat_mid":       srgb((0.72, 0.62, 0.53), 0.77),
    "taupe_warm":    srgb((0.57, 0.47, 0.39), 0.76),
    "taupe_deep":    srgb((0.43, 0.35, 0.29), 0.76),
    "tail_mid":      srgb((0.48, 0.39, 0.33), 0.75),
    "tail_dark":     srgb((0.34, 0.27, 0.22), 0.74),
    "ruff_ivory":    srgb((0.91, 0.85, 0.77), 0.80),
    "ruff_shade":    srgb((0.80, 0.71, 0.63), 0.78),
    "paw_ivory":     srgb((0.93, 0.88, 0.81), 0.80),
    "seal_dark":     srgb((0.27, 0.21, 0.17), 0.74),
    "mask_dark":     srgb((0.20, 0.16, 0.14), 0.72),
    "ear_tip":       srgb((0.24, 0.18, 0.15), 0.72),
    "ear_mid":       srgb((0.36, 0.29, 0.24), 0.75),
    "ear_inner":     srgb((0.30, 0.23, 0.20), 0.72),
    "blaze_white":   srgb((0.93, 0.88, 0.82), 0.82),
    "nose_dark":     srgb((0.14, 0.10, 0.09), 0.74),
    "lip_soft":      srgb((0.62, 0.47, 0.45), 0.78),
    "whisker_ivory": srgb((0.96, 0.93, 0.89), 0.90),
    # Calm muted grayish-blue / slate-blue eyes (회청색) matching a-corrected.png
    "iris_inner":    srgb((0.37, 0.48, 0.56), 0.84),
    "iris_outer":    srgb((0.25, 0.34, 0.41), 0.84),
    "iris_rim":      srgb((0.12, 0.17, 0.21), 0.82),
    "sclera_soft":   srgb((0.33, 0.31, 0.29), 0.80),
    "pupil_deep":    srgb((0.05, 0.06, 0.07), 0.80),
    "glint_white":   srgb((0.94, 0.96, 0.98), 1.00),
}


def character_collection():
    for c in bpy.data.collections:
        if c.name.startswith("01"):
            return c
    return bpy.context.scene.collection


def make_fur_material(name, attr_name="Coat", roughness=0.85, sheen=0.48, bump_strength=0.040, noise_scale=30.0):
    """Clean, speckle-free velvety fur shader with warm rim sheen and gentle painterly fur depth."""
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = roughness
    if "Specular IOR Level" in bsdf.inputs:
        bsdf.inputs["Specular IOR Level"].default_value = 0.16
    if "Sheen Weight" in bsdf.inputs:
        bsdf.inputs["Sheen Weight"].default_value = sheen
    if "Sheen Roughness" in bsdf.inputs:
        bsdf.inputs["Sheen Roughness"].default_value = 0.58
    if "Sheen Tint" in bsdf.inputs:
        bsdf.inputs["Sheen Tint"].default_value = (0.97, 0.91, 0.84, 1.0)
    # Keep Subsurface at 0.0 in EEVEE to avoid red-brown screen-space SSS dither speckles in shadows
    if "Subsurface Weight" in bsdf.inputs:
        bsdf.inputs["Subsurface Weight"].default_value = 0.0

    vcol = nt.nodes.new("ShaderNodeVertexColor")
    vcol.layer_name = attr_name

    coord = nt.nodes.new("ShaderNodeTexCoord")
    mapping = nt.nodes.new("ShaderNodeMapping")
    mapping.inputs["Scale"].default_value = (1.5, 1.0, 0.55)
    nt.links.new(coord.outputs["Object"], mapping.inputs["Vector"])

    clump = nt.nodes.new("ShaderNodeTexNoise")
    clump.inputs["Scale"].default_value = 5.5
    clump.inputs["Detail"].default_value = 2.5
    clump.inputs["Roughness"].default_value = 0.52
    nt.links.new(mapping.outputs["Vector"], clump.inputs["Vector"])

    ramp = nt.nodes.new("ShaderNodeMapRange")
    ramp.inputs["From Min"].default_value = 0.25
    ramp.inputs["From Max"].default_value = 0.78
    ramp.inputs["To Min"].default_value = 0.94
    ramp.inputs["To Max"].default_value = 1.04
    nt.links.new(clump.outputs["Fac"], ramp.inputs["Value"])

    tint = nt.nodes.new("ShaderNodeMix")
    tint.data_type = "RGBA"
    tint.blend_type = "MULTIPLY"
    tint.inputs["Factor"].default_value = 0.50
    nt.links.new(vcol.outputs["Color"], tint.inputs["A"])
    nt.links.new(ramp.outputs["Result"], tint.inputs["B"])
    nt.links.new(tint.outputs["Result"], bsdf.inputs["Base Color"])

    grain = nt.nodes.new("ShaderNodeTexNoise")
    grain.inputs["Scale"].default_value = noise_scale
    grain.inputs["Detail"].default_value = 3.0
    grain.inputs["Roughness"].default_value = 0.55
    nt.links.new(mapping.outputs["Vector"], grain.inputs["Vector"])

    bump = nt.nodes.new("ShaderNodeBump")
    bump.inputs["Strength"].default_value = bump_strength
    bump.inputs["Distance"].default_value = 0.005
    nt.links.new(grain.outputs["Fac"], bump.inputs["Height"])
    nt.links.new(bump.outputs["Normal"], bsdf.inputs["Normal"])

    return mat


def make_eye_material(name):
    """Smooth glossy cornea + calm slate-blue iris shader."""
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = 0.10
    if "Specular IOR Level" in bsdf.inputs:
        bsdf.inputs["Specular IOR Level"].default_value = 0.58
    if "Coat Weight" in bsdf.inputs:
        bsdf.inputs["Coat Weight"].default_value = 0.45
        bsdf.inputs["Coat Roughness"].default_value = 0.05
    vcol = nt.nodes.new("ShaderNodeVertexColor")
    vcol.layer_name = "Pigment"
    nt.links.new(vcol.outputs["Color"], bsdf.inputs["Base Color"])
    return mat


def make_simple_material(name, rgb, roughness=0.65, sheen=0.0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = (*rgb, 1.0)
    bsdf.inputs["Roughness"].default_value = roughness
    if sheen and "Sheen Weight" in bsdf.inputs:
        bsdf.inputs["Sheen Weight"].default_value = sheen
    mat.diffuse_color = (*rgb, 1.0)
    return mat


def ring_faces(n_rings, n_sides, reverse=False):
    faces = []
    for r in range(n_rings - 1):
        s0 = r * n_sides
        s1 = (r + 1) * n_sides
        for i in range(n_sides):
            j = (i + 1) % n_sides
            f = (s0 + i, s0 + j, s1 + j, s1 + i)
            faces.append(f[::-1] if reverse else f)
    return faces


def cap_ends(faces, n_rings, n_sides, cap_start=True, cap_end=True, reverse=False):
    if cap_start:
        f = tuple(range(n_sides))
        faces.append(f if reverse else f[::-1])
    if cap_end:
        start = (n_rings - 1) * n_sides
        f = tuple(range(start, start + n_sides))
        faces.append(f[::-1] if reverse else f)


def create_skinned_mesh(name, coords, faces, colors, weights, mat, attr_name="Coat", subsurf=2,
                        parent_bone=None, origin=(0.0, 0.0, 0.0)):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(coords, [], faces)
    mesh.update()
    mesh.materials.append(mat)
    if colors is not None:
        col_attr = mesh.color_attributes.new(name=attr_name, type="FLOAT_COLOR", domain="POINT")
        for datum, c in zip(col_attr.data, colors):
            datum.color = (c[0], c[1], c[2], 1.0)
    for p in mesh.polygons:
        p.use_smooth = True

    obj = bpy.data.objects.new(name, mesh)
    obj.location = origin
    character_collection().objects.link(obj)

    if parent_bone is not None:
        bpy.context.view_layer.update()
        world = obj.matrix_world.copy()
        obj.parent = rig
        obj.parent_type = "BONE"
        obj.parent_bone = parent_bone
        obj.matrix_world = world
    else:
        groups = {}
        for idx, entries in enumerate(weights):
            total = sum(w for _, w in entries if w > 1e-6)
            if total <= 1e-6:
                continue
            for label, w in entries:
                if w <= 1e-6:
                    continue
                if label not in groups:
                    groups[label] = obj.vertex_groups.new(name=label)
                groups[label].add([idx], w / total, "REPLACE")
        obj.parent = rig
        arm_mod = obj.modifiers.new("Terracotta skin", "ARMATURE")
        arm_mod.object = rig
        arm_mod.use_deform_preserve_volume = True

    if subsurf > 0:
        sub = obj.modifiers.new("Smooth contours", "SUBSURF")
        sub.levels = sub.render_levels = subsurf

    return obj


def create_curve(name, points, radii, thickness, mat, parent_bone="Head"):
    curve = bpy.data.curves.new(name, type="CURVE")
    curve.dimensions = "3D"
    curve.resolution_u = 10
    curve.bevel_depth = thickness
    curve.bevel_resolution = 3
    curve.materials.append(mat)
    spline = curve.splines.new("BEZIER")
    spline.bezier_points.add(len(points) - 1)
    for bp, pt, rad in zip(spline.bezier_points, points, radii):
        bp.co = pt
        bp.radius = rad
        bp.handle_left_type = "AUTO"
        bp.handle_right_type = "AUTO"
    obj = bpy.data.objects.new(name, curve)
    character_collection().objects.link(obj)
    bpy.context.view_layer.update()
    world = obj.matrix_world.copy()
    obj.parent = rig
    obj.parent_type = "BONE"
    obj.parent_bone = parent_bone
    obj.matrix_world = world
    return obj


# --------------------------------------------------------------------------------- body builder
def build_body(fur_mat):
    """Build ONE seamless, continuous anatomical feline body from neck collar through chest,
    ribcage, waist, and plush haunch/rump."""
    stations = [
        # t,    y,      z,     rx,    rz_up, rz_dn, pear
        (0.00, -0.47,  1.45,  0.15,  0.14,  0.13,  0.00),
        (0.08, -0.41,  1.32,  0.26,  0.23,  0.23,  0.02),
        (0.18, -0.30,  1.13,  0.37,  0.32,  0.34,  0.05),
        (0.32, -0.14,  0.96,  0.41,  0.36,  0.39,  0.08),
        (0.48,  0.06,  0.80,  0.43,  0.38,  0.42,  0.09),
        (0.64,  0.26,  0.65,  0.44,  0.38,  0.43,  0.09),
        (0.78,  0.44,  0.52,  0.43,  0.35,  0.40,  0.07),
        (0.90,  0.58,  0.40,  0.32,  0.26,  0.29,  0.03),
        (0.97,  0.66,  0.34,  0.17,  0.14,  0.15,  0.01),
        (1.00,  0.69,  0.31,  0.03,  0.03,  0.03,  0.00),
    ]

    def interp_station(u):
        for i in range(len(stations) - 1):
            t0, t1 = stations[i][0], stations[i + 1][0]
            if u <= t1 or i == len(stations) - 2:
                f = clamp((u - t0) / max(1e-6, t1 - t0))
                p0 = stations[max(0, i - 1)]
                p1 = stations[i]
                p2 = stations[i + 1]
                p3 = stations[min(len(stations) - 1, i + 2)]
                vals = []
                for k in range(1, 7):
                    a, b, c, d = p0[k], p1[k], p2[k], p3[k]
                    v = 0.5 * ((2 * b) + (-a + c) * f + (2 * a - 5 * b + 4 * c - d) * f * f +
                               (-a + 3 * b - 3 * c + d) * f * f * f)
                    vals.append(v)
                return vals
        return list(stations[-1][1:])

    n_rings = 44
    n_sides = 44
    coords, colors, weights = [], [], []
    centers, params = [], []
    for r in range(n_rings):
        u = r / (n_rings - 1)
        y, z, rx, rz_up, rz_dn, pear = interp_station(u)
        centers.append(Vector((0.0, y, z)))
        params.append((u, max(0.015, rx), max(0.015, rz_up), max(0.015, rz_dn), pear))

    for r in range(n_rings):
        u, rx, rz_up, rz_dn, pear = params[r]
        c = centers[r]
        if r == 0:
            tan = (centers[1] - centers[0]).normalized()
        elif r == n_rings - 1:
            tan = (centers[-1] - centers[-2]).normalized()
        else:
            tan = (centers[r + 1] - centers[r - 1]).normalized()
        right = Vector((1.0, 0.0, 0.0))
        up = tan.cross(right).normalized()
        if up.z < 0:
            up = -up

        for s in range(n_sides):
            phi = math.tau * s / n_sides
            cs, sn = math.cos(phi), math.sin(phi)
            width_mod = 1.0 + pear * max(0.0, -sn) * 0.55 - 0.04 * (max(0.0, sn) ** 2)
            flank_soft = 1.0 + 0.010 * math.sin(5.0 * phi + 6.0 * u) * (1.0 - abs(sn)) * math.sin(math.pi * u)
            r_vert = rz_up if sn >= 0 else rz_dn
            pt = c + right * (rx * width_mod * flank_soft * cs) + up * (r_vert * flank_soft * sn)
            if pt.z < 0.08 and u > 0.35:
                pt.z = 0.08 - (0.08 - pt.z) * 0.22
            coords.append(pt)

            w_neck = 1.0 - smoothstep(0.03, 0.22, u)
            w_pelvis = smoothstep(0.30, 0.72, u)
            w_chest = max(0.0, 1.0 - w_neck - w_pelvis)
            if w_neck + w_chest + w_pelvis < 1e-4:
                w_chest = 1.0
            weights.append([("Neck", w_neck), ("Chest", w_chest), ("Pelvis", w_pelvis)])

            back_shade = smoothstep(0.30, 0.92, u) * 0.58 + smoothstep(0.15, -0.75, sn) * 0.30
            col = mix_rgb(PALETTE["oat_light"], PALETTE["oat_mid"], smoothstep(0.14, 0.62, u))
            col = mix_rgb(col, PALETTE["taupe_warm"], clamp(back_shade * 0.72))
            chest_front = (1.0 - smoothstep(0.08, 0.44, u)) * smoothstep(0.10, -0.65, sn)
            col = mix_rgb(col, PALETTE["ruff_shade"], chest_front * 0.66)
            col = mix_rgb(col, PALETTE["taupe_deep"], smoothstep(0.55, 0.95, u) * smoothstep(-0.2, -0.9, sn) * 0.34)
            colors.append(col)

    faces = ring_faces(n_rings, n_sides, reverse=True)
    cap_ends(faces, n_rings, n_sides, cap_start=True, cap_end=True, reverse=True)
    return create_skinned_mesh("Coat · body", coords, faces, colors, weights, fur_mat, subsurf=2)


# --------------------------------------------------------------------------------- ruff builder
def build_ruff(fur_mat):
    """Sleek, plush, softly feathered cream-ivory Ragdoll chest ruff matching a-corrected.png.
    Full and cozy in front/3-4 views, streamlined smoothly into the chest/shoulders in walking profile."""
    n_rings = 28
    n_sides = 56
    coords, colors, weights = [], [], []

    for r in range(n_rings):
        v = r / (n_rings - 1)
        for s in range(n_sides):
            phi = math.tau * s / n_sides
            cs, sn = math.cos(phi), math.sin(phi)
            front = 0.5 * (1.0 - sn)
            side = abs(cs)

            ang_front = math.atan2(cs, -sn)
            tuft_wave = math.cos(8.0 * ang_front)
            tuft_sub = math.cos(4.0 * ang_front + 0.35)
            scallop_mask = (front ** 1.35) * smoothstep(0.34, 0.94, v)
            lobe_down = (0.048 * (0.5 + 0.5 * tuft_wave) + 0.015 * tuft_sub) * scallop_mask
            lobe_out = (0.012 * (0.5 + 0.5 * tuft_wave) + 0.004 * tuft_sub) * scallop_mask

            z_top = 1.41 - 0.09 * (1.0 - front)
            # Sweeps smoothly down in front to a cozy cream mane, stays compact along sides/back
            z_bot = 1.18 - 0.42 * (front ** 1.55) - 0.07 * (side * front)
            z = lerp(z_top, z_bot, v) - lobe_down

            cy = lerp(-0.45, -0.26, v) + 0.05 * (1.0 - front)
            # Smoothly tapered side/back collar that blends flush into the chest/shoulder coat
            # (zero overhanging shelf or dark shadow pocket behind the foreleg in profile views!)
            front_w = lerp(0.80, 1.06, front)
            rx = lerp(0.29, 0.39, smoothstep(0.0, 0.44, v)) * (1.0 - 0.34 * smoothstep(0.54, 1.0, v)) * front_w
            ry_front = lerp(0.24, 0.34, smoothstep(0.0, 0.46, v)) * (1.0 - 0.35 * smoothstep(0.54, 1.0, v))
            ry_back = lerp(0.14, 0.17, smoothstep(0.0, 0.40, v)) * (1.0 - 0.50 * smoothstep(0.46, 1.0, v))

            cap_scale = 1.0
            if r == 0:
                cap_scale = 0.64
            elif r == n_rings - 1:
                cap_scale = 0.32
                z += 0.032

            r_x = (rx + lobe_out * 0.80) * cap_scale
            r_y = ((ry_front if sn < 0 else ry_back) + lobe_out * front) * cap_scale

            x = r_x * cs
            y = cy + r_y * sn
            coords.append(Vector((x, y, z)))

            w_head = (1.0 - smoothstep(0.0, 0.16, v)) * 0.16
            w_neck = (1.0 - smoothstep(0.05, 0.46, v)) * (1.0 - w_head)
            w_chest = max(0.0, 1.0 - w_head - w_neck)
            weights.append([("Head", w_head), ("Neck", w_neck), ("Chest", w_chest)])

            valley = (0.5 - 0.5 * tuft_wave) * scallop_mask
            col = mix_rgb(PALETTE["ruff_ivory"], PALETTE["ruff_shade"],
                          clamp(0.14 * (1.0 - front) + 0.16 * valley + 0.14 * smoothstep(0.74, 1.0, v)))
            col = mix_rgb(col, PALETTE["oat_light"], smoothstep(0.48, 0.0, front) * 0.82)
            colors.append(col)

    faces = ring_faces(n_rings, n_sides, reverse=False)
    cap_ends(faces, n_rings, n_sides, cap_start=True, cap_end=True, reverse=False)
    return create_skinned_mesh("Coat · chest ruff", coords, faces, colors, weights, fur_mat, subsurf=2)


# --------------------------------------------------------------------------------- limb builders
def build_foreleg(side, fur_mat):
    """Connected seal-brown foreleg with smoothly tucked shoulder (never pokes through torso side!)
    and plush rounded ivory mitten paw."""
    sign = 1 if side == "L" else -1
    upper = bones[f"Upper foreleg.{side}"]
    lower = bones[f"Lower foreleg.{side}"]
    paw = bones[f"Front paw.{side}"]
    pts = [upper.head_local.copy(), lower.head_local.copy(), paw.head_local.copy(), paw.tail_local.copy()]
    paw_dir = (pts[3] - pts[2]).normalized()
    pts.append(pts[3] + paw_dir * 0.075)

    rings = [
        (0, 0.00, 0.125, 0.132, 0.0, 0.00),  # compact shoulder deeply nested inside chest/ruff
        (0, 0.30, 0.128, 0.134, 0.0, 0.12),
        (0, 0.62, 0.122, 0.126, 0.0, 0.52),
        (0, 0.86, 0.116, 0.118, 0.0, 0.86),
        (1, 0.00, 0.112, 0.112, 0.0, 1.00),
        (1, 0.32, 0.106, 0.105, 0.0, 1.00),
        (1, 0.66, 0.101, 0.098, 0.0, 1.00),
        (1, 0.90, 0.100, 0.094, 0.0, 1.00),
        (2, 0.00, 0.102, 0.094, 0.2, 1.05),
        (2, 0.34, 0.122, 0.098, 0.5, 1.55),
        (2, 0.68, 0.132, 0.096, 0.8, 2.00),
        (2, 1.00, 0.124, 0.088, 0.85, 2.00),
        (3, 0.55, 0.096, 0.068, 0.7, 2.00),
        (3, 1.00, 0.022, 0.018, 0.3, 2.00),
    ]

    n_sides = 24
    coords, colors, weights = [], [], []
    b_up, b_lo, b_pw = f"Upper foreleg.{side}", f"Lower foreleg.{side}", f"Front paw.{side}"

    for seg, frac, rx, rz, sole_flat, c_stage in rings:
        a, b = pts[seg], pts[seg + 1]
        center = a.lerp(b, frac)
        direction = (b - a).normalized()
        if frac == 0.0 and seg > 0:
            direction = (direction + (pts[seg] - pts[seg - 1]).normalized()).normalized()
        if seg >= 2:
            normal = Vector((0.0, 0.0, 1.0)) - direction * direction.z
            normal.normalize()
            across = normal.cross(direction).normalized()
            if across.x < 0:
                across = -across
        else:
            across = Vector((1.0, 0.0, 0.0)) - direction * direction.x
            if across.length < 0.05:
                across = Vector((0.0, 0.0, 1.0)) - direction * direction.z
            across.normalize()
            if across.x < 0:
                across = -across
            normal = direction.cross(across).normalized()

        for q in range(n_sides):
            theta = math.tau * q / n_sides
            cs, sn = math.cos(theta), math.sin(theta)
            toe_mod = 1.0
            if seg >= 2 and c_stage >= 1.8 and sn > -0.25:
                crease = gaussian(abs(cs), 0.36, 0.12) * smoothstep(-0.2, 0.5, sn)
                toe_mod -= 0.10 * crease * (0.6 if seg == 2 else 1.0)
            r_n = rz * toe_mod
            if sole_flat > 0.0 and sn < 0.0:
                r_n *= lerp(1.0, 0.72, sole_flat * (-sn))
            pt = center + across * (rx * toe_mod * cs) + normal * (r_n * sn)
            # Tuck upper shoulder deeply inward inside torso so it NEVER pokes or casts a spot on the side wall!
            if seg == 0 and frac < 0.70:
                pt.x -= (1.0 - frac / 0.70) * 0.130 * sign
            coords.append(pt)

            if seg == 0:
                w_chest = (1.0 - smoothstep(0.0, 0.50, frac)) * 0.82
                w_lo = smoothstep(0.64, 1.0, frac) * 0.44
                w_up = max(0.0, 1.0 - w_chest - w_lo)
                weights.append([("Chest", w_chest), (b_up, w_up), (b_lo, w_lo)])
            elif seg == 1:
                w_up = (1.0 - smoothstep(0.0, 0.36, frac)) * 0.44
                w_pw = smoothstep(0.72, 1.0, frac) * 0.44
                w_lo = max(0.0, 1.0 - w_up - w_pw)
                weights.append([(b_up, w_up), (b_lo, w_lo), (b_pw, w_pw)])
            else:
                w_lo = (1.0 - smoothstep(0.0, 0.28, frac)) * 0.38 if seg == 2 else 0.0
                weights.append([(b_lo, w_lo), (b_pw, 1.0 - w_lo)])

            if c_stage <= 1.0:
                col = mix_rgb(PALETTE["oat_mid"], PALETTE["seal_dark"], smoothstep(0.10, 1.0, c_stage))
                if seg == 0 and frac < 0.45:
                    col = mix_rgb(PALETTE["oat_light"], col, smoothstep(0.0, 0.45, frac))
            else:
                mitten = smoothstep(1.02, 1.85, c_stage)
                col = mix_rgb(PALETTE["seal_dark"], PALETTE["paw_ivory"], mitten)
                if toe_mod < 0.98:
                    col = mix_rgb(col, PALETTE["ruff_shade"], (1.0 - toe_mod) * 3.8)
            colors.append(col)

    faces = ring_faces(len(rings), n_sides, reverse=False)
    cap_ends(faces, len(rings), n_sides, cap_start=True, cap_end=True, reverse=False)
    return create_skinned_mesh(f"Coat · front leg {side}", coords, faces, colors, weights, fur_mat, subsurf=2)


def build_hind_leg(side, fur_mat):
    """Single continuous anatomical hind leg whose upper hip sits 100% flush inside the haunch
    (zero upper thigh ridge sticking above the hip!) and flows cleanly to an ivory mitten paw."""
    sign = 1 if side == "L" else -1
    thigh = bones[f"Thigh.{side}"]
    shin = bones[f"Shin.{side}"]
    paw = bones[f"Hind paw.{side}"]
    pts = [thigh.head_local.copy(), shin.head_local.copy(), paw.head_local.copy(), paw.tail_local.copy()]
    paw_dir = (pts[3] - pts[2]).normalized()
    pts.append(pts[3] + paw_dir * 0.055)

    rings = [
        (0, 0.00, 0.118, 0.128, 0.0, 0.00),  # flush hip root deeply inside haunch (zero bump!)
        (0, 0.35, 0.132, 0.145, 0.0, 0.10),
        (0, 0.68, 0.124, 0.135, 0.0, 0.25),
        (0, 0.92, 0.112, 0.120, 0.0, 0.45),
        (1, 0.00, 0.108, 0.114, 0.0, 0.58),
        (1, 0.36, 0.100, 0.104, 0.0, 0.76),
        (1, 0.74, 0.094, 0.095, 0.0, 0.92),
        (2, 0.00, 0.094, 0.090, 0.2, 1.05),
        (2, 0.36, 0.108, 0.086, 0.5, 1.55),
        (2, 0.72, 0.115, 0.080, 0.8, 2.00),
        (2, 1.00, 0.106, 0.072, 0.85, 2.00),
        (3, 0.55, 0.078, 0.054, 0.7, 2.00),
        (3, 1.00, 0.018, 0.014, 0.3, 2.00),
    ]

    n_sides = 22
    coords, colors, weights = [], [], []
    b_th, b_sh, b_pw = f"Thigh.{side}", f"Shin.{side}", f"Hind paw.{side}"

    for seg, frac, rx, rz, sole_flat, c_stage in rings:
        a, b = pts[seg], pts[seg + 1]
        center = a.lerp(b, frac)
        direction = (b - a).normalized()
        if frac == 0.0 and seg > 0:
            direction = (direction + (pts[seg] - pts[seg - 1]).normalized()).normalized()
        if seg >= 2:
            normal = Vector((0.0, 0.0, 1.0)) - direction * direction.z
            normal.normalize()
            across = normal.cross(direction).normalized()
            if across.x < 0:
                across = -across
        else:
            across = Vector((1.0, 0.0, 0.0)) - direction * direction.x
            across.normalize()
            if across.x < 0:
                across = -across
            normal = direction.cross(across).normalized()

        for q in range(n_sides):
            theta = math.tau * q / n_sides
            cs, sn = math.cos(theta), math.sin(theta)
            r_n = rz
            if sole_flat > 0.0 and sn < 0.0:
                r_n *= lerp(1.0, 0.72, sole_flat * (-sn))
            pt = center + across * (rx * cs) + normal * (r_n * sn)
            # Tuck entire upper thigh smoothly inward so thigh merges seamlessly into body haunch!
            if seg == 0:
                tuck = 1.0 - frac * 0.55
                pt.x -= tuck * 0.150 * sign
                pt.z -= (1.0 - frac) * 0.055
            elif seg == 1 and frac < 0.45:
                pt.x -= (1.0 - frac / 0.45) * 0.068 * sign
            coords.append(pt)

            if seg == 0:
                w_pelvis = (1.0 - smoothstep(0.0, 0.52, frac)) * 0.84
                w_sh = smoothstep(0.68, 1.0, frac) * 0.40
                w_th = max(0.0, 1.0 - w_pelvis - w_sh)
                weights.append([("Pelvis", w_pelvis), (b_th, w_th), (b_sh, w_sh)])
            elif seg == 1:
                w_th = (1.0 - smoothstep(0.0, 0.36, frac)) * 0.40
                w_pw = smoothstep(0.68, 1.0, frac) * 0.44
                w_sh = max(0.0, 1.0 - w_th - w_pw)
                weights.append([(b_th, w_th), (b_sh, w_sh), (b_pw, w_pw)])
            else:
                w_sh = (1.0 - smoothstep(0.0, 0.30, frac)) * 0.36 if seg == 2 else 0.0
                weights.append([(b_sh, w_sh), (b_pw, 1.0 - w_sh)])

            if c_stage <= 1.0:
                # Upper thigh matches body oat_light/oat_mid cleanly; deepens to warm taupe along shin
                col = mix_rgb(PALETTE["oat_light"], PALETTE["taupe_deep"], smoothstep(0.28, 1.0, c_stage))
            else:
                col = mix_rgb(PALETTE["taupe_deep"], PALETTE["paw_ivory"], smoothstep(1.02, 1.85, c_stage))
            colors.append(col)

    faces = ring_faces(len(rings), n_sides, reverse=False)
    cap_ends(faces, len(rings), n_sides, cap_start=True, cap_end=True, reverse=False)
    return create_skinned_mesh(f"Coat · hind leg {side}", coords, faces, colors, weights, fur_mat, subsurf=2)


# --------------------------------------------------------------------------------- tail builder
def build_tail(fur_mat):
    """Gracefully proportioned, plush warm taupe-brown Ragdoll plume tail along Tail 1..5."""
    tail_bones = [bones[f"Tail {i}"] for i in range(1, 6)]
    pts = [b.head_local.copy() for b in tail_bones] + [tail_bones[-1].tail_local.copy()]
    tip_dir = (pts[-1] - pts[-2]).normalized()
    pts.append(pts[-1] + tip_dir * 0.10)

    # Refined plush Ragdoll plume: lush when curled, compact & naturally scaled when trailing behind
    rings = [
        (0, 0.00, 0.098, 0.098, 0.00),
        (0, 0.48, 0.124, 0.118, 0.16),
        (1, 0.00, 0.145, 0.134, 0.32),
        (1, 0.50, 0.152, 0.138, 0.48),
        (2, 0.00, 0.148, 0.134, 0.62),
        (2, 0.50, 0.136, 0.122, 0.74),
        (3, 0.00, 0.118, 0.106, 0.84),
        (3, 0.50, 0.096, 0.086, 0.92),
        (3, 0.95, 0.076, 0.068, 0.96),
        (4, 0.35, 0.056, 0.050, 1.00),
        (4, 0.65, 0.036, 0.032, 1.00),
        (4, 0.82, 0.012, 0.011, 1.00),
    ]

    n_sides = 24
    coords, colors, weights = [], [], []
    for seg, frac, rx, rz, t_col in rings:
        a, b = pts[seg], pts[seg + 1]
        center = a.lerp(b, frac)
        direction = (b - a).normalized()
        if frac == 0.0 and seg > 0:
            direction = (direction + (pts[seg] - pts[seg - 1]).normalized()).normalized()
        up = Vector((0.0, 0.0, 1.0)) - direction * direction.z
        if up.length < 0.05:
            up = Vector((1.0, 0.0, 0.0)) - direction * direction.x
        up.normalize()
        across = direction.cross(up).normalized()

        for q in range(n_sides):
            theta = math.tau * q / n_sides
            cs, sn = math.cos(theta), math.sin(theta)
            plume = 1.0 + 0.032 * math.sin(6.0 * theta + 3.0 * t_col) * math.sin(math.pi * clamp(t_col * 0.92 + 0.04))
            pt = center + across * (rx * plume * cs) + up * (rz * plume * sn)
            coords.append(pt)

            eff_seg = min(4, seg)
            if seg == 0 and frac < 0.35:
                w_p = (1.0 - frac / 0.35) * 0.48
                weights.append([("Pelvis", w_p), ("Tail 1", 1.0 - w_p)])
            else:
                primary = eff_seg + 1
                prev_b = max(1, primary - 1)
                next_b = min(5, primary + 1)
                if frac < 0.35 and primary != prev_b:
                    m = 0.45 * (1.0 - frac / 0.35)
                    weights.append([(f"Tail {prev_b}", m), (f"Tail {primary}", 1.0 - m)])
                elif frac > 0.65 and primary != next_b and seg < 5:
                    m = 0.45 * (frac - 0.65) / 0.35
                    weights.append([(f"Tail {primary}", 1.0 - m), (f"Tail {next_b}", m)])
                else:
                    weights.append([(f"Tail {primary}", 1.0)])

            col = mix_rgb(PALETTE["taupe_warm"], PALETTE["tail_mid"], smoothstep(0.0, 0.42, t_col))
            col = mix_rgb(col, PALETTE["tail_dark"], smoothstep(0.42, 1.0, t_col) * 0.65 + max(0.0, -sn) * 0.22)
            colors.append(col)

    faces = ring_faces(len(rings), n_sides, reverse=False)
    cap_ends(faces, len(rings), n_sides, cap_start=True, cap_end=True, reverse=False)
    return create_skinned_mesh("Coat · wrapped plume tail", coords, faces, colors, weights, fur_mat, subsurf=2)


# --------------------------------------------------------------------------------- head builder
def build_head(head_fur_mat, eye_mat, nose_mat, dark_mat, whisker_mat):
    """Softly rounded Ragdoll head matching a-corrected.png."""
    HZ = 1.565
    HY = -0.492

    def stripe(x, z, bottom, top, lower_x, upper_x, max_width, bend=0.015):
        t = clamp((z - bottom) / (top - bottom))
        center = lower_x + (upper_x - lower_x) * t + bend * math.sin(math.pi * t)
        width = max_width * (math.sin(math.pi * t) ** 0.85)
        edge = width - abs(x - center) + 0.0018 * math.sin(130.0 * z + 42.0 * x)
        return smoothstep(-0.008, 0.007, edge) * smoothstep(0.0, 0.08, t) * (1.0 - smoothstep(0.90, 1.0, t))

    def head_color(x, z, front):
        feather = 0.020 * math.sin(40.0 * x + 52.0 * z) + 0.013 * math.sin(84.0 * x - 68.0 * z)
        base = mix_rgb(PALETTE["oat_mid"], PALETTE["oat_light"], smoothstep(HZ + 0.18, HZ - 0.18, z))
        cheek_cream = smoothstep(0.22, 0.40, abs(x)) * smoothstep(HZ + 0.02, HZ - 0.22, z)
        base = mix_rgb(base, PALETTE["ruff_ivory"], cheek_cream * 0.46)

        # Wide velvety dark chocolate mask wrapping generously around both eyes & viewer's-right cheek (+X)
        mask_oval = math.hypot((x - 0.028) / 0.365, (z - (HZ - 0.010)) / 0.275)
        brow_peak = math.hypot((x - 0.004) / 0.185, (z - (HZ + 0.145)) / 0.175)
        mask_field = min(mask_oval, brow_peak * 1.04)
        mask_cov = (1.0 - smoothstep(0.62, 1.12, mask_field + feather)) * smoothstep(0.20, 0.58, front)
        col = mix_rgb(base, PALETTE["mask_dark"], mask_cov)

        # Exact a-corrected.png asymmetric cream-white forehead blaze & viewer's-left muzzle puff
        main_blaze = stripe(x, z, HZ - 0.115, HZ + 0.255, -0.048, -0.025, 0.021, bend=0.026)
        left_streak = stripe(x, z, HZ + 0.040, HZ + 0.225, -0.068, -0.106, 0.014, bend=-0.008)
        left_muzzle = 1.0 - smoothstep(0.55, 1.04, math.hypot((x + 0.064) / 0.070, (z - (HZ - 0.110)) / 0.054))
        chin = 1.0 - smoothstep(0.50, 1.02, math.hypot((x + 0.004) / 0.120, (z - (HZ - 0.192)) / 0.054))
        pale = max(main_blaze, left_streak * 0.90, left_muzzle, chin * 0.90)
        col = mix_rgb(col, PALETTE["blaze_white"], pale * smoothstep(0.45, 0.80, front))

        lip = (1.0 - smoothstep(0.35, 1.0, math.hypot(x / 0.040, (z - (HZ - 0.152)) / 0.017))) * smoothstep(0.75, 0.95, front)
        col = mix_rgb(col, PALETTE["lip_soft"], lip * 0.52)
        return col

    sides, rings = 128, 92
    skull_v, skull_c = [], []
    for r in range(rings):
        theta = 0.003 + (math.pi - 0.006) * r / (rings - 1)
        nz, circ = math.cos(theta), math.sin(theta)
        for s in range(sides):
            ang = math.tau * s / sides
            nx, ny = circ * math.cos(ang), circ * math.sin(ang)
            front = max(0.0, -ny)
            z = HZ + 0.305 * nz - 0.018 * (max(0.0, nz) ** 2.6)
            cheek_round = 0.040 * gaussian(nz, -0.20, 0.60)
            x = nx * (0.378 + cheek_round)
            y = HY + 0.282 * ny

            sockets = gaussian(abs(x), 0.138, 0.066) * gaussian(z, HZ + 0.018, 0.050)
            brows = gaussian(abs(x), 0.138, 0.105) * gaussian(z, HZ + 0.090, 0.042)
            muzzle = gaussian(abs(x), 0.066, 0.056) * gaussian(z, HZ - 0.108, 0.054)
            bridge = gaussian(x, 0.0, 0.042) * gaussian(z, HZ - 0.046, 0.075)
            chin = gaussian(x, 0.0, 0.105) * gaussian(z, HZ - 0.184, 0.038)
            y += (front ** 2) * (0.046 * sockets - 0.022 * brows - 0.058 * muzzle - 0.034 * bridge - 0.022 * chin)
            skull_v.append(Vector((x, y, z)))
            skull_c.append(head_color(x, z, front))

    skull_f = ring_faces(rings, sides, reverse=False)
    cap_ends(skull_f, rings, sides, cap_start=True, cap_end=True, reverse=False)
    create_skinned_mesh("A | Sculpted head", skull_v, skull_f, skull_c, None, head_fur_mat,
                        attr_name="Pigment", subsurf=0, parent_bone="Head")

    # Wider outward-angled dark chocolate ears
    for sign, side_name in ((-1, "left"), (1, "right")):
        ear_v, ear_c = [], []
        n_sec, n_phi = 28, 44
        for sec in range(n_sec):
            t = sec / (n_sec - 1)
            cx = 0.235 + 0.300 * (t ** 1.06)
            cy = HY + 0.032 + 0.062 * t - 0.016 * math.sin(math.pi * t)
            cz = HZ + 0.150 + 0.195 * (t ** 0.94)
            width = 0.150 * ((1.0 - t) ** 0.70) + 0.013 * (1.0 - t ** 4)
            depth = 0.072 * ((1.0 - t) ** 0.88) + 0.008 * (1.0 - t ** 4)
            for step in range(n_phi):
                phi = math.tau * step / n_phi
                dx, dy = math.cos(phi), math.sin(phi)
                front = max(0.0, -dy)
                recess = (front ** 4) * 0.030 * (math.sin(math.pi * t) ** 0.7)
                ex = sign * (cx + 0.74 * width * dx)
                ey = cy + depth * dy + recess
                ez = cz - 0.67 * width * dx
                ear_v.append(Vector((ex, ey, ez)))

                shell = mix_rgb(PALETTE["oat_mid"], PALETTE["ear_mid"], smoothstep(0.0, 0.20, t))
                shell = mix_rgb(shell, PALETTE["ear_tip"], smoothstep(0.16, 0.66, t))
                inner = smoothstep(0.42, 0.90, front) * smoothstep(0.08, 0.26, t) * (1.0 - smoothstep(0.78, 0.96, t))
                col = mix_rgb(shell, PALETTE["ear_inner"], inner)
                furnishing = smoothstep(0.48, 0.92, front) * (1.0 - smoothstep(0.08, 0.44, t)) * smoothstep(-0.3, 0.6, -dx)
                col = mix_rgb(col, PALETTE["ruff_ivory"], furnishing * 0.55)
                ear_c.append(col)

        ear_f = ring_faces(n_sec, n_phi, reverse=(sign == 1))
        cap_ends(ear_f, n_sec, n_phi, cap_start=False, cap_end=True, reverse=(sign == 1))
        create_skinned_mesh(f"A | {side_name.title()} tapered ear", ear_v, ear_f, ear_c, None, head_fur_mat,
                            attr_name="Pigment", subsurf=1, parent_bone="Head")

    nose_v = []
    nose_prof = ((HY - 0.306, 0.80), (HY - 0.333, 1.00), (HY - 0.352, 0.86),
                 (HY - 0.364, 0.52), (HY - 0.369, 0.06))
    for ny, rad in nose_prof:
        for step in range(40):
            th = math.tau * step / 40
            h = math.sin(th)
            w = 0.039 * (0.90 + 0.38 * h)
            nx = rad * w * math.cos(th)
            nz = (HZ - 0.075) + rad * h * (0.018 if h > 0 else 0.027)
            nose_v.append(Vector((nx, ny, nz)))
    nose_f = ring_faces(len(nose_prof), 40, reverse=True)
    cap_ends(nose_f, len(nose_prof), 40, cap_start=True, cap_end=True, reverse=True)
    create_skinned_mesh("A | Rounded feline nose", nose_v, nose_f, None, None, nose_mat,
                        subsurf=1, parent_bone="Head")

    create_curve("A | Philtrum",
                 [(0.0, HY - 0.342, HZ - 0.092), (-0.001, HY - 0.334, HZ - 0.111), (0.0, HY - 0.326, HZ - 0.127)],
                 [0.72, 0.90, 0.42], 0.0030, dark_mat)

    # Recessed calm grayish-blue (slate-blue) eyes + smooth gentle upper eyelids
    for sign, side_name in ((-1, "left"), (1, "right")):
        eye_origin = (sign * 0.138, HY - 0.244, HZ + 0.018)
        eye_v, eye_c = [], []
        e_rings, e_sides = 34, 64
        for r in range(e_rings):
            rad = 0.002 + 0.998 * r / (e_rings - 1)
            for s in range(e_sides):
                phi = math.tau * s / e_sides
                c, sn = math.cos(phi), math.sin(phi)
                x = 0.073 * rad * c
                z = 0.058 * rad * sn * (0.86 + 0.14 * abs(sn)) + sign * x * 0.09
                y = -0.025 * ((1.0 - rad ** 2) ** 0.65) + sign * x * 0.28 + 0.008 * (rad ** 2)
                eye_v.append(Vector((x, y, z)))

                ix = (x + sign * 0.005) / 0.058
                iz = (z - 0.001) / 0.055
                idist = math.hypot(ix, iz)
                spoke = math.sin(32.0 * math.atan2(iz, ix) + 4.0 * idist)
                iris = mix_rgb(PALETTE["iris_inner"], PALETTE["iris_outer"],
                               clamp(idist * 0.55 + max(0.0, iz) * 0.35 + spoke * 0.08))
                iris = mix_rgb(iris, PALETTE["iris_rim"], smoothstep(0.75, 0.98, idist))
                col = mix_rgb(iris, PALETTE["sclera_soft"], smoothstep(0.92, 1.06, idist))
                pdist = math.hypot(ix / 0.48, iz / 0.58)
                col = mix_rgb(PALETTE["pupil_deep"], col, smoothstep(0.84, 1.04, pdist))
                col = mix_rgb(col, PALETTE["mask_dark"], smoothstep(0.86, 1.0, rad))
                glint1 = 1.0 - smoothstep(0.04, 0.23, math.hypot(ix + 0.26, iz - 0.26))
                glint2 = 1.0 - smoothstep(0.02, 0.11, math.hypot(ix - 0.24, iz + 0.24))
                col = mix_rgb(col, PALETTE["glint_white"], clamp(glint1 * 0.85 + glint2 * 0.20))
                eye_c.append(col)

        eye_f = ring_faces(e_rings, e_sides, reverse=False)
        eye_obj = create_skinned_mesh(f"A | {side_name.title()} blue eye", eye_v, eye_f, eye_c, None,
                                      eye_mat, attr_name="Pigment", subsurf=0, parent_bone="Head",
                                      origin=eye_origin)
        eye_obj.shape_key_add(name="Basis")
        eblink = eye_obj.shape_key_add(name="Blink")
        for pt in eblink.data:
            pt.co.y += 0.008

        lid_v, lid_c = [], []
        l_rings, l_sides = 12, 32
        for lr in range(l_rings):
            u = lr / (l_rings - 1)
            for ls in range(l_sides):
                v = ls / (l_sides - 1)
                s_ang = lerp(-0.98, 0.98, v)
                arch = math.sqrt(max(0.0, 1.0 - s_ang * s_ang))
                lx = 0.079 * s_ang
                z_top = 0.070 * arch + 0.020 + sign * lx * 0.08
                z_open = 0.044 * arch + 0.011 + sign * lx * 0.08
                lz = lerp(z_top, z_open, u)
                ly = -0.029 * ((1.0 - min(0.95, (lx / 0.081) ** 2 + (lz / 0.068) ** 2)) ** 0.55) + sign * lx * 0.28 - 0.002
                if lr == 0:
                    ly += 0.014
                lid_v.append(Vector((lx, ly, lz)))
                lid_c.append(mix_rgb(PALETTE["mask_dark"], PALETTE["nose_dark"], smoothstep(0.70, 1.0, u) * 0.50))

        lid_f = []
        for lr in range(l_rings - 1):
            for ls in range(l_sides - 1):
                a = lr * l_sides + ls
                lid_f.append((a, a + 1, a + 1 + l_sides, a + l_sides))
        lid_obj = create_skinned_mesh(f"A | {side_name.title()} eyelid", lid_v, lid_f, lid_c, None,
                                      head_fur_mat, attr_name="Pigment", subsurf=1, parent_bone="Head",
                                      origin=eye_origin)
        lid_obj.shape_key_add(name="Basis")
        lblink = lid_obj.shape_key_add(name="Blink")
        for idx, pt in enumerate(lblink.data):
            lr = idx // l_sides
            ls = idx % l_sides
            u = lr / (l_rings - 1)
            v = ls / (l_sides - 1)
            s_ang = lerp(-0.98, 0.98, v)
            arch = math.sqrt(max(0.0, 1.0 - s_ang * s_ang))
            lx = 0.079 * s_ang
            z_top = 0.070 * arch + 0.020 + sign * lx * 0.08
            z_closed = -0.045 * arch - 0.004 + sign * lx * 0.08
            lz = lerp(z_top, z_closed, u)
            ly = -0.030 * ((1.0 - min(0.95, (lx / 0.081) ** 2 + (lz / 0.068) ** 2)) ** 0.55) + sign * lx * 0.28 - 0.003
            if lr == 0:
                ly += 0.014
            pt.co = Vector((lx, ly, lz))

        for obj in (eye_obj, lid_obj):
            bk = obj.data.shape_keys.key_blocks["Blink"]
            drv = bk.driver_add("value").driver
            var = drv.variables.new()
            var.name = "blink_amount"
            var.targets[0].id = rig
            var.targets[0].data_path = '["Blink"]'
            drv.expression = "blink_amount"

        create_curve(f"A | {side_name.title()} mouth",
                     [(0.0, HY - 0.326, HZ - 0.127),
                      (sign * 0.025, HY - 0.326, HZ - 0.139),
                      (sign * 0.054, HY - 0.312, HZ - 0.142),
                      (sign * 0.078, HY - 0.298, HZ - 0.134)],
                     [0.85, 0.78, 0.50, 0.10], 0.0024, dark_mat)

        for wi in range(5):
            wz = (HZ - 0.084) - wi * 0.015
            spread = 0.27 + 0.026 * (2 - abs(wi - 2))
            create_curve(f"A | {side_name.title()} whisker {wi + 1}",
                         [(sign * 0.076, HY - 0.312, wz),
                          (sign * 0.175, HY - 0.328, wz + 0.010 - wi * 0.004),
                          (sign * (0.282 + 0.012 * wi), HY - 0.305, wz + 0.002 - wi * 0.014),
                          (sign * (spread + 0.092), HY - 0.258 + 0.012 * wi, wz - 0.020 - wi * 0.020)],
                         [0.80, 0.65, 0.35, 0.05], 0.00135, whisker_mat)
        for bi in range(2):
            bx = sign * (0.105 + 0.026 * bi)
            bz = HZ + 0.112 + 0.010 * bi
            create_curve(f"A | {side_name.title()} brow whisker {bi + 1}",
                         [(bx, HY - 0.270, bz),
                          (bx + sign * 0.045, HY - 0.280, bz + 0.046),
                          (bx + sign * 0.100, HY - 0.260, bz + 0.086)],
                         [0.65, 0.42, 0.05], 0.0010, whisker_mat)


# --------------------------------------------------------------------------------- main entry
def remove_old_character_meshes():
    to_remove = [o for o in list(bpy.data.objects)
                 if o != rig and o.users_collection and o.users_collection[0].name.startswith("01")]
    for obj in to_remove:
        data = obj.data
        bpy.data.objects.remove(obj, do_unlink=True)
        if data and data.users == 0:
            if isinstance(data, bpy.types.Mesh):
                bpy.data.meshes.remove(data)
            elif isinstance(data, bpy.types.Curve):
                bpy.data.curves.remove(data)


def mesh():
    if rig.animation_data:
        rig.animation_data.action = None
    rig.location = (0.0, 0.0, 0.0)
    rig.rotation_euler = (0.0, 0.0, 0.0)
    for pb in rig.pose.bones:
        pb.location = (0.0, 0.0, 0.0)
        pb.rotation_euler = (0.0, 0.0, 0.0)
        pb.scale = (1.0, 1.0, 1.0)
    bpy.context.view_layer.update()

    remove_old_character_meshes()

    coat_mat = make_fur_material("Terracotta · plush coat", attr_name="Coat",
                                 roughness=0.85, sheen=0.48, bump_strength=0.040, noise_scale=30.0)
    head_mat = make_fur_material("Terracotta · face fur", attr_name="Pigment",
                                 roughness=0.83, sheen=0.42, bump_strength=0.035, noise_scale=54.0)
    eye_mat = make_eye_material("Terracotta · slate blue eye")
    nose_mat = make_simple_material("Terracotta · soft nose", PALETTE["nose_dark"], roughness=0.50)
    dark_mat = make_simple_material("Terracotta · dark mouth", PALETTE["mask_dark"], roughness=0.72)
    whisker_mat = make_simple_material("Terracotta · silk whiskers", PALETTE["whisker_ivory"], roughness=0.40)

    build_body(coat_mat)
    build_ruff(coat_mat)
    for side in ("L", "R"):
        build_foreleg(side, coat_mat)
        build_hind_leg(side, coat_mat)
    build_tail(coat_mat)
    build_head(head_mat, eye_mat, nose_mat, dark_mat, whisker_mat)

    print("CHARACTER_CORRECTED")


if __name__ in ("__main__", "__fix__"):
    pass
