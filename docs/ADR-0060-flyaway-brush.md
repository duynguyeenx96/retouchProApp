# ADR-0060 — "Tóc con": a brush that takes off flyaway hair

2026-12-25. Status: on, Mac and iPhone, as a mode of "Tẩy vết" (ADR-0053).

## Why

Single hairs stand out over the head, most of all against the light. In Photoshop the user
paints along them to remove them, and asked for the same. "Tẩy vết" copies a patch from
elsewhere: near the hair it brings hair along, on a gradient it leaves a stain.

## Decision

* **The brush says where, the photo says what.** Under the stroke, thin lines on calm ground go.
  The head of hair is found as the thick part, and hair that lies on it stays. So the brush can
  overlap the head without cutting into it.
* **No source to pick.** The ground behind a hair is filled in from the ground on both sides of
  it, and the photo's own grain is put back.
* **Two ways, "Sợi lẻ" and "Cả chùm".** The second takes everything outside the head under the
  brush, for tufts and curls that are not single lines.
* **A brush of its own size**, five times that for spots, remembered apart from it.
* **A stroke like the others**: metadata in the project in normalised coordinates, undone, picked
  and removed the same way.
* The search runs on the part of the picture round the stroke, shrunk until the brush is at most
  48 pixels.
* "Tóc" has a button that opens it.

## Measured

* Against a reference in Double: 67.8 to 80.0 dB.
* Drawn hairs at 0.049 over their ground are left at 0.005 with little grain, 0.016 with much. The
  head changes by 0.00003. A preview and a picture three times its size differ by 0.0025.
* Four backlit RAW crops of 1700 to 1900 pixels: 0.06 to 0.07 s a stroke.
* Ten strokes on a 6000 × 4000 picture add less than 0.1 s to an export.

## Limits

* The ground must be calm. Against sharp leaves, a fence or a patterned hat a hair is not told
  from the ground, and little or nothing goes.
* A hair cut by the edge of the stroke leaves its other half standing: paint to its end.
* Where a hair runs into the head its root stays.
