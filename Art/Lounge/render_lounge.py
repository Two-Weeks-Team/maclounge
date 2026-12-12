"""Render the lounge layers for the apps from the working copy of Terracotta A.

    Blender -b .build/art/Terracotta-A-lounge.blend --python-exit-code 1 --python Art/Lounge/render_lounge.py -- <art folder> <frames folder> [quick] [only=<action>,...]

Writes two room backgrounds without props or cat, one transparent layer per prop, transparent cat frames for each
lounge motion and the Mac pointing frames, plus lounge-art.json with every layer's place relative to its spot.
Each motion is cropped once to the union of its frames, so a motion never shifts between its frames.
`only=` renders just the named cat actions into an existing art folder and adds them to its lounge-art.json, leaving
every other file as it is.
"""
from pathlib import Path
from shutil import copy2, rmtree
from tempfile import TemporaryDirectory, mkdtemp
import json
import math
import subprocess
import sys

import bpy
import numpy as np
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Vector

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import lounge_motion as M
import lounge_actions as A

args = sys.argv[sys.argv.index("--") + 1:]
if len(args) < 2:
    raise ValueError("Provide an art folder and a frames folder.")
ART, FRAMES = Path(args[0]), Path(args[1])
QUICK = False
ONLY = None
for option in args[2:]:
    if option == "quick" and not QUICK:
        QUICK = True
    elif option.startswith("only=") and ONLY is None:
        ONLY = option.removeprefix("only=").split(",")
        if not all(ONLY) or len(set(ONLY)) != len(ONLY):
            raise ValueError("Choose each action once and omit empty names.")
    else:
        raise ValueError(f"Unknown or repeated render option: {option}")
ART.mkdir(parents=True, exist_ok=True)
FRAMES.mkdir(parents=True, exist_ok=True)
scene = bpy.context.scene
L = scene["Lounge"]
W, H = 1080, 900
MAC_FRAMES = range(1, 66, 2)
CWEBP = "/opt/homebrew/bin/cwebp"
room_cam = bpy.data.objects["Lounge · room camera"]
mac_cam = bpy.data.objects["Mac · pointing preview"]
rig = M.rig
# Parts merged into the one body surface shape it and are never drawn themselves.
character = [o for o in bpy.data.objects if o.users_collection and o.users_collection[0].name.startswith("01")
             and not o.get("merged_into_body")]
room = [o for o in bpy.data.objects if o.users_collection and o.users_collection[0].name.startswith("04")
        and o.type != "LIGHT" and o.type != "CAMERA"]
props = [o for o in bpy.data.objects if o.name.startswith("Prop · ")]
for o in bpy.data.objects:
    if o.users_collection and o.users_collection[0].name.startswith(("02", "03")) and o.type in ("MESH", "LIGHT"):
        o.hide_render = True

# Regenerate reference actions in this background process only. Rendering must
# never replace an artist's saved actions in the working file.
actions = A.build()

scene.render.resolution_x, scene.render.resolution_y = W, H
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.camera = room_cam
scene.eevee.taa_render_samples = 8 if QUICK else 32


def show(objs):
    keep = set(o.name for o in objs)
    for o in character + room + props:
        o.hide_render = o.name not in keep
        o.is_holdout = False


def project(world):
    v = world_to_camera_view(scene, scene.camera, Vector(world))
    return v.x * W, (1 - v.y) * H


def check_frame_path(path):
    if path.is_symlink():
        raise ValueError(f"Refusing to replace a symbolic link: {path.name}")


def render(path):
    check_frame_path(path)
    # A cancelled operator may leave yesterday's frame at the requested path.
    with TemporaryDirectory(dir=path.parent) as folder:
        fresh = Path(folder) / path.name
        previous = scene.render.filepath
        try:
            scene.render.filepath = str(fresh)
            status = bpy.ops.render.render(write_still=True)
            if "FINISHED" not in status or not fresh.is_file() or not fresh.stat().st_size:
                raise RuntimeError(f"Render did not produce {path.name}: {status}")
            fresh.replace(path)
        finally:
            scene.render.filepath = previous


def load(path):
    img = bpy.data.images.load(str(path), check_existing=False)
    w, h = img.size
    px = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(px)
    bpy.data.images.remove(img)
    return np.flipud(px.reshape(h, w, 4))


