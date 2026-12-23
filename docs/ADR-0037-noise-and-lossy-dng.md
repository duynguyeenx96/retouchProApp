# ADR-0037 — Noise reduction, and DNGs that develop to black

2026-12-23. Extends ADR-0033 / 0036.

## Noise reduction

Two sliders in the colour section, under "Khử noise": `noise` (brightness) and
`noiseColour`. One graph node, `noise` (stage 50, before colour), run only when
either is up. `CIRAWFilter`'s own noise reduction was not usable: it reports none
for the DNGs at hand, and it does nothing for a JPEG.

- Non-local means: each pixel becomes the average of the pixels within 5 whose
  5×5 surroundings look like its own, so a strand of hair is averaged along
  itself. The first version, a wavelet shrink, removed hair, cloth and soft
  shadows together with the noise at high settings.
- How alike is judged against the noise measured in the picture being rendered:
  the variance left in 16×16 blocks after taking out a slope, lower quartile, by
  brightness. So one setting suits a whole set, the canvas and the export each
  measure their own size, and a clean photo is left nearly alone.
- How strict the likeness is trades grain for hair. As shipped, at 100 a flat area
  keeps 18 % of its noise, and lines 7 pixels apart keep 89 / 65 / 41 % of their
  contrast at noise of 0.6 / 0.85 / 1.1 times their own strength. Looser cleaned
  flat areas to 12 % but kept only 61 / 26 / 9 %. Strands fainter than the noise
  are still partly lost.
- The sliders only mix the cleaned picture in, brightness and colour apart. 100
  is all of it. The canvas keeps the cleaned picture while its source is
  unchanged (`RenderRequest.sourceVersion`).
- M1 Pro: 20 MP about 0.65 s of GPU time per exported photo; the canvas about
  95 ms once per photo, then under 1 ms. Moving a RAW's exposure or white balance
  makes a new source each time, so those drags pay the 95 ms.
- The canvas works at 2048 pixels, so it shows less noise than the file has.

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
(2688×4032 against 3226×4032 in the sample). A Lightroom DNG that can be read is another matter: ADR-0038. Exposure and white balance are then
applied as on a JPEG. A line under the canvas says so. A DNG exported without
lossy compression opens normally.
