"""Corrections to the approved Terracotta A character for the lounge, applied to a working copy.

The phone room showed the cat bulky: a round torso and haunch, a separate ivory ruff over the chest, thin forelegs
apart from the body and small dark eyes. This keeps the approved rig, bones, actions and face and reshapes only the
meshes and two materials, toward the A reference: a compact long-haired cat whose ruff, neck, chest and forelegs
meet, with open blue eyes.

Run inside Blender on a file that has the approved character, before the lounge actions are built.
"""
import bpy
from mathutils import Vector

rig = bpy.data.objects["Terracotta rig"]
bones = rig.data.bones

# How much each part changes; 1 keeps the approved shape.
TORSO = Vector((.72, .80, .70))        # across, along, up
TORSO_CENTER = Vector((0, .14, .86))
HAUNCH = Vector((.72, .76, .66))
REAR_LEG = Vector((.74, .86, .72))
RUFF = Vector((1.0, .92, 1.0))
FORELEG = 1.32                         # thickness, around each leg's bones
EYE = 1.12
EYE_LIGHT = 1.28      # brighter, and then toward blue gray rather than saturated blue
EYE_GRAY = .38
MOUTH = .74           # the mouth and philtrum drawn in toward the nose


def scale_data(name, factors, about=None):
    obj = bpy.data.objects[name]
    center = Vector(about) if about is not None else Vector()
    for v in obj.data.vertices:
        d = v.co - center
        v.co = center + Vector((d.x * factors[0], d.y * factors[1], d.z * factors[2]))
    obj.data.update()


def nearest_on(points, co):
    best, best_d = None, None
    for a, b in zip(points, points[1:]):
        ab = b - a
        t = max(0.0, min(1.0, (co - a).dot(ab) / ab.length_squared))
        p = a + ab * t
        d = (co - p).length
        if best_d is None or d < best_d:
            best, best_d = p, d
    return best


def thicken_foreleg(side):
    obj = bpy.data.objects[f"Coat · front leg {side}"]
    upper, lower, paw = (bones[f"Upper foreleg.{side}"], bones[f"Lower foreleg.{side}"], bones[f"Front paw.{side}"])
    # The rig sits at the origin in its rest pose, so bone rest positions are in the mesh's space.
    points = [upper.head_local.copy(), lower.head_local.copy(), paw.head_local.copy(), paw.tail_local.copy()]
    top = points[0].z
    for v in obj.data.vertices:
        axis = nearest_on(points, v.co)
        # Fuller along the forearm and elbow, where it meets the chest, and as before at the shoulder, which stays
        # inside the coat, and at the paw.
        height = max(0.0, min(1.0, (v.co.z - .20) / (top - .20)))
        grow = 1 + (FORELEG - 1) * min(1.0, height * 2.2, (1 - height) * 3.0)
        v.co = axis + (v.co - axis) * grow
    obj.data.update()


def lighten_eye(obj):
    colors = obj.data.color_attributes.get("Pigment")
    for item in colors.data:
        r, g, b, a = (c * EYE_LIGHT for c in item.color)
        gray = .3 * r + .55 * g + .15 * b
        item.color = tuple(min(1, c + (gray - c) * EYE_GRAY) for c in (r, g, b)) + (item.color[3],)
    # The mesh keeps its shape keys: each key, Basis included, is scaled once, and the vertices follow Basis.
    keys = obj.data.shape_keys.key_blocks if obj.data.shape_keys else []
    for block in keys:
        for point in block.data:
            point.co *= EYE
    basis = keys[0].data if keys else None
    for index, v in enumerate(obj.data.vertices):
        v.co = basis[index].co.copy() if basis else v.co * EYE
    obj.data.update()


def gather_mouth():
    for obj in bpy.data.objects:
        if obj.type == "CURVE" and (obj.name.endswith("mouth") or obj.name.endswith("Philtrum")):
            for spline in obj.data.splines:
                for point in spline.bezier_points:
                    for attr in ("co", "handle_left", "handle_right"):
                        co = getattr(point, attr)
                        setattr(point, attr, (co.x * MOUTH, co.y, co.z))


def one_coat():
    """Torso, haunch and folded hind legs in the same coat, so the back, hip and thigh read as one body."""
    coat = bpy.data.objects["Coat · torso"].data.materials[0]
    for name in ("Coat · folded haunch", "Coat · folded rear leg L", "Coat · folded rear leg R"):
        bpy.data.objects[name].data.materials[0] = coat
    # The forelegs start in the same coat at the shoulder and darken toward the mittens.
    oat = tuple(coat.diffuse_color)
    for side in ("L", "R"):
        data = bpy.data.objects[f"Coat · front leg {side}"].data
        colors = data.color_attributes["Coat"]
        for vertex, datum in zip(data.vertices, colors.data):
            ring = vertex.index // 20
            if ring < 3:
                weight = (1, .8, .45)[ring]
                datum.color = tuple(a + (b - a) * weight for a, b in zip(datum.color, oat))


