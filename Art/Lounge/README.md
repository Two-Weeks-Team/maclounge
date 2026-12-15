# Lounge art

The app uses Blender's prop layers and movement paths. The original Terracotta A character is the reference rig for this room. The app draws the [MacLounge companion](../../docs/cat-companion-art.md) on the paths using the current companion poses and two sunlit room backgrounds. The original rig renders stay in the build directory.

## Sources

| File | Purpose |
| --- | --- |
| `source/Terracotta-A.blend` | The approved A character with its rig. Only its scene data is kept (see `strip_source.py`). |
| `source/build_rig.py`, `source/create_head.py` | The scripts that built the approved character, kept for reference. |
| `strip_source.py` | Writes the approved file's scenes without window, file browser and recent-file state, which name local folders. |
| `correct_character.py` | Builds the continuous skinned body, articulated limbs, chest coat, and expressive face for the lounge on top of the existing Terracotta A armature. |
| `lounge_scene.py` | Applies `correct_character.py`, then adds the room, the cushion, the paper box, the yarn ball, the room camera and hind leg IK to a copy. |
| `lounge_motion.py` | Pose helpers: places the rig and keys its bones. |
| `lounge_actions.py` | The lounge actions: resting, petting, leaving and settling on the cushion, walking, entering, peeking and leaving the box, and playing with the yarn ball. |
| `render_lounge.py` | Renders the room per theme, each prop, the box front, the cat frames and the Mac visit frames, and writes `lounge-art.json`. |

SHA-256 of the sources:

```
004e84a7c538d973749cc4297b5b54e340e93c41d4e61ae6db619e6526883b54  Art/Lounge/source/Terracotta-A.blend
28d91f77861d28c98a08acd58f52614aa401540f7eab674879b11815fe71e0a8  Art/Lounge/source/build_rig.py
cc22f4a46812f80689ad22c4e135aed44f0c88ada047f72639734feddce5976d  Art/Lounge/source/create_head.py
```

The approved file before stripping has SHA-256 `2e7141672fdccdbfd66cf005868c7f93447da6563939c315feb6d26d9ff40ae7`. Rendering from the stripped copy matches
rendering from the approved file up to sampling noise.

To experiment with `source/build_rig.py`, start with an empty scene in background mode and
pass `-- .build/art/rig-study` after the script name. Create the parent directory first.
The script requires a new directory and saves a working `Terracotta-A.blend` there.
Keep the approved source for the rebuild below. The experimental file includes local scene state.

## Rebuilding

Blender 5.2 runs in the background only; an open Blender window is never touched.

```sh
BLENDER=/Applications/Blender.app/Contents/MacOS/Blender
mkdir -p .build/art
$BLENDER -b Art/Lounge/source/Terracotta-A.blend --python-exit-code 1 --python Art/Lounge/lounge_scene.py -- .build/art/Terracotta-A-lounge.blend &&
  $BLENDER -b .build/art/Terracotta-A-lounge.blend --python-exit-code 1 --python Art/Lounge/render_lounge.py -- .build/art/reference .build/art/frames
```

Scene creation requires a new working copy path. To reuse a working copy, run just the render command.
Rendering rebuilds actions in memory and leaves the saved working copy unchanged. Stop on a nonzero exit
and check the error for a recovery directory if any originals could not be restored.
Adding `quick` after the frames folder
renders a quarter of the frames for a fast check. Adding `only=cushion-look-r,tap-l` renders just those actions into the
existing folder and refreshes every action's `ground` points. Use the same frame sampling mode as the original
render. Before writing frames, the renderer checks the room layout, frame rate, walking speed, action names
and frame counts. Include any actions whose contacts, loop settings or box layers have changed. Rebuild
the full set when the room or timing changes. The reference folder must contain both backgrounds,
all props, Mac frames and every unselected cat frame. Each prop crop must include its anchor and fit
at every spot. Each prop WebP must decode at the dimensions in the manifest. Missing or empty selected
frames can be recreated by naming their actions. A full render checks the new room geometry and all
four prop images in the staging folder before replacing any files in the destination.

## Runtime export

Copy only the four `prop-*.webp` files from the reference output. Keep the reference manifest’s room, prop rectangles, timing, contacts and ground coordinates. Omit the `mac` entry and the obsolete character crop fields `x`, `y`, `w`, `h` on each action. The Mac uses the companion’s measured contact point. The phone uses `CompanionCel` to register each drawing at its feet and selects walk frames by distance traveled. The box front is drawn over a cat inside.

## Reference render layers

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
- The torso is a continuous weighted mesh, and the legs and tail follow the armature. Tail modes define the
  resting curl, the walking sweep, the play pose, and the compact posture inside the box. The eyelids
  follow the rig's blink channel, so the same face acts on the iPhone and on the Mac.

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
