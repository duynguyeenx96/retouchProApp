# ADR-0036 — Texture, Clarity, Dehaze, vignette, grain

**The vignette is Lightroom's measured one since 2026-12-26 (ADR-0062).**
2026-12-23. Extends ADR-0032 / 0035. All twelve sample presets set Texture and
eleven set Clarity; six have a dehaze, four a grain, three a vignette.

## What

Seven sliders in the colour section, under "Hiệu ứng". Two graph nodes, each run
only when one of its sliders is up:

- **`detail`** (stage 120, after the colour layers, before healing and skin).
  - Texture: the pixel against an edge-keeping 5×5 average of its surroundings,
    spaced 0.06 % of the long side. Fades out on pictures too small for pores.
  - Clarity: the pixel against a guided-filter base, window 2.2 % of the long
    side, measured on a 512-pixel grid. Fades out at black and white.
  - Dehaze: subtracts white light in proportion to the smoothed darkest channel;
    below 0 it adds some.
- **`finish`** (stage 600, last). Vignette on what the **crop** leaves, then
  one-colour grain sized as a fraction of the photo, so the canvas and the export
  look alike.

The preset's values and the photo's own are added and drawn in one pass. The
vignette's reach and the grain's size come from the layer with more of it, and
preset strength does not scale them.

The canvas renders with the crop removed from the document, so `RenderRequest`
carries it separately, and only when there is a vignette.

## Reading `.xmp`

Texture, Clarity, Dehaze, grain amount and size, and both vignettes (lens
correction and post-crop, added together). Not read: grain roughness, vignette
feather / roundness / style, sharpening, lens correction.

The strengths are this app's own and have not been compared with Lightroom's.
There is no `Double` reference either: the tests check what each slider does.

## Measured

- 6000×4000 with all seven on: 14 ms on the GPU (M1 Pro).
- Clarity 100 on a 0.25 | 0.75 edge: under 0.05 of overshoot.

## Mask brush

ADR-0035 left it out, saying the mask also narrows the eyes and teeth. It does
not: only the skin node reads it. Strokes on a reshaped face are now traced back
like the heal tool's clicks, and the green tint moves with the face.
