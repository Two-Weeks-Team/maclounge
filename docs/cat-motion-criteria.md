# Desktop companion motion checks

Baseline 46e792f, 2026-12-14. Check the manual Mac visit at normal motion. Finder pointing and automatic short visits have different lifetimes. A quiet desktop, a lost connection or a recall can end the visit.

## What the reference shows

[Desktop Cat](https://desktopcat.com/) names 15 activities, a hidden showcase and 28 animation states. The [Mac guide](https://desktopcat.com/desktop-pet-for-mac) describes the input triggers. The cards do not specify the transition graph, physics constants, hit boxes or a minimum frame rate. The decoder reports the following one-loop timings in milliseconds. Indices start at zero and ranges include both ends.

| Public preview | Frames | Durations in order | Total |
| --- | --- | --- | --- |
| [Walk](https://desktopcat.com/pets/mochi-icons/walk.webp) | 0–7 | 8 × 110 | 880 |
| [Sit](https://desktopcat.com/pets/mochi-icons/sit.webp) | 0–2 | 3 × 110 | 330 |
| [Stretch](https://desktopcat.com/pets/mochi-icons/stretch.webp) | 0–5 | 6 × 110 | 660 |
| [Mochi showcase](https://desktopcat.com/cats/mochi-ragdoll/showcase.webp) | 0–48 | See below | 9249 |

```text
00–06  166 167 167 166 167 167 166
07–13   84  83 167  83 167  83 167
14–20   83 167  83 167  83 167  83
21–27  167 166 250 167 167 166 167
28–34  167 166 167 167 166 167 167
35–41  250 166 250 167 167 250 166
42–48  500 500 500 500 167 250 166
```

The other twelve card icons are single PNGs. The showcase includes alternating paw lifts, a two-paw reaction, grooming and a long sleeping hold. A preview cannot establish the installed app's exact delays. Keep the original MacLounge rig and artwork.

## How to build a movement

The public 480 × 480 showcase has 49 frames but only 34 distinct decoded RGBA images. Frames 0–3 repeat at 4–7. Frames 10–13 repeat at 14–17 and 18–21. Frames 26–28 return at 32–34. This supports short reusable actions with different holds. It does not tell us whether the artist used a model sheet or a video generator.

1. Establish the character sheet first. Keep the same front, three-quarter, profile, walk, turn, jump and curled poses, fixed camera, paw dimensions and floor. Reuse these poses at cuts.
2. Animate a continuous performance on the same 3D model. For a wash, start seated, lift the paw, lower the muzzle to meet it, lick, pass the paw over the cheek and lower it before the next action. The other paw carries the weight.
3. Record the poses and exposure times in a lossless RGBA movie with frame numbers. Mark the cuts before extracting the strips. Decode every frame and compare it to the render before WebP encoding. The movie and sheet stay outside the app.
4. Check the extracted actions in sequence and on their own. A seated gesture starts and returns within 100 silhouette pixels of the resting pose at alpha 128. The lick and wipe share a contact pose. Typing and kneading alternate paws four frames apart and both paws return to the floor between lifts.

## MacLounge acceptance criteria

These are local targets. Measure a frame at its midpoint, verify boundary frames on both sides of each cut, and keep elapsed time separate from the number of screen captures. A contact sheet can verify poses but cannot prove a live trigger.

| Activity | Trigger and visible result |
| --- | --- |
| Roam | At ordinary speed walk 16 poses in 880 ms. Move 8 source pixels per pose and 128 per cycle. Check either direction. Reverse through a standing pivot without sitting or flipping the side profile mid-turn. |
| Sit | Lower the hips before resting. Vary the next idle activity without repeating the last routine. |
| Stretch | After inactivity, wake, stand and stretch before resuming. Front paws extend, shoulders drop and the tail rises. |
| Groom | Raise a paw, lick, wipe the cheek, lower the paw. |
| Happy | Show a two-paw hop on an upbeat reaction, including successful Mac work, and settle on the floor. |
| Roll | Lower to the ground, rotate through the back and recover without cutting the silhouette at the frame edges. |
| Knead | Alternate the two front paws, with opposite lifts half a cycle apart. |
| Jump | Start standing, compress, push off, follow a continuous arc, absorb the landing and recover. Never return to a seated pose in midair. |
| Feed | Right-click Feed. Sniff, lower the head to the bowl, eat and groom. |
| Sleep | Enter rest after 55 s of inactivity. Typing or moving the pointer wakes the cat. A forced nap may end on its own. |
| Pet | A head hold of at least 320 ms starts a happy response. Holding an airborne cat suspends its fall. |
| Tail | A tap on the tail side of the lower body elicits a flick in either direction. |
| Drag and drop | Lift, follow the pointer and fall after release. Keep facing on a vertical drop and absorb the landing. |
| Typing | Alternate front paws during input without resetting the clip every display tick. Observe elapsed time only. |
| Pointer play | Chase, turn toward the pointer, crouch, pounce and reach near the apex. End on click or when the pointer leaves the display. |
| Showcase | Use Show All Moves or a triple click to inspect the sequence. Check the actual triggers separately. |

For MacLounge also check iPhone recall, thinking, review, success, error and Reduce Motion. In reduced motion suppress automatic movement, pointer chase and jumps. Do not request additional permissions for motion.

## Frame checks

- Keep the orthographic camera, 400 × 320 source canvas, paw mesh size and floor at row 302. Every frame must have visible pixels and a transparent border. No resizing between poses.
- For a right-facing walk, near front contact spans frames 0–9 and near rear contact spans 12–15 and 0–5. Average the x positions of pixels with alpha ≥ 128 on rows 299–302 in the footprint. Allow at most one source pixel of drift after adding travel. Mirror for the other direction. Far paws are recessed for depth.
- Inspect every pose of the pivot, takeoff, flight and landing. A turn begins and ends in the walking stance. Flight starts and finishes at zero elevation and peaks halfway. The landing starts at the end of flight and finishes standing. No changes to artwork scale, no in-air direction flip on a stationary release.
- Record zero-based indices, start time, duration, and image bounds of each asset. For a running window also record capture time and window coordinates. Keep skipped or duplicate captures distinct from missing source frames.

| Mac movement | Source frames | Nominal duration per frame | Check |
| --- | --- | --- | --- |
| Normal walk | 0–15 | 55 ms | 880 ms per cycle, faster in play mode |
| Pivot | 0–16 | 40 ms | Front view at 8, profile changes sides at 16 |
| Enter or leave a stride | 0–5 | 230 / 6 ms | Bridge between standing and walk-0 before or after full cycles |
| Sit or stand | 0–5 | 55 ms | Reverse to sit |
| Takeoff | 0–7 | 40 ms | Deepest crouch at 4, push off at 7 |
| Flight | 0–8 | 40 ms | Forepaw extended at 4, height follows 4t(1−t) |
| Landing | 0–7 | 40 ms | Lowest shoulders at 3, back to standing at 7 |
| Lower to the bowl | 0–7 | 60 ms | Lower from standing, eat, then reverse the same poses before sitting |
| Wake stretch | 0–7 | 187.5 ms | Hold the extension at 4 and settle back |
