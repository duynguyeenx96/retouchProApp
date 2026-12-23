# ADR-0035 — Camera calibration, parametric curve, and clicks on a reshaped face

2026-12-23. Extends ADR-0032 (grading) and ADR-0028 (heal tool).

## Calibration

All twelve sample presets set Lightroom's Camera Calibration and the import
dropped it. Seven sliders in the colour section, heading "Màu gốc (Calibration)":

- Hue and saturation of the red, green and blue primary become **one 3×3 matrix
  in linear light**, after exposure and white balance, in the existing pass. Hue
  ±100 mixes in 0.35 of the neighbouring primary; saturation ±100 moves the
  primary 30 % away from or towards grey. The columns are then rescaled to add up
  to white, so every grey stays exactly where it was. All 729 corner settings
  keep a positive diagonal and determinant.
- Shadow tint is a green–magenta zone tint with the shadows' weight.

## Parametric curve

Five of the twelve presets use it. There is no slider for it: the import turns
the four regions and their splits into a drawn curve and puts it before the
preset's own point curve. Monotone, and the ends stay.

As in ADR-0032 the formulas and strengths are this app's own. The result has not
been compared with Lightroom's. Presets imported earlier have to be imported
again.

Colour change the two add, largest channel out of 255, over five test colours:
skin 2–13, red 1–32, green 1–30, sky 1–12.

Still not read: Clarity, Texture, Dehaze, grain, vignette, noise reduction,
sharpening, lens correction.

## Clicks on a reshaped face

"Tẩy vết" and the white picker store points of the original, but a click on the
edited side landed where the reshape had moved things: up to 21 px at 1600 px
wide with "slim" at 100. `WarpPointMap` solves the same mesh on the CPU and
traces the click back; the spot circles on the edited side move with the face.
Against a dot drawn by the GPU it is within 0.1 px. The untouched side needs
nothing.

Not covered: the mask brush. Its one mask narrows the skin node, which runs
before the reshape, and the eyes and teeth node, which runs after it, so tracing
the stroke back would fix one and break the other. It needs a mask per side.
