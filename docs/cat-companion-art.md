# MacLounge companion art

<img src="images/mac-companion.webp" width="240" alt="The MacLounge cat looks around, types, waves, rolls and curls up for a nap">

The cat has a warm coat, a cream blaze, blue eyes, white paws and a dark plume. [Desktop Cat](https://desktopcat.com/) informed the interaction study. The geometry, rig, poses and renders in this version are original to MacLounge.

## How to try it

Choose **Invite to Your Mac** on a connected iPhone. A manual visit lasts while the phone keeps renewing it. Choose **Call Home** on iPhone or **Go Home** from the cat’s context menu. Automatic and Finder visits stay brief.

| Trigger | Response |
| --- | --- |
| Arrival and roaming | Walk, sit down, look around, blink, sniff and turn |
| Quiet time | Stretch, groom, wash a cheek, scratch, knead, roll over and nap |
| Press the cat or tap its tail | Lean into the touch or flick the tail |
| Drag and release | Hang from the pointer, fall with momentum, land and settle |
| Right-click | Feed, play with the pointer, jump, roll, nap or show the moves in sequence |
| Pointer play | Follow horizontal movement, crouch, jump toward the pointer and swat. Click the cat to finish. |
| Typing | Alternate the front paws. Only elapsed time since a key press is queried. |
| Mac Agent | Think during work, wave for review, celebrate and bow on success, perk up on failure |
| iPhone lounge | Rest on the cushion, curl up, explore the box and play with yarn |

Reduce Motion keeps the desktop cat still between interactions. Pointer play and jumps are unavailable in that mode. The phone signals that it is home only after the Mac ends the visit or its recovery deadline passes.

## Source and checks

[companion.py](../Art/Lounge/companion.py) builds and poses the meshes in background Blender. Each frame uses a 400 × 320 orthographic camera and the same floor at row 302. One walk cycle advances 128 pixels over 16 poses. Each loaded paw moves back eight pixels for each eight-pixel step. The tests decode the bundled WebP images and measure the two near paws across their stance phases.

Each lock of fur grows from a fixed mesh sample. Its taper follows the local cheek, bib or tail, and the undercoat shortens near the floor. In profile the far legs stand slightly apart. This offset fades during stride entry so the walk uses its original contact points. During the roll, the paws lift clear of the belly and curl to expose the pads.

Review the profile, paw contacts and whiskers at 190 × 152 points as well as at source resolution. A frame passes the crop check if all four borders are fully transparent. Check both the source PNG and the decoded WebP tile. During tuck and sleep the body must keep a broad contact near the floor. Whiskers bend against it and are excluded from the height calculation.

The generator produces 293 RGBA frames in 36 clips and a pose manifest. The app reads 32 individual WebPs in `Apps/Shared/Cat` for walk, rise, repose and reach. Each of the other 32 clips is a horizontal strip in `Apps/Shared/LoungeArt`, joined in numerical order. The strips use WebP quality 91 and the single frames use 93, both with alpha quality 95. The renderer plays the first half of the curl strip to fall asleep and reverses it to wake.

### From the character sheet to the seated actions

<img src="images/cat-model.webp" width="800" alt="Seated, three-quarter, standing, turning, two walking contacts, jumping and sleeping poses">

Use Blender 5.2, Python with Pillow, Swift, FFmpeg and ffprobe. Run from the repository root with fresh output directories. Inspect the model sheet before rendering the full performance. Keep the same Blender version for both passes.

```sh
blender --background --python Art/Lounge/companion.py -- .build/model sheet
python3 Art/Lounge/seated.py .build/model
open .build/model/model.png

blender --background --python Art/Lounge/companion.py -- .build/performance
python3 Art/Lounge/seated.py .build/model .build/performance
```

The sheet fixes the camera, proportions, coat and contact poses. [seated.py](../Art/Lounge/seated.py) compares the eight reference poses pixel by pixel and reads the exposure times from `CatMotion.swift`. The 9.700 s take includes the lick and cheek wipe (0–15), kneading and scratching (16–39), typing (40–55), purring, waving and thinking (56–79), the hop gesture and bow (80–103), then a tail flick (104–111). The Mac adds vertical travel at runtime.

Review `seated/take.mov` and `seated/cuts.csv` in the performance directory. The exporter checks each timestamp and each decoded RGBA frame before packing eleven strips. Only copy the reviewed `seated/cat-*.webp` files into `Apps/Shared/LoungeArt`. The other actions still use direct renders. Run `swift test --filter CatRoutineTests` to check the packaged images.

See the [frame and activity checks](cat-motion-criteria.md) for the comparison with the public previews and the target timing of a Mac visit.

The [room rig](../Art/Lounge/README.md) supplies movement paths, props and yarn contacts. The Finder visit uses the tip of the extended paw in `reach-3`. Earlier illustrated poses and their provenance remain in the repository history.

## Sunlit room backgrounds

The built-in OpenAI image generation tool created the two empty rooms. The cat and movable props are separate layers. Both apps use the 1080-pixel JPEG exports in `Apps/Shared/LoungeArt`.

### room-sunlit-terracotta.jpg

Source PNG SHA-256 `f76892f64b6b7fa395ecc83fac05448f8e746dbf4eb351595ed3e5190cdfa2ad`

> Production background plate for a cozy virtual cat lounge. Landscape 6:5 composition. Full bleed photorealistic close-up of a small empty sunlit window nook, shot square on at kitten height looking slightly down. A plain lightly textured warm soft terracotta clay plaster back wall with delicate leafy shadows and raking golden morning window light from upper left. A narrow strip of honey oak window casing and quiet translucent ivory curtain at extreme left edge only. A thin oak skirting board runs level and straight across the image at 61 percent from top. The lower 39 percent is a single empty, level oatmeal linen woven floor covering with visible fine fibers in soft natural light, matte and warm. No objects on the entire floor, no characters, no furniture, no cushions, no box, no toys, no plants, no text, no borders, no UI, no watermark. A restrained tactile interior photograph, calm and inviting with generous negative space for later compositing.

### room-sunlit-sage.jpg

Source PNG SHA-256 `a22c9af4acc9352673bf512a8efa8df3bc11fbeeb00431ab0bf94f1ee4620d77`. Edit of the Terracotta image.

> Keep this exact empty interior photograph, full 6:5 framing, position of wall, carpet, window, curtain and trim. Repaint ONLY the terracotta wall to a soothing muted eucalyptus sage green plaster, with pale natural afternoon light. Preserve the exact shadows from the window. No new objects. Empty room.
