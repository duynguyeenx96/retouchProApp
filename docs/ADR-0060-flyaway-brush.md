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
  48 pixels, or enlarged until it is at least 32 (2026-12-26).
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

## 2026-12-26: hairs that left a shadow

The user painted along one hair, soft edge and strength both at 100, and still saw it. Their stroke
on their photo showed three causes, all in how the search was scaled:

* **The canvas is 2048 pixels.** A small brush is 11 there, and the disk that tells a line from its
  ground came to one pixel, less than the hair. Only the core went. The part searched is now enlarged
  first. The export, at 6000, was never that bad.
* **"Viền mềm" faded the brush from its middle out**, so a hair off the middle stayed in part. The
  search already keeps to the hairs; softness now takes the outer third at most.
* **A pixel could only move as far as it stood out itself**, too little where hairs cross and along
  their edges. It now takes what the line shows close by.

With that, sleek dark hair, whose strands are faint, began to smear: it passed for calm ground. The
head is now looked for with a lower threshold in the dark, and has to be wider to count as one.

Drawn hair on a 2048 picture: at most 0.03 of 0.5 is left (a third where two cross at a narrow angle).
Looked at on four photos at 2048 and two at 6000. A knot of wisps close to the head still counts as
the head; "Cả chùm" takes it.
