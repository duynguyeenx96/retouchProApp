# ADR-0037 — Noise reduction, and DNGs that develop to black

2026-12-23. Extends ADR-0033 / 0036.

## Noise reduction

Two sliders in the colour section, under "Khử noise": `noise` (brightness) and
`noiseColour`. One graph node, `noise` (stage 50, before colour), run only when
either is up. `CIRAWFilter`'s own noise reduction was not usable: it reports none
for the DNGs at hand, and it does nothing for a JPEG.

- Five à trous wavelet levels of brightness and two colour differences. At each
  level a pixel's detail is scaled by how far the detail energy of its 5×5
  neighbourhood exceeds the noise expected there, so edges stay.
- The slider is the expected noise, falling level by level. Noise belongs to the
  file's pixels: `RenderRequest.sourceScale` says how much the picture was
  shrunk, and the levels lost to that are skipped over. The canvas works at 2048
  pixels, so it shows less noise than the exported file has, before and after.
- 24 MP: about 140 ms of GPU time. Three extra half-float textures while it runs.

Reading `.xmp`: `LuminanceSmoothing` → `noise`. `ColorNoiseReduction` is not read:
25 is Lightroom's default for every RAW, and the system's RAW development already
does its own.

## DNGs that develop to black

Lightroom's "lossy" DNGs (compression 34892, 8-bit behind a linearisation table)
open without an error in ImageIO and `CIRAWFilter` on macOS 27.3 and come out all
black. `UnreadableDNG` finds them: the tag first, then a small development that is
black while the embedded preview is not. If a later macOS reads them, the second
check lets them through.

For such a file the embedded preview is the photo everywhere: canvas, face
search, export, reported size. Its size and crop may differ from the full picture
(2688×4032 against 3226×4032 in the sample). Exposure and white balance are then
applied as on a JPEG. A line under the canvas says so. A DNG exported without
lossy compression opens normally.