def bbox(stack):
    alpha = np.max([s[:, :, 3] for s in stack], axis=0)
    ys, xs = np.where(alpha > .004)
    return (int(max(0, xs.min() - 2)), int(max(0, ys.min() - 2)),
            int(min(stack[0].shape[1], xs.max() + 3)), int(min(stack[0].shape[0], ys.max() + 3)))


def save_crop(pixels, box, name, quality=84, *, destination):
    tmp = FRAMES / f"{name}.png"
    check_frame_path(tmp)
    x0, y0, x1, y1 = box
    crop = np.flipud(pixels[y0:y1, x0:x1]).copy()
    img = bpy.data.images.new(name, x1 - x0, y1 - y0, alpha=True)
    img.pixels.foreach_set(crop.ravel())
    img.filepath_raw = str(tmp)
    img.file_format = "PNG"
    img.save()
    bpy.data.images.remove(img)
    subprocess.run([CWEBP, "-quiet", "-q", str(quality), "-alpha_q", "95", "-m", "6", str(tmp), "-o", str(destination / f"{name}.webp")],
                   check=True)


def layer(box, anchor, scale=W):
    x0, y0, x1, y1 = box
    return {"x": (x0 - anchor[0]) / scale, "y": (y0 - anchor[1]) / scale, "w": (x1 - x0) / scale, "h": (y1 - y0) / scale}


manifest = {"source": "Terracotta-A.blend v1 (sha256 2e7141672fdccdbfd66cf005868c7f93447da6563939c315feb6d26d9ff40ae7) + revised editable character meshes/fur/rig actions",
            "fps": A.FPS, "room": {"width": W, "height": H}}
origin = project((0, 0, 0))
manifest["room"]["spots"] = [{"x": project((x, 0, 0))[0] / W, "y": origin[1] / H} for x in L["spots"]]
manifest["room"]["walkLine"] = (project((0, L["walk_line"], 0))[1] - origin[1]) / W
manifest["room"]["exit"] = (L["room_width"] / 2 + .9) / L["room_width"]
manifest["walk"] = {"speed": A.STRIDE / (A.CYCLE / 2 / A.FPS) / L["room_width"]}
if ONLY:
    if (ART / "lounge-art.json").is_symlink():
        raise ValueError("Refusing to replace a symbolic link: lounge-art.json")
    existing = json.loads((ART / "lounge-art.json").read_text())


def action_frames(act):
    last = int(act.frame_end) - (1 if act.use_cyclic else 0)
    return list(range(1, last + 1, 4 if QUICK else 1))


def path_of(act):
    """Where the rig stands on each rendered frame, relative to the middle spot, so the app puts the contact
    shadow under the cat even when it crouches toward the props."""
    rig.animation_data.action = act
    def position(f):
        scene.frame_set(f)
        x, y = project(rig.matrix_world.translation)
        return [(x - origin[0]) / W, (y - origin[1]) / W]

    points = [[round(value, 5) for value in position(f)] for f in action_frames(act)]
    # A cyclic or quick preview may omit the actual end frame from its drawings.
    end = position(int(act.frame_end))
    return {"start": position(1), "end": end, "ground": points}


def render_action(act, destination):
    tag = act.name.split("· ")[1].replace(" ", "-")
    show(character)
    # Props the cat sits on or in hide what is behind them, so each frame already shows the right overlap.
    hiders = ([o for o in props if o.get("box_holdout")] if "box" in tag else
              [bpy.data.objects["Prop · cushion"]] if ("cushion" in tag or tag in ("rest", "pet")) else [])
    for o in hiders:
        o.hide_render = False
        o.is_holdout = True
    rig.animation_data.action = act
    frames = action_frames(act)
    stack = []
    for i, f in enumerate(frames):
        scene.frame_set(f)
        path = FRAMES / f"cat-{tag}-full-{i:02}.png"
        render(path)
        stack.append(load(path))
    box = bbox(stack)
    for i, pixels in enumerate(stack):
        save_crop(pixels, box, f"cat-{tag}-{i:02}", destination=destination)
    entry = {
        "frames": len(frames), "cyclic": act.use_cyclic, **layer(box, origin),
        "inBox": "box" in tag,
        **path_of(act),
    }
    if act.name in A.CONTACTS:
        entry["contacts"] = contact_frames(act)
    return tag, entry


def contact_frames(act):
    frames = action_frames(act)
    return [frames.index(f) for f in A.CONTACTS.get(act.name, ()) if f in frames]


