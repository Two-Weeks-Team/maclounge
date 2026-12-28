"""One continuous cafe for the 3 x 390 pt horizontal viewport.

Use Blender Lab MCP in the background, on an unmodified camera template.
Call render_job in an empty output directory, once per job in jobs(theme).
After the renders, run: python3 -B render_cafe.py RENDERS NEW_ART_DIRECTORY
Pillow and NumPy are only required for the packing step.
"""

import hashlib
import json
from pathlib import Path
from runpy import run_path
import time

MODEL = Path(__file__).with_name("cafe_scene.py")
geometry = run_path(str(MODEL))
Cafe = geometry["Cafe"]
VIEW, TIMES, WALL = (geometry[k] for k in ("VIEW", "TIMES", "WALL"))
SCALE = 2
WIDTH, HEIGHT = (v * SCALE for v in VIEW)
MACHINE = (1300, 500, 1544, 748)
PANELS = ((0, 800), (768, 1584), (1536, WIDTH))


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def render(directory, theme="day", scale=.5, samples=4, region=None, *, name="proof", layer="all"):
    """Render one orthographic crop through Blender, in a fresh in-memory scene."""
    import bpy

    start = time.monotonic()
    root = Path(directory).resolve()
    root.mkdir(exist_ok=True, parents=True)
    dest = root / (name + ".png")
    if dest.is_symlink() or dest.exists():
        raise FileExistsError(dest)
    cafe = Cafe(theme)
    scene = cafe.build()
    if layer not in ("all", "plate", "machine"):
        raise ValueError(layer)
    if layer != "all":
        # Separate only the primary rays. Both elements retain the room's
        # indirect light and the ground layer retains the contact shadow.
        for obj in scene.objects:
            if obj.type in ("MESH", "CURVE"):
                obj.visible_camera = (obj.name in cafe.machine.objects) == (layer == "machine")
    scene.render.engine = "CYCLES"
    scene.render.threads_mode = "FIXED"
    scene.render.threads = 1
    cs = scene.cycles
    cs.device = "CPU"
    cs.samples = samples
    cs.seed = 922
    cs.use_adaptive_sampling = False
    cs.use_denoising = True
    cs.denoising_use_gpu = False
    cs.denoiser = "OPENIMAGEDENOISE"
    cs.denoising_input_passes = "RGB_ALBEDO_NORMAL"
    cs.max_bounces = 3
    cs.diffuse_bounces = 2
    cs.glossy_bounces = 1
    cs.transmission_bounces = 2
    cs.sample_clamp_indirect = 4
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.exposure = -1.745 if theme == "day" else -1.68
    r = scene.render
    r.resolution_percentage = 100
    w, h = [round(v * scale) for v in VIEW]
    r.resolution_x, r.resolution_y = w, h
    r.film_transparent = True
    r.image_settings.file_format = "PNG"
    r.image_settings.color_mode = "RGBA"
    r.image_settings.color_depth = "8"
    if region is not None:
        x1, y1, x2, y2 = region
        if not (0 <= x1 < x2 <= w and 0 <= y1 < y2 <= h):
            raise ValueError(region)
        r.use_border = r.use_crop_to_border = True
        r.border_min_x = (x1 + .01) / w
        r.border_max_x = min(1, (x2 + .01) / w)
        r.border_min_y = (h - y2 + .01) / h
        r.border_max_y = min(1, (h - y1 + .01) / h)
    r.filepath = str(dest)
    built = time.monotonic()
    status = bpy.ops.render.render(write_still=True, scene=scene.name)
    if "FINISHED" not in status or not dest.is_file() or not dest.stat().st_size:
        raise RuntimeError(f"Render failed: {dest} {status}")
    return {"status": "ok", "build": built - start, "elapsed": time.monotonic() - start,
            "objects": len(scene.objects), "version": bpy.app.version_string, "path": str(dest),
            "scale": scale, "region": region, "theme": theme, "samples": samples, "layer": layer,
            "threads": r.threads, "sha256": digest(dest)}

