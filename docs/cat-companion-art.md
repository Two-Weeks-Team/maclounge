# MacLounge companion art

The companion has low, outward-tilted ears, a cream blaze and chest, blue-gray eyes, ivory paws, and a charcoal tail. The design comes from observation notes about the project’s own cat. Small-screen readability and quiet behavior were the creative criteria.

## Provenance

Gemini’s Nano Banana 3 produced two sheets from text prompts. The second used the first sheet for character continuity. The inputs were text descriptions of fur, features and pose. DesktopCat was a visual reference for scale and pacing. The app bundles MacLounge’s redrawn and registered cels. See the [DesktopCat terms](https://desktopcat.com/terms).

Production work included isolating the art, reshaping the ears, editing the eyelids, drawing in-between poses, registering the floor contacts, and timing the clips in Blender 5.2.1 LTS. The rendered frames are WebP assets with alpha. [Google’s terms](https://policies.google.com/terms) say Google does not claim ownership of original generated content. The [Nano Banana 3 release notes](https://blog.google/innovation-and-ai/products/gemini-app/nano-banana-3-gemini-app/) describe output provenance.

## Runtime assets

| Platform | Frames | Use |
| --- | --- | --- |
| iPhone | `repose-0…5`, `repose-breath`, `repose-ear` | Loaf, breathing, ear flick and petting blink |
| iPhone | `rise-0…3`, `walk-0…15` | Stand, depart and return |
| Both | `reach-0…3` | Bat the yarn on the phone and point to a selected Finder row on the Mac |

Both apps load the 32 drawings from `Apps/Shared/Cat`. The Mac editor uses the same resting pose and floor anchors as the phone. The room rig provides motion paths, prop geometry and paw contact times. See the [room source](../Art/Lounge/README.md).

Use a consistent transparent canvas within each clip. The iPhone renderer draws at the room’s floor line. During a walk it requests 30 updates per second so each pose (about 38 ms) fits between updates. Other clips follow the room’s 12 fps clock. The Mac renderer maps the contact paw in `reach-3` to the target. Reduce Motion uses the resting or contact cel for the corresponding state.

The 16 walk drawings use the same forepaw and hind paw from the standing pose throughout the cycle. The four legs move independently beneath the coat. Each drawing advances eight pixels on the 370-pixel canvas. A planted foot travels eight pixels back. Check the near forepaw across frames 0–9 and the near hind paw across 12–15 then 0–5. Measure the horizontal centre of the bottom three rows above 50% alpha after adding the travel distance. Review both directions and the cushion transition in motion.

The editable scenes are `MacLounge-Companion.blend` in the production evidence folder and `paws129/Paws.blend` in the integration evidence folder for the revised walk. The two unedited Gemini downloads are identified by SHA-256 below.

- `gemini-pose-master.png` — `75d906239888f7557419ec796d60180615e1cfd3c27c95e1e1daf65a90c92e7f`
- `gemini-walk-master.png` — `68a027cac41addb0b95e24d4884ddf3df4cf0764f63b8626bd86897d5de7f1b9`


## Sunlit room backgrounds

The built-in OpenAI image generation tool created the two empty rooms. The cat and movable props are separate layers. Both apps use the 1080-pixel JPEG exports in `Apps/Shared/LoungeArt`.

### room-sunlit-terracotta.jpg

Source PNG SHA-256 `f76892f64b6b7fa395ecc83fac05448f8e746dbf4eb351595ed3e5190cdfa2ad`

> Production background plate for a cozy virtual cat lounge. Landscape 6:5 composition. Full bleed photorealistic close-up of a small empty sunlit window nook, shot square on at kitten height looking slightly down. A plain lightly textured warm soft terracotta clay plaster back wall with delicate leafy shadows and raking golden morning window light from upper left. A narrow strip of honey oak window casing and quiet translucent ivory curtain at extreme left edge only. A thin oak skirting board runs level and straight across the image at 61 percent from top. The lower 39 percent is a single empty, level oatmeal linen woven floor covering with visible fine fibers in soft natural light, matte and warm. No objects on the entire floor, no characters, no furniture, no cushions, no box, no toys, no plants, no text, no borders, no UI, no watermark. A restrained tactile interior photograph, calm and inviting with generous negative space for later compositing.

### room-sunlit-sage.jpg

Source PNG SHA-256 `a22c9af4acc9352673bf512a8efa8df3bc11fbeeb00431ab0bf94f1ee4620d77`. Edit of the Terracotta image.

> Keep this exact empty interior photograph, full 6:5 framing, position of wall, carpet, window, curtain and trim. Repaint ONLY the terracotta wall to a soothing muted eucalyptus sage green plaster, with pale natural afternoon light. Preserve the exact shadows from the window. No new objects. Empty room.