def validate_room(data):
    """Check room geometry and timing for both new and inherited layers."""
    def number(value, positive=False):
        if type(value) not in (int, float) or not math.isfinite(value) or (positive and value <= 0):
            raise ValueError("Invalid room dimensions or timing. Render all actions.")

    room = data["room"]
    for value in (data["fps"], data["walk"]["speed"], room["width"], room["height"]):
        number(value, positive=True)
    if data["fps"] != manifest["fps"] or not math.isclose(data["walk"]["speed"], manifest["walk"]["speed"]):
        raise ValueError("Frame rate or walking speed changed. Render all actions.")
    if (room["width"], room["height"]) != (W, H):
        raise ValueError("Room size changed. Render all actions.")

    def coordinate(value, expected):
        number(value)
        if not math.isclose(value, expected, abs_tol=1e-6):
            raise ValueError("Room layout changed. Render all actions.")

    for field in ("walkLine", "exit"):
        coordinate(room[field], manifest["room"][field])
    if not isinstance(room["spots"], list) or len(room["spots"]) != 3:
        raise ValueError("The lounge requires three spots. Render all actions.")
    for point, current in zip(room["spots"], manifest["room"]["spots"], strict=True):
        for axis in ("x", "y"):
            coordinate(point[axis], current[axis])
    left, middle, right = (point["x"] for point in room["spots"])
    if not left < middle < right:
        raise ValueError("Place the three lounge spots in order from left to right.")
    props = data["props"]
    if not isinstance(props, dict) or set(props) != {"box", "boxFront", "cushion", "yarn"}:
        raise ValueError("Unexpected lounge props. Render all actions.")
    for tag, prop in props.items():
        expected = "prop-box-front" if tag == "boxFront" else f"prop-{tag}"
        if prop["image"] != expected:
            raise ValueError(f"Invalid prop image for {tag}. Render all actions.")
        for field in ("x", "y", "w", "h"):
            number(prop[field], positive=field in ("w", "h"))
        # Both offsets use room widths. Each crop must straddle its anchor
        # and fit at all three spots, including the two near the edges.
        x, y = prop["x"], prop["y"]
        right, bottom = x + prop["w"], y + prop["h"]
        if not (x <= 0 <= right and y <= 0 <= bottom):
            raise ValueError(f"Misaligned {tag} crop. Render all actions.")
        for point in room["spots"]:
            if not (0 <= point["x"] + x < point["x"] + right <= 1
                    and 0 <= point["y"] + y * W / H < point["y"] + bottom * W / H <= 1):
                raise ValueError(f"Out-of-room {tag} crop. Render all actions.")


def check_prop(path, prop):
    """Only these WebP layers are copied to both apps. Decode them before publishing."""
    with path.open("rb") as stream:
        header = stream.read(12)
    if (header[:4] != b"RIFF" or header[8:] != b"WEBP"
            or int.from_bytes(header[4:8], "little") + 8 != path.stat().st_size):
        raise ValueError(f"Invalid WebP: {path.name}. Render all actions.")
    # Layer dimensions are in room widths on both axes.
    expected = (round(prop["w"] * W), round(prop["h"] * W))
    try:
        image = bpy.data.images.load(str(path), check_existing=False)
        try:
            if tuple(image.size) != expected or not image.has_data or not len(image.pixels):
                raise ValueError(f"Invalid prop image or size: {path.name}. Render all actions.")
        finally:
            bpy.data.images.remove(image)
    except RuntimeError as error:
        raise ValueError(f"Cannot decode {path.name}. Render all actions.") from error


def check_images(data, requested, stage):
    """Check a partial selection and its inherited files, or the entire stage when requested is None."""
    def check(name, action=None):
        path = ART / name
        if path.is_symlink():
            raise ValueError(f"Refusing to replace or inherit a symbolic link: {name}")
        if requested is None or action in requested:
            if stage is None:
                return
            path = stage / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing or empty image: {name}. Render all actions.")
        return path

    for theme in ("terracotta", "sage"):
        check(f"room-{theme}.jpg")
    for prop in data["props"].values():
        check_prop(check(prop["image"] + ".webp"), prop)
    mac = data.get("mac")
    if not isinstance(mac, dict) or type(mac.get("frames")) is not int or mac["frames"] != len(MAC_FRAMES):
        raise ValueError("Invalid Mac visit frame count. Render all actions.")
    for i in range(len(MAC_FRAMES)):
        check(f"mac-point-{i:02}.webp")
    for tag, entry in data["actions"].items():
        for i in range(entry["frames"]):
            check(f"cat-{tag}-{i:02}.webp", action=tag)