def ruff_material():
    ruff = bpy.data.objects["Ruff · continuous ivory contour"]
    blended = bpy.data.materials["Ivory mittens and ruff"].copy()
    blended.name = "Ruff · cream to ivory"
    # Between the oat coat and the ivory mittens, so the ruff reads as the chest's fur, not a separate bib.
    color = (.80, .68, .55, 1)
    blended.diffuse_color = color
    blended.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = color
    ruff.data.materials[0] = blended


def hind_leg(side):
    """A lower hind leg from knee to toes, so a standing or walking cat stands on legs, not on balls."""
    sign = 1 if side == "L" else -1
    shin, paw = bones[f"Shin.{side}"], bones[f"Hind paw.{side}"]
    points = [shin.head_local.copy(), paw.head_local.copy(), paw.tail_local.copy()]
    rings = [(0, 0, .135, .150), (0, .35, .115, .125), (0, .75, .092, .100), (1, 0, .085, .090),
             (1, .45, .090, .075), (1, .85, .075, .056), (1, 1, .010, .010)]
    taupe, ivory = (.36, .272, .208, 1), (.88, .777, .639, 1)
    colors = [taupe, taupe, taupe, taupe, ivory, ivory, ivory]
    sides = 18
    coords, faces, weights = [], [], []
    for k, (segment, fraction, radius, depth) in enumerate(rings):
        a, b = points[segment], points[segment + 1]
        center = a.lerp(b, fraction)
        direction = (b - a).normalized()
        across = Vector((1, 0, 0)) - direction * direction.x
        across.normalize()
        normal = direction.cross(across).normalized()
        for q in range(sides):
            theta = q * 6.283185307 / sides
            import math
            coords.append(center + across * radius * math.cos(theta) + normal * depth * math.sin(theta))
            weights.append([(f"Shin.{side}", 1)] if segment == 0 and fraction < .7 else
                           [(f"Shin.{side}", .5), (f"Hind paw.{side}", .5)] if segment == 0 else
                           [(f"Hind paw.{side}", 1)])
            if k:
                s0 = (k - 1) * sides
                faces.append((s0 + q, s0 + (q + 1) % sides, s0 + (q + 1) % sides + sides, s0 + q + sides))
    faces.append(tuple(reversed(range(sides))))
    faces.append(tuple(range(len(coords) - sides, len(coords))))
    data = bpy.data.meshes.new(f"Coat · lower hind leg {side}")
    data.from_pydata(coords, [], faces)
    data.update()
    leg_coat = bpy.data.objects[f"Coat · front leg {side}"].data.materials[0]
    data.materials.append(leg_coat)
    color = data.color_attributes.new(name="Coat", type="FLOAT_COLOR", domain="POINT")
    for vertex, datum in zip(data.vertices, color.data):
        datum.color = colors[vertex.index // sides]
    for face in data.polygons:
        face.use_smooth = True
    obj = bpy.data.objects.new(f"Coat · lower hind leg {side}", data)
    for collection in bpy.data.objects[f"Coat · front leg {side}"].users_collection:
        collection.objects.link(obj)
    for index, entries in enumerate(weights):
        for label, weight in entries:
            group = obj.vertex_groups.get(label) or obj.vertex_groups.new(name=label)
            group.add([index], weight, "REPLACE")
    obj.parent = rig
    skin = obj.modifiers.new("Skin · preserve joint volume", "ARMATURE")
    skin.object = rig
    skin.use_deform_preserve_volume = True
    smooth = obj.modifiers.new("Smooth contours", "SUBSURF")
    smooth.levels = smooth.render_levels = 2


def soften_ruff():
    ruff = bpy.data.objects["Ruff · continuous ivory contour"]
    calm = ruff.modifiers.new("Calm tufts", "SMOOTH")
    calm.factor, calm.iterations = 1.0, 12
    # It sits a little into the chest, so it grows out of the coat instead of resting on it.
    for v in ruff.data.vertices:
        v.co.y += .06
    ruff.data.update()


MERGED = ["Coat · torso", "Coat · folded haunch", "Coat · folded rear leg L", "Coat · folded rear leg R",
          "Ruff · continuous ivory contour"]
VOXEL = .02
FILLET = 6
BIB_REACH = .07


def one_body():
    """Back, chest, hip, thighs and ruff as one surface. On every frame the deformed parts are joined as one volume,
    meshed and smoothed, so the outline flows from the neck over the back to the hind legs. The ruff stays as a paler
    region of the same coat; the legs stay their own meshes, with their own coat from shoulder to mitten."""
    tree = bpy.data.node_groups.new("Terracotta · one body", "GeometryNodeTree")
    tree.interface.new_socket("Geometry", in_out="OUTPUT", socket_type="NodeSocketGeometry")
    nodes, links = tree.nodes, tree.links
    out = nodes.new("NodeGroupOutput")
    join = nodes.new("GeometryNodeJoinGeometry")
    ruff_geometry = None
    for name in MERGED:
        info = nodes.new("GeometryNodeObjectInfo")
        info.transform_space = "RELATIVE"
        info.inputs["Object"].default_value = bpy.data.objects[name]
        links.new(info.outputs["Geometry"], join.inputs[0])
        if name.startswith("Ruff"):
            ruff_geometry = info.outputs["Geometry"]
    volume = nodes.new("GeometryNodeMeshToVolume")
    volume.inputs["Voxel Size"].default_value = VOXEL
    volume.inputs["Resolution Mode"].default_value = "Size"
    links.new(join.outputs[0], volume.inputs["Mesh"])
    surface = nodes.new("GeometryNodeVolumeToMesh")
    surface.inputs["Resolution Mode"].default_value = "Size"
    surface.inputs["Voxel Size"].default_value = VOXEL
    surface.inputs["Adaptivity"].default_value = .05
    links.new(volume.outputs[0], surface.inputs["Volume"])
    # Paler where the ruff was.
    near = nodes.new("GeometryNodeProximity")
    near.target_element = "FACES"
    links.new(ruff_geometry, near.inputs[0])
    reach = nodes.new("ShaderNodeMapRange")
    reach.inputs["From Min"].default_value = 0
    reach.inputs["From Max"].default_value = BIB_REACH
    reach.inputs["To Min"].default_value = 1
    reach.inputs["To Max"].default_value = 0
    links.new(near.outputs["Distance"], reach.inputs["Value"])
    store = nodes.new("GeometryNodeStoreNamedAttribute")
    store.data_type = "FLOAT"
    store.domain = "POINT"
    store.inputs["Name"].default_value = "bib"
    links.new(surface.outputs["Mesh"], store.inputs["Geometry"])
    links.new(reach.outputs["Result"], store.inputs["Value"])
    smooth = nodes.new("GeometryNodeSetShadeSmooth")
    links.new(store.outputs["Geometry"], smooth.inputs["Geometry"])
    paint = nodes.new("GeometryNodeSetMaterial")
    paint.inputs["Material"].default_value = body_material()
    links.new(smooth.outputs["Geometry"], paint.inputs["Geometry"])
    links.new(paint.outputs["Geometry"], out.inputs[0])

    torso = bpy.data.objects["Coat · torso"]
    body = bpy.data.objects.new("Coat · one body", bpy.data.meshes.new("Coat · one body"))
    for collection in torso.users_collection:
        collection.objects.link(body)
    body.modifiers.new("One body", "NODES").node_group = tree
    # The joins between the parts round off into each other.
    blend = body.modifiers.new("Blend the joins", "SMOOTH")
    blend.factor, blend.iterations = .5, FILLET * 2
    for name in MERGED:
        part = bpy.data.objects[name]
        # The parts shape the body but are not drawn themselves: they stay evaluated for the body and are invisible
        # to every ray. The renders leave what is merged alone.
        part["merged_into_body"] = True
        for ray in ("visible_camera", "visible_diffuse", "visible_glossy", "visible_transmission",
                    "visible_volume_scatter", "visible_shadow"):
            setattr(part, ray, False)


def body_material():
    coat = bpy.data.objects["Coat · torso"].data.materials[0].copy()
    coat.name = "Coat · one body"
    tree = coat.node_tree
    bsdf = tree.nodes["Principled BSDF"]
    bib = tree.nodes.new("ShaderNodeAttribute")
    bib.attribute_name = "bib"
    mix = tree.nodes.new("ShaderNodeMix")
    mix.data_type = "RGBA"
    mix.inputs["A"].default_value = tuple(coat.diffuse_color)
    mix.inputs["B"].default_value = (.80, .68, .55, 1)
    tree.links.new(bib.outputs["Fac"], mix.inputs["Factor"])
    tree.links.new(mix.outputs["Result"], bsdf.inputs["Base Color"])
    return coat


def mesh():
    scale_data("Coat · torso", TORSO, TORSO_CENTER)
    scale_data("Coat · folded haunch", HAUNCH)
    for side in ("L", "R"):
        scale_data(f"Coat · folded rear leg {side}", REAR_LEG)
        thicken_foreleg(side)
    scale_data("Ruff · continuous ivory contour", RUFF)
    soften_ruff()
    ruff_material()
    for side in ("L", "R"):
        hind_leg(side)
        # The lower hind legs end in their own ivory toes, so the separate folded paws would be a second pair.
        paw = bpy.data.objects[f"Folded hind paw {side}"]
        for ray in ("visible_camera", "visible_diffuse", "visible_glossy", "visible_transmission",
                    "visible_volume_scatter", "visible_shadow"):
            setattr(paw, ray, False)
    for obj in bpy.data.objects:
        if obj.name.endswith("blue eye"):
            lighten_eye(obj)
    gather_mouth()
    one_coat()
    # The haunch sits a little forward, into the back, so hip and back share one outline.
    for v in bpy.data.objects["Coat · folded haunch"].data.vertices:
        v.co.y -= .10
    bpy.data.objects["Coat · folded haunch"].data.update()
    one_body()
    print("CHARACTER_CORRECTED")


if __name__ in ("__main__", "__fix__"):
    pass
