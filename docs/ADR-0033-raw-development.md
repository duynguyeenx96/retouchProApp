# ADR-0033 — Exposure and white balance made in the RAW

2026-12-23. Follows spike S4 (`Research/spikes/S4-ciraw`). Extends ADR-0023 (Kelvin), 0029 (light), 0030 (look layer).

## Decision

On macOS a RAW photo's **own** exposure, temperature and tint are parameters of
its development (`RAWDeveloper`, a retained `CIRAWFilter`). The render graph then
gets that picture and the document without those three values. JPEGs, preset
values (look layer) and iOS keep the multiplication in `rp_color_composite`.
Flag: `RPEngineFeatureFlags.rawDevelopment`, set by the Mac app.

Canvas, thumbnails and export all ask `RAWDevelopment(state, url:)`, so they
cannot disagree about which way a photo goes.

## Old photos keep their colours

`perImage.rawDevelop` marks a photo as corrected in the RAW. No mark and a
non-zero correction is an older edit and renders as before.

| edit | result |
|---|---|
| first correction on an untouched photo | marked |
| dragging a slider on an old photo | stays old |
| auto, white picker, colour match, changing the values | marked |
| paste from a RAW photo | the source's own way |
| all three back to 0 | mark removed |

A photo with no correction is shown as ImageIO decodes it, before and after this change.

## Sliders

Same range and direction. 0 is As Shot. Temperature takes 0.8 of the JPEG
slider's mired step from the camera's own reading, tint 18 units at 100: near-grey
pixels of five a6300 photos land within 12 % of where a JPEG would.

`ColorMatch` solves for the JPEG arithmetic, so on RAW its answer is a first
guess; `RAWColorResponse` develops a 512 px picture with it and corrects.

## Measured (M1 Pro, 16 photos, three camera resolutions)

- Untouched, against ImageIO: 0.01–0.03 / 255 at 6000 px; 0.5–1.5 at 2048 px (another downsampling filter).
- Slider change, graph included, 2048 px: p50 2.3–4.4 ms, p95 4–14 ms. First development ~0.2–0.35 s.
- Colour match error (red/blue, green): up to 9 % solved as JPEG, at most 0.3 % after correction. Three
  photos with a strong cast stay 4–21 % off in green: the tint slider ends there.
- Memory: ~1.2 GB while a RAW photo is open, returned when it closes. Neither switching off
  `cacheIntermediates` nor `memoryTarget` lowers it. Export at 33 MP peaks at 1.6–1.8 GB.
- A corrected RAW thumbnail costs ~0.2 s instead of ~10 ms; they are made one at a time.

## Limits

- iPhone is not measured, so it still multiplies: a photo marked on the Mac looks slightly different there.
- Until the file is read (0.3 s after opening an untouched photo) a drag shows the old arithmetic.
- The real-file tests need `Research/data/DSC05123.ARW`, which is not in the repository.