def partial_actions(actions, requested, data, stage=None):
    """Validate the entire selection before rendering any files."""
    try:
        validate_room(data)
        saved = data["actions"]
    except (KeyError, TypeError, OverflowError) as error:
        raise ValueError("Incomplete lounge manifest. Render all actions.") from error
    if not isinstance(saved, dict):
        raise ValueError("Expected a dictionary of lounge actions.")
    by_tag = {act.name.split("· ")[1].replace(" ", "-"): act for act in actions}
    missing = set(requested) - by_tag.keys()
    if missing:
        raise ValueError(f"Unknown lounge actions: {sorted(missing)}")
    absent = by_tag.keys() - saved.keys() - set(requested)
    if absent:
        raise ValueError(f"Missing lounge actions: {sorted(absent)}. Include them or render all actions.")
    stale = saved.keys() - by_tag.keys()
    if stale:
        raise ValueError(f"Obsolete lounge actions: {sorted(stale)}. Render all actions.")
    for tag, act in by_tag.items():
        if tag not in saved:
            continue
        entry = saved[tag]
        if not isinstance(entry, dict) or type(entry.get("frames")) is not int:
            raise ValueError(f"Invalid frame count for {tag}. Render all actions.")
        if entry["frames"] != len(action_frames(act)):
            raise ValueError(f"Frame count changed for {tag}. Match the original quick setting or render all actions.")
        if tag not in requested or stage is not None:
            contacts = entry.get("contacts", [])
            if (not isinstance(contacts, list) or any(type(i) is not int for i in contacts)
                    or contacts != contact_frames(act)):
                raise ValueError(f"Invalid contacts for {tag}. Include it or render all actions.")
            for field, expected in (("cyclic", act.use_cyclic), ("inBox", "box" in tag)):
                if entry.get(field) is not expected:
                    raise ValueError(f"Invalid {field} for {tag}. Include it or render all actions.")
    check_images(data, requested, stage)
    return [act for tag, act in by_tag.items() if tag in requested]


def publish_render(stage, files):
    """Install the manifest last. Keep any unrestored originals outside the temporary stage."""
    for name in files:
        # Backups copy file contents, but replacing a link removes the link itself.
        # Reject even dangling links before installing any part of this batch.
        if (ART / name).is_symlink():
            raise ValueError(f"Refusing to replace a symbolic link: {name}")
        if (stage / name).is_symlink():
            raise ValueError(f"Refusing to install a symbolic link: {name}")
        if not (stage / name).stat().st_size:
            raise ValueError(f"Empty render output: {name}")
    if ONLY is None:
        data = json.loads((stage / "lounge-art.json").read_text())
        validate_room(data)
        check_images(data, None, stage)
    backup = Path(mkdtemp(prefix=".lounge-recovery-", dir=ART.parent))
    installed = []
    failures = []
    try:
        for name in files:
            if (ART / name).exists():
                copy2(ART / name, backup / name)
        for name in files:
            installed.append(name)
            (stage / name).replace(ART / name)
    except BaseException as error:
        for name in reversed(installed):
            try:
                # A failed atomic replacement leaves the staged file in place.
                if (stage / name).exists():
                    continue
                if (backup / name).exists():
                    (backup / name).replace(ART / name)
                else:
                    (ART / name).unlink(missing_ok=True)
            except BaseException as restore_error:
                failures.append(f"{name}: {restore_error}")
        if failures:
            raise RuntimeError(f"Restore failed: {failures}. Recovery files kept at {backup}") from error
        rmtree(backup)
        raise
    else:
        rmtree(backup)


if ONLY:
    selected = partial_actions(actions, ONLY, existing)
    scene.render.film_transparent = True
    with TemporaryDirectory(dir=ART.parent) as folder:
        stage = Path(folder)
        outputs = []
        for act in selected:
            tag, entry = render_action(act, stage)
            existing["actions"][tag] = entry
            outputs.extend(f"cat-{tag}-{i:02}.webp" for i in range(entry["frames"]))
        for act in actions:
            tag = act.name.split("· ")[1].replace(" ", "-")
            if tag not in ONLY:
                existing["actions"][tag].update(path_of(act))
        partial_actions(actions, ONLY, existing, stage)
        (stage / "lounge-art.json").write_text(json.dumps(existing, indent=1, sort_keys=True))
        publish_render(stage, outputs + ["lounge-art.json"])
    print("LOUNGE_RENDERED_ONLY", ",".join(ONLY))
    raise SystemExit(0)

