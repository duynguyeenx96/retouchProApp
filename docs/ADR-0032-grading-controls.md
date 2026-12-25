# ADR-0032 — Whites/Blacks, three-axis HSL, zone tints and drawn curves

2026-12-23. Extends ADR-0012 / 0016 (colour kernel) and ADR-0030 (look layer).
**The formulas below were replaced on 2026-12-26 by ADR-0062**; the controls stay.

## Why

The Lightroom presets this app imports are mostly made of controls it did not
have. All twelve sample files use Whites, Blacks, hue and luminance per colour,
and point curves; most use split toning. Importing them kept only exposure,
contrast, highlights, shadows, vibrance and saturation.

## What

All in `rp_color_composite`, still one pass. New steps, in kernel order:

| step | rule |
|---|---|
| 4b Whites / Blacks | `c + 0.15·w·x³ + 0.10·b·(1−x)³`; both factors under 1/3 keep it monotone |
| 6b drawn curves | 256 RGB entries: shared curve, then the channel's own; monotone cubic between points |
| 9 HSL | hue ±30° at constant luma, then saturation as before, then a luma gamma (±0.75 stops of exponent) that fades out under chroma 0.30 |
| 10 zone tints | zero-luma colour × `(1−t)²`, `2t(1−t)`, `t²` or 1, `t = luma^exp2(−balance)`; nothing at pure black and white |

Every new value is neutral at 0, and a document without them renders as before.

## Storage

- Sliders are ordinary keys in the colour section. A zone's hue is 0…360 and
  means nothing without its saturation, so 0 stays neutral.
- A curve is `[[x, y], …]` on 0…255 under `toneCurve`, `toneCurveRed/Green/Blue`.
  The straight line removes the key.
- Preset strength scales curves and saturations; hue and balance stay whole.
- Saving one preset from two layers chains their curves and mixes their tints on
  the colour wheel.

## Reading `.xmp`

- Read now: Whites, Blacks, 24 HSL values, shadow / midtone / highlight / global
  tint with balance, the four point curves.
- Fields inside `crs:Look` and masks are skipped: same names, other meaning.
- **An absolute Temperature / Tint is no longer imported.** It is the light one
  raw file was shot in, so it is a correction and not a look. Incremental values
  still come over.
- Read since ADR-0035: parametric curve, camera calibration.
- Texture, Clarity, Dehaze, grain and vignette: ADR-0036.
- Not read: noise reduction (since done, ADR-0037), lens correction (the app has it, ADR-0043).

The formulas are this app's own. Adobe does not publish theirs, so an imported
preset is close to Lightroom's result and not equal to it; the difference has
not been measured.

## Measured (M1 Pro)

- Lowest PSNR against the `Double` reference over every new slider at ±100 and
  every curve: above 100 dB (bar: 45).
- 6000×4000 with every colour control on: 13 ms.
