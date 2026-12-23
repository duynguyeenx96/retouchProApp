# ADR-0047 — Perspective ("Phối cảnh")

Status: accepted — 2026-12-24

## Why

A building photographed from below leans together at the top; a room taken a little
from the side has one wall larger than the other. ADR-0043 left this out.

## Decision

* Three sliders in the "Ống kính" panel, −100…100, signs as in Lightroom:
  **Dọc** (− opens the top out), **Ngang** (+ opens the right out), **Tỉ lệ**
  (+ taller and narrower).
* It is what a camera turned by up to 35° would have seen, for a lens of about 35 mm.
  Dọc and Ngang together are **one** turn about one axis, not one turn after the other:
  otherwise the result depends on which side of the stored photo is up.
* "Dọc" means the picture as it stands on screen. On a photo turned by "Xoay" the
  sliders are mapped to the stored photo (`LensPerspective.onPhoto(turned:)`). Turning
  a photo that is already straightened keeps it so: the sliders change places
  (`EditState.replaceCrop`).
* No empty edges and nothing wasted: the picture is as large as it can be with all four
  corners still inside the photo, and the middle of the photo stays in the middle.
* It is part of `LensWarp`, in front of the radial table: one lookup into the stored
  photo per pixel, so nothing is resampled twice, and masks, faces, brush strokes and
  spots, which live on the stored photo, stay where they are.
* It belongs to the `lens` section: a copy and paste carries it, a preset does not.

## Checked

`LensCorrectionTests`: edges, middle, there and back, directions, quarter turns.
`CropPassTests`: the canvas shader and the exported file against `CropFrame`.

## Not done

* No automatic levelling ("Upright"), no guides to draw, no scale or offset.
* Lightroom presets' `crs:PerspectiveVertical`… are not read.