with TemporaryDirectory(dir=ART.parent) as folder:
    stage = Path(folder)
    # Rooms: the set without props or cat.
    scene.render.film_transparent = False
    wall, skirt = bpy.data.objects["Lounge · back wall"], bpy.data.objects["Lounge · wainscot"]
    for theme in ("terracotta", "sage"):
        wall.data.materials[0] = bpy.data.materials["Lounge · warm gray plaster" if theme == "terracotta" else "Lounge · sage plaster"]
        skirt.data.materials[0] = bpy.data.materials["Lounge · terracotta wainscot" if theme == "terracotta" else "Lounge · linen wainscot"]
        show(room)
        path = FRAMES / f"room-{theme}.png"
        render(path)
        subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "82", str(path), "--out",
                        str(stage / f"room-{theme}.jpg")], check=True, capture_output=True)

    scene.render.film_transparent = True
    # Props, each rendered at spot 0 with its contact shadow.
    groups = {"cushion": ["Prop · cushion"], "box": ["Prop · box"], "yarn": ["Prop · yarn"]}
    manifest["props"] = {}
    for name, prefixes in groups.items():
        show([o for o in props if any(o.name.startswith(p) for p in prefixes)])
        path = FRAMES / f"prop-{name}-full.png"
        render(path)
        pixels = load(path)
        box = bbox([pixels])
        save_crop(pixels, box, f"prop-{name}", 90, destination=stage)
        manifest["props"][name] = {"image": f"prop-{name}", **layer(box, origin)}
    # The box's front layer: the front and side walls with their flaps, drawn over a cat inside the box.
    front = [o for o in props if o.get("box_layer") == "front"]
    show(front)
    path = FRAMES / "prop-box-front-full.png"
    render(path)
    pixels = load(path)
    box = bbox([pixels])
    save_crop(pixels, box, "prop-box-front", 90, destination=stage)
    manifest["props"]["boxFront"] = {"image": "prop-box-front", **layer(box, origin)}

    # The cat's motions.
    manifest["actions"] = {}
    for act in actions:
        tag, entry = render_action(act, stage)
        manifest["actions"][tag] = entry

    # The Mac visit: the approved Mac Point action, transparent, for a cat about 35 points wide.
    # Channels the approved action does not key (neck, tail, hind-leg IK) go back to the approved rest first.
    rig.animation_data.action = None
    M.apply(M.READY)
    rig.animation_data.action = bpy.data.actions["Mac Point"]
    scene.camera = mac_cam
    scene.render.resolution_x = scene.render.resolution_y = 360
    show(character)
    stack = []
    mac_frames = list(MAC_FRAMES)
    for i, f in enumerate(mac_frames):
        scene.frame_set(f)
        rig.location, rig.rotation_euler = (0, 0, 0), (0, 0, 0)
        path = FRAMES / f"mac-full-{i:02}.png"
        render(path)
        stack.append(load(path))
    box = bbox(stack)
    for i, pixels in enumerate(stack):
        save_crop(pixels, box, f"mac-point-{i:02}", destination=stage)
    x0, y0, x1, y1 = box
    scene.frame_set(31)
    eval_rig = rig.evaluated_get(bpy.context.evaluated_depsgraph_get())
    tip = rig.matrix_world @ eval_rig.pose.bones["Front paw.R"].tail
    v = world_to_camera_view(scene, scene.camera, tip)
    px, py = v.x * 360, (1 - v.y) * 360
    body = rig.matrix_world @ eval_rig.pose.bones["Chest"].head
    manifest["mac"] = {"frames": len(stack), "fps": 12, "width": x1 - x0, "height": y1 - y0,
                       "paw": [(px - x0) / (x1 - x0), (py - y0) / (y1 - y0)],
                       "touching": [mac_frames.index(f) for f in mac_frames if 24 <= f <= 41]}
    (stage / "lounge-art.json").write_text(json.dumps(manifest, indent=1, sort_keys=True))
    outputs = ["room-terracotta.jpg", "room-sage.jpg"]
    outputs.extend(prop["image"] + ".webp" for prop in manifest["props"].values())
    for tag, entry in manifest["actions"].items():
        outputs.extend(f"cat-{tag}-{i:02}.webp" for i in range(entry["frames"]))
    outputs.extend(f"mac-point-{i:02}.webp" for i in range(len(mac_frames)))
    publish_render(stage, outputs + ["lounge-art.json"])
print("LOUNGE_RENDERED", len(list(ART.glob("*.webp"))))