def jobs(theme):
    """Overlap limits the edge influence of the spatial denoiser."""
    if theme not in TIMES:
        raise ValueError(theme)
    rectangles = []
    for row in range(5):
        for col in range(6):
            crop = [
                max(0, WIDTH * col // 6 - 32), max(0, HEIGHT * row // 5 - 32),
                min(WIDTH, WIDTH * (col+1) // 6 + 32), min(HEIGHT, HEIGHT * (row+1) // 5 + 32),
            ]
            rectangles.append(("plate", crop))
    rectangles.append(("machine", list(MACHINE)))
    return [dict(theme=theme, scale=SCALE, region=rect, samples=32, layer=layer,
                 name=f"{theme}-{i:02d}") for i, (layer, rect) in enumerate(rectangles)]


def validate(root, job):
    path = root / (job["name"] + ".png")
    receipt = path.with_suffix(".json")
    if not receipt.is_file() and not path.is_file():
        return None
    if not receipt.is_file() or not path.is_file() or path.is_symlink() or receipt.is_symlink():
        raise ValueError(f"Inspect interrupted crop: {path}")
    row = json.loads(receipt.read_text())
    if (row.get("model") != digest(MODEL) or row.get("renderer") != digest(__file__)
            or row.get("job") != job or row.get("sha256") != digest(path)):
        raise ValueError(f"Outdated or incomplete take: {path}")
    return path


def render_job(directory, theme, index):
    """One call to execute_blender_code_for_cli per job. Never re-use a stale crop."""
    root = Path(directory).resolve()
    job = jobs(theme)[index]
    path = validate(root, job)
    if path:
        return {"status": "skipped", "job": job, "sha256": digest(path)}
    record = render(root, **job)
    record.update(job=job, model=digest(MODEL), renderer=digest(__file__))
    with Path(record["path"]).with_suffix(".json").open("x") as f:
        json.dump(record, f, indent=2)
    return record


def read_crop(root, job):
    from PIL import Image

    path = validate(root, job)
    if path is None:
        raise FileNotFoundError(job["name"])
    x0, y0, x1, y1 = job["region"]
    with Image.open(path) as image:
        if image.format != "PNG" or image.mode != "RGBA" or image.size != (x1-x0, y1-y0):
            raise ValueError(f"Invalid render dimensions or format: {path}")
        if job["layer"] == "plate":
            if image.getchannel("A").getextrema() != (255, 255):
                raise ValueError(f"Transparent gap in room: {path}")
            return image.convert("RGB")
        alpha = image.getchannel("A")
        rect = alpha.getbbox()
        if not rect or min(rect[0], rect[1], image.width-rect[2], image.height-rect[3]) < 3:
            raise ValueError(f"Clipped or missing espresso machine: {path}")
        return image.copy()


def assemble(root, theme):
    import numpy as np
    from PIL import Image

    def ramp(length, start, end, extent):
        w = np.ones(length, np.float32)
        fade = np.linspace(0, 1, 64, dtype=np.float32)
        if start > 0:
            w[:64] = fade
        if end < extent:
            w[-64:] = 1-fade
        return w

    plate = np.zeros((HEIGHT, WIDTH, 3), np.float32)
    weight = np.zeros((HEIGHT, WIDTH), np.float32)
    crops = jobs(theme)
    for job in crops[:-1]:
        x0, y0, x1, y1 = job["region"]
        im = read_crop(root, job)
        w = ramp(im.width, x0, x1, WIDTH)
        h = ramp(im.height, y0, y1, HEIGHT)
        mix = h[:, None] * w[None, :]
        weight[y0:y1, x0:x1] += mix
        plate[y0:y1, x0:x1] += np.asarray(im) * mix[:, :, None]
    if not np.allclose(weight, 1):
        raise ValueError("Non-contiguous background")
    return Image.fromarray(np.rint(plate).astype("uint8")), read_crop(root, crops[-1])


def manifest(themes):
    """LoungeArt-compatible geometry. All layers use the middle projection anchor."""
    data = {
        "version": 1, "scene": "cafe", "fps": 12,
        "room": {"width": WIDTH, "height": HEIGHT,
                 "spots": [{"x": (j+.5)/3, "y": WALL/VIEW[1]} for j in range(3)],
                 "walkLine": (664-WALL)/VIEW[0], "exit": .5+70/VIEW[0]},
        "walk": {"speed": 40.96/.61/VIEW[0]}, "props": {}, "actions": {},
        "canvasPoints": list(VIEW), "viewportPoints": [390, 844],
        "anchorIndex": 1, "panelEdgesPixels": [0, 780, 1560, WIDTH], "layers": {},
        "walkBounds": {"x": [.06, .94], "y": [.705, .89]},
        "feetPixels": [200, 302], "tilePixels": [400, 320],
        "shadowAt128Points": {"width": 74, "height": 9, "dy": -3.54, "blur": 3, "opacity": .24}
    }
    for theme in themes:
        order = data["layers"][theme] = []
        for name, (x0, y0, x1, y1) in zip(
            ("left", "center", "right", "espresso"),
            [(a, 0, b, HEIGHT) for a, b in PANELS] + [MACHINE], strict=True
        ):
            key = f"{theme}-{name}"
            order.append(key)
            data["props"][key] = {
                "image": "cafe-" + key,
                "x": x0/WIDTH - .5, "y": (y0-SCALE*WALL)/WIDTH,
                "w": (x1-x0)/WIDTH, "h": (y1-y0)/WIDTH
            }
    return data


def pack(renders, destination, themes=TIMES):
    import tempfile

    if not themes or not set(themes) <= set(TIMES) or len(themes) != len(set(themes)):
        raise ValueError(themes)
    target = Path(destination)
    if target.exists() or target.is_symlink():
        raise FileExistsError(target)
    data = manifest(themes)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        out = Path(tmp) / "art"
        out.mkdir()
        for theme in themes:
            plate, machine = assemble(Path(renders), theme)
            parts = [plate.crop((x0, 0, x1, HEIGHT)) for x0, x1 in PANELS] + [machine]
            for key, part in zip(data["layers"][theme], parts, strict=True):
                path = out / (data["props"][key]["image"] + ".webp")
                part.save(path, quality=94, alpha_quality=100, method=6)
                print(path.name, part.size, path.stat().st_size, digest(path))
        (out/"cafe-scene.json").write_text(json.dumps(data, separators=(",", ":"))+"\n")
        out.rename(target)


if __name__ == "__main__":
    import sys

    if len(sys.argv) < 3:
        raise SystemExit("Usage: render_cafe.py RENDERS NEW_ART_DIRECTORY [day dusk night]")
    pack(sys.argv[1], sys.argv[2], tuple(sys.argv[3:]) or TIMES)
