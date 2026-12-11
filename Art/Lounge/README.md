# Lounge art

The room, the props and every cat frame in `Apps/Shared/LoungeArt` are rendered from the approved
Terracotta A character in Blender. Nothing in that folder is drawn by hand, and every file can be rebuilt with the
commands below.

## Sources

| File | Purpose |
| --- | --- |
| `source/Terracotta-A.blend` | The approved A character with its rig. Only its scene data is kept (see `strip_source.py`). |
| `source/build_rig.py`, `source/create_head.py` | The scripts that built the approved character, kept for reference. |
| `strip_source.py` | Writes the approved file's scenes without window, file browser and recent-file state, which name local folders. |
| `correct_character.py` | Corrects the character for the room on the copy: a slimmer body, open blue-gray eyes, connected forelegs and lower hind legs, and the back, chest ruff, hip and folded hind legs joined into one surface. The rig and face are unchanged. |
| `lounge_scene.py` | Applies `correct_character.py`, then adds the room, the cushion, the paper box, the yarn ball, the room camera and hind leg IK to a copy. |
| `lounge_motion.py` | Pose helpers: places the rig and keys its bones. |
| `lounge_actions.py` | The lounge actions: resting, petting, leaving and settling on the cushion, walking, entering, peeking and leaving the box, and playing with the yarn ball. |
| `render_lounge.py` | Renders the room per theme, each prop, the box front, the cat frames and the Mac visit frames, and writes `lounge-art.json`. |

SHA-256 of the sources:

```
004e84a7c538d973749cc4297b5b54e340e93c41d4e61ae6db619e6526883b54  Art/Lounge/source/Terracotta-A.blend
ebcbd536f4553eea235ece5115f56f7efacc1acf976a985b109dbc0ef1b9d5cd  Art/Lounge/source/build_rig.py
cc22f4a46812f80689ad22c4e135aed44f0c88ada047f72639734feddce5976d  Art/Lounge/source/create_head.py
```

The approved file before stripping has SHA-256 `2e7141672fdccdbfd66cf005868c7f93447da6563939c315feb6d26d9ff40ae7`. Rendering from the stripped copy matches
rendering from the approved file up to sampling noise.

## Rebuilding

Blender 5.2 runs in the background only; an open Blender window is never touched.

```sh
BLENDER=/Applications/Blender.app/Contents/MacOS/Blender
$BLENDER -b Art/Lounge/source/Terracotta-A.blend --python Art/Lounge/lounge_scene.py -- .build/art/Terracotta-A-lounge.blend
$BLENDER -b .build/art/Terracotta-A-lounge.blend --python Art/Lounge/render_lounge.py -- Apps/Shared/LoungeArt .build/art/frames
```

The first command writes a working copy and leaves the source file as it is. Adding `quick` after the frames folder
renders a quarter of the frames for a fast check. Adding `only=cushion-look-r,tap-l` renders just those actions into the
existing folder and refreshes every action's `ground` points, leaving the other files as they are; the look and tap
actions were added this way.

## How the layers fit

- The room camera is orthographic, so a prop or a cat frame looks the same on every spot. Each layer is rendered once
  on the middle spot and placed by its offset from the spot's anchor.
- `lounge-art.json` gives each layer's rectangle relative to its spot, in fractions of the room width, and each
  action's start and end offset, so the app moves the cat between the spots of the current layout.
- The cushion and the box hide the cat where they are in front of it. Those frames are rendered with the prop as a
  holdout, so the cat is cut exactly where the prop covers it. `prop-box-front` is the box's front as its own layer.
- Contact frames list the frames where a paw touches the yarn ball.
- `ground` gives where the rig stands on each frame, so the contact shadow stays under a cat that crouches toward
  the props.
- The `look` actions turn the head toward the yarn ball after a tap; `tap` touches it once from close by.
- `mac-point-*.webp` are the Mac visit frames; the manifest gives the paw position.
- The body the camera sees is one surface built each frame from the posed torso, chest ruff, hip and folded hind
  legs (a volume of the parts, then smoothed). The parts still deform with the rig but are invisible to every ray, so
  the outline flows from the neck over the back to the hind legs without seams.

| Action | Frames | Loops | In the box | Toy contact frames |
| --- | --- | --- | --- | --- |
| `box-enter-from-l` | 42 | no | yes | – |
| `box-enter-from-r` | 42 | no | yes | – |
| `box-leave-l` | 24 | no | yes | – |
| `box-leave-r` | 24 | no | yes | – |
| `box-look-l` | 28 | no | yes | – |
| `box-look-r` | 28 | no | yes | – |
| `box-peek` | 36 | no | yes | – |
| `box-pet` | 32 | no | yes | – |
| `box-rest` | 35 | yes | yes | – |
| `cushion-leave-l` | 18 | no | no | – |
| `cushion-leave-r` | 18 | no | no | – |
| `cushion-look-l` | 26 | no | no | – |
| `cushion-look-r` | 26 | no | no | – |
| `cushion-settle-from-l` | 28 | no | no | – |
| `cushion-settle-from-r` | 28 | no | no | – |
| `pet` | 32 | no | no | – |
| `play-l` | 26 | no | no | 10, 15 |
| `play-r` | 26 | no | no | 10, 15 |
| `rest` | 35 | yes | no | – |
| `tap-l` | 18 | no | no | 9 |
| `tap-r` | 18 | no | no | 9 |
| `walk-l` | 8 | yes | no | – |
| `walk-r` | 8 | yes | no | – |
