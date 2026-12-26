# ADR-0063: Black surfaces, white text, white controls

Date: 2026-12-26. Status: accepted. Grey and light sets were added in ADR-0064.

## Context

The interface wore the mockup's palette: blue-black surfaces and one mint accent.
The user asked for both versions to look like a reference of theirs: near-black
panels, white text, thin borders, the selected row as a lit plate, small mono
captions, and colour only in the data.

## Decision

- `RPTheme` holds neutral greys only: `#0A0A0A` canvas, `#101010` panels, white
  primary text. No surface has a tint of its own, so none colours the way a photo
  is seen.
- The accent is white: primary buttons are white with black text, slider fills and
  values other than 0 are white, a value of 0 stays grey.
- One of several choices is shown by `rpSelected(_:in:idle:)`: a plate lit from
  above with an edge. With a white accent the tint of text alone no longer says
  which one is on.
- The photo's surround is the canvas colour, one step darker than before
  (`#141414` to `#0A0A0A`), the same on both sides of Trước | Sau.
- Section captions are mono in sentence case instead of bold capitals.
- Colour stays where it says something: `maskTint` for brush strokes on the photo
  (white cannot be told from light skin), `positive` for done and picked, orange for
  warnings, gold stars, the histogram, and slider tracks that stand for a hue.

## Consequences

- "Mint" in `docs/design/SPEC.md` and older ADRs now reads as `RPTheme.accent`.
- A darker surround makes a photo look slightly brighter than it did before.
