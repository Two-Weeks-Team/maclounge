"""Cut the seated performance from a lossless movie. Run with the Blender output directory."""

import csv
import json
import subprocess
import sys
from pathlib import Path

from PIL import Image

# Frames in performance order. A minus sign plays a recovery in reverse.
TAKE = "groom wash knead knead scratch type type purr wave think happy -happy bow -bow tail"


def model(root):
    keys = json.loads((root / "poses.json").read_text())
    if len(keys) != 8:
        raise ValueError("Render the eight reference poses with companion.py in sheet mode first")
    sheet = Image.new("RGBA", (1600, 640))
    for i, key in enumerate(keys):
        sheet.paste(Image.open(root / "renders" / f"{key}.png"), (400 * (i % 4), 320 * (i // 4)))
    sheet.save(root / "model.png")


def build(reference, root):
    source = root / "renders"
    sheet = Image.open(reference / "model.png")
    for i, key in enumerate(json.loads((reference / "poses.json").read_text())):
        x, y = 400 * (i % 4), 320 * (i // 4)
        if sheet.crop((x, y, x + 400, y + 320)).tobytes() != Image.open(source / f"{key}.png").tobytes():
            raise ValueError(f"Model sheet changed at {key}")
    out = root / "seated"
    out.mkdir()

    # Use the same exposure times and frame counts as the Mac player.
    motion = Path(__file__).resolve().parents[2] / "Sources/MacLoungeKit/CatMotion.swift"
    script = motion.read_text() + """
for clip in CatMotion.allCases {
    print(clip.rawValue, clip.count, Int((clip.duration * 1000).rounded()))
}
"""
    lines = subprocess.check_output(["swift", "-"], input=script, text=True).splitlines()
    clips = {key: (int(n), int(ms)) for key, n, ms in map(str.split, lines)}
    names = []
    timing = []
    start = 0
    with (out / "cuts.csv").open("w") as cuts, (out / "take.ffconcat").open("w") as take:
        rows = csv.writer(cuts)
        rows.writerow(["frame", "start_ms", "duration_ms", "clip", "index"])
        for action in TAKE.split():
            clip = action.lstrip("-")
            count, duration = clips[clip]
            for i in range(count):
                index = count - 1 - i if action.startswith("-") else i
                key = f"{clip}-{index}"
                names.append(key)
                hold = round((i + 1) * duration / count) - round(i * duration / count)
                rows.writerow([len(names) - 1, start, hold, clip, index])
                timing.append(f"{start},{hold}")
                start += hold
                take.write(f"file ../renders/{key}.png\noption framerate 1000\nduration {hold / 1000:.3f}\n")
        # End marker gives the last exposure its full duration in the concat demuxer.
        take.write("file ../renders/stand-0.png\noption framerate 1000\n")

    ffmpeg = ["ffmpeg", "-nostdin", "-v", "error"]
    copy = ["-c:v", "copy", "-video_track_timescale", "1000"]
    subprocess.run(ffmpeg + ["-f", "concat", "-safe", "0", "-i", "take.ffconcat", *copy, "marked.mov"],
                   cwd=out, check=True)
    subprocess.run(ffmpeg + ["-i", "marked.mov", "-frames:v", str(len(names)), *copy, "take.mov"],
                   cwd=out, check=True)
    packets = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "packet=pts,duration",
                                       "-of", "csv=p=0", "take.mov"], cwd=out, text=True)
    if packets.splitlines() != timing:
        raise ValueError("Exposure times differ from the cut list")
    subprocess.run(ffmpeg + ["-i", "take.mov", "-c:v", "copy", "-start_number", "0", "%03d.png"],
                   cwd=out, check=True)
    strips = {}
    for frame, key in enumerate(names):
        image = Image.open(out / f"{frame:03}.png")
        with Image.open(source / f"{key}.png") as original:
            if image.mode != "RGBA" or image.size != (400, 320) or image.tobytes() != original.tobytes():
                raise ValueError(f"Changed pixels at frame {frame} ({key})")
        clip, index = key.split("-")
        if clip not in strips:
            strips[clip] = Image.new("RGBA", (400 * clips[clip][0], 320))
        strips[clip].paste(image, (int(index) * 400, 0))

    for clip, strip in strips.items():
        strip.save(out / f"cat-{clip}.webp", quality=91, alpha_quality=95, method=6)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        model(Path(sys.argv[1]).resolve())
    elif len(sys.argv) == 3:
        build(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
    else:
        raise SystemExit("Usage: seated.py SHEET_DIR [PERFORMANCE_DIR]")
