# ADR-0066: Deleting an object from the photo

Date: 2026-12-26. Status: accepted. Lifts the decision of 2026-09-11 to leave object removal
out.

## Context

The user asked for what Apple's Clean Up does: draw round something, have the object picked,
delete it. Everything runs on the device. Apple offers no public API for it.

## Decision

- **The model is LaMa** (Apache 2.0), converted to Core ML and stored with 8-bit weights:
  53 MB. `Research/spikes/S8-object-removal` has the comparison and the script that makes it.
  It works on 800 × 800 pixels.
- **Only the edge of the object is in the document**, `perImage.erasedObjects`, 0–1 across and
  down, at most 24. What stands in its place is made from the photo again. Being bound to the
  photo, it is in no preset and no paste.
- **The fill is made from the full-size file**, not from the preview: a square piece round the
  object, 1.4 times its size and at least 640 px. The canvas and the export use the same
  fill. The app keeps up to 200 fills in its caches folder, so that a photo opens and exports
  without waiting for the model; without them they are made again.
- **Objects are filled in order**, each from what the ones before it left. Its key names the
  earlier ones close to it, so deleting something elsewhere makes nothing anew.
- **It is laid down first**, at stage 40, before noise, colour and skin, so everything after
  it treats the fill as photo. Exposure and white balance of a RAW photo are made before the
  graph (ADR-0033): the change they make to the surroundings of the hole is measured and
  given to the fill. The noise the file has and the fill lacks is added.
- **A deleted person is no person**: their face is not retouched or reshaped, and skin, hair
  and masks leave them out. The faces keep their numbers.
- **Picking.** "Vật thể" takes the things the line goes round: whatever Vision tells apart
  and has at least 60 % of itself inside. A click takes the thing under it. When it knows
  nothing there, it takes the whole line and says so. "Cả vùng" always takes the whole line,
  for shadows and stains; "Bớt ra" takes away. What is picked is red until "Xoá".
- **An export without its fills fails**: a file with the object back in it would be worse.

## Consequences

- One object takes about 0.7 s on an M1 Pro, after about 7 s for loading the model the first
  time. Loading starts when the tool is opened. Not measured on an iPhone.
- What was behind something large is soft: 800 pixels stand for the whole piece. In the test
  photo the tree behind a passer-by came out blurred, the lawn did not.
- Shadows are not found by themselves.
- The small pictures in the grid and the filmstrip still show the object, as they show no
  other retouching.
