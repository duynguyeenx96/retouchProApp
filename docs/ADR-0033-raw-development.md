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

- iPhone: measured and on since ADR-0055, with 8 GB of memory or more. Others still multiply.
- Until the file is read (0.3 s after opening an untouched photo) a drag shows the old arithmetic.
- The real-file tests need `Research/data/DSC05123.ARW`, which is not in the repository.

## Addendum 2026-12-24 — export speed

An export decoded the whole RAW file with ImageIO (0.6 to 1 s), kept only its size, and
developed the file again. `ImageDecoder.decodedSize` now tells the size without decoding. On
the Mac, `BatchQueue` also prepares the next photo's faces and masks while one renders; still
one render at a time. The iPhone does not prepare ahead: it has no memory for a second RAW
file (ADR-0055).

13 RAW photos of 12 to 33 MP on an M1 Pro, exposure, highlights and lens profile set, face
models replaced by a 40 ms wait: 1.52 s a photo before, 0.63 after, files the same byte for
byte. iPhone 16 Pro: 0.7 to 1.1 s a photo, as before.

Later the same day: faces and "Sửa da" masks of one photo share one decode of its preview
(`ExportPreview`). Same photos and method, a second decode per photo against none: 0.68 s and
0.58 s a photo, files the same. The skin model's own time is not in either number.
