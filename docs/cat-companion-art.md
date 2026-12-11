# MacLounge companion art

The companion has low, outward-tilted ears, a cream blaze and chest, blue-gray eyes, ivory paws, and a charcoal tail. The design comes from observation notes about the project’s own cat. Small-screen readability and quiet behavior were the creative criteria.

## Provenance

Gemini’s Nano Banana 3 produced two sheets from text prompts. The second used the first sheet for character continuity. The inputs were text descriptions of fur, features and pose. DesktopCat was a visual reference for scale and pacing. The app bundles MacLounge’s redrawn and registered cels. See the [DesktopCat terms](https://desktopcat.com/terms).

Production work included isolating the art, reshaping the ears, editing the eyelids, drawing in-between poses, registering the floor contacts, and timing the clips in Blender 5.2.1 LTS. The rendered frames are WebP assets with alpha. [Google’s terms](https://policies.google.com/terms) say Google does not claim ownership of original generated content. The [Nano Banana 3 release notes](https://blog.google/innovation-and-ai/products/gemini-app/nano-banana-3-gemini-app/) describe output provenance.

## Runtime assets

| Platform | Frames | Use |
| --- | --- | --- |
| iPhone | `repose-0…5`, `repose-breath`, `repose-ear` | Loaf, breathing, ear flick and petting blink |
| iPhone | `rise-0…3`, `walk-0…5` | Stand, depart and return |
| macOS | `reach-0…3` | Arrive and touch the Finder target |

Use a consistent transparent canvas within each clip. The iPhone renderer draws at the room’s floor line and advances the walk to keep the supporting forepaw near its last position. The Mac renderer maps the contact paw in `reach-3` to the target. Reduce Motion uses the resting or contact cel for the corresponding state.

The editable scene is `MacLounge-Companion.blend` in the production evidence folder. The two unedited Gemini downloads are identified by SHA-256:

- `gemini-pose-master.png` — `75d906239888f7557419ec796d60180615e1cfd3c27c95e1e1daf65a90c92e7f`
- `gemini-walk-master.png` — `68a027cac41addb0b95e24d4884ddf3df4cf0764f63b8626bd86897d5de7f1b9`
