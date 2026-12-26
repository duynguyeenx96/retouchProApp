# ADR-0065: Masks, in the place of the mask brush

Date: 2026-12-26. Status: accepted. Replaces the brush of ADR-0019 in the interface.

## Context

The user asked for Lightroom's masking panel instead of painting by hand: people found in
the photo, their face, hair and so on, light and colour for each mask or for several
together, and the masks grouped by person.

"Cọ mask" did something else: it held every slider back to where it was painted.

## Decision

- A mask is a list of parts plus the sliders of the "Màu" panel that make sense in one
  place. A part names *what* it covers: everyone or the n-th person from the left, and of
  them the whole body, face skin, body skin, hair, eyes, brows, lips, teeth or clothes; or
  the background; or only what is painted. Parts add up in order and can be taken away.
- The document never holds pixels. `EditState.localMasks` holds the parts and the sliders,
  the strokes file (format 4) holds the corrections, each with its mask. Regions are found
  again from the photo: for the preview, and for the export at its own size.
- People come from Vision's person instances and from the faces already found; one outline
  with two faces in it is split between them. Parts of the face and hair come from the
  parsing model the skin panels use, one crop per face. Nothing leaves the machine.
- A part remembers where its person stood. If the count changes, that decides who it is.
- Pasted on another photo, a mask looks for the same part of the same place in the row.
  Objects and strokes stay behind.
- Masks run after the photo's colour, detail and preset and before retouching (order 130),
  oldest first, each on what the ones before it made.
- Every mask can be added to and taken from with a brush. It is shown in red while it is
  picked, pointed at or painted on; moving one of its sliders puts the red away, and
  "Hiện vùng mask" brings it back.
- "Mask" is a tool (key M) with a panel of its own, exclusive with the other tools.
- Photos that have "Cọ mask" strokes keep them, and the skin panels still offer to remove
  them. Nothing makes new ones.

## Consequences

- Vision tells at most four people apart. Beyond that, "Mọi người" and the brush.
- What Vision takes for part of a person comes along: in one test photo the rock behind a
  skirt. The brush takes it off.
- A stage of its own on the GPU: 10.8 ms for three masks on the preview of a 24 MP photo
  (M1 Pro). Finding the people happens once per photo, when the panel is opened or when a
  mask needs it.
- There is no sky or gradient mask.
