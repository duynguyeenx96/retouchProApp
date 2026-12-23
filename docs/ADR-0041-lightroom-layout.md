# ADR-0041 — The Mac editor is laid out like Lightroom

2026-12-23. Status: built and tested on macOS; not clicked through in the app yet.

## Why

The user works in Lightroom and asked for its familiar places: presets and a live
view on the left, the histogram on the right, sliders that look like its own. This
replaces the Evoto-like arrangement of screen 1b (`docs/design/SPEC.md`) on the
Mac. The phone keeps its layout.

## Decisions

* **Left panel, 240 pt**: Navigator, presets, copy / paste settings, in Lightroom's
  order. The preset list is always there, so the rail has no "Preset" button while
  the panel is open.
* **Navigator** draws the canvas's own last render, small; it never runs the graph
  again. The picture is averaged down first (Lanczos), or hair would sparkle. A
  white frame marks what the canvas shows; press or drag to go there; Fit, 100 %,
  200 %.
* **A preset under the pointer shows in the Navigator**, in colour only, through the
  renderer of the thumbnails, after 80 ms on the row. Nothing is written.
* **Histogram on top of the right panel**, with ISO, focal length, aperture and
  shutter under it. It no longer covers the photo (this replaces the place chosen in
  ADR-0024, not how it is measured). It dims while the canvas shows the original.
* **Sliders on one line**: label, track, value. Double-click the label or the track
  for 0; drag sideways on the number for one unit every two points, because the
  track is now half as long as it was. Temperature and tint have coloured tracks.
* **"Màu" follows the Develop module**: Cơ bản (white balance, light, presence),
  matching a reference photo, curve, HSL, colour grading, noise, effects,
  calibration. "Cơ bản" keeps the stored key of "Ánh sáng", so it opens for whoever
  had that open.
* **"Màu" is on top of the rail, and the panel a fresh editor opens on**, on the
  phone too: the user does colour before retouching. It was last until now.
* **The rail of tools stays on the far right**, with its labels. Lightroom has no
  counterpart to the retouching groups.
* **Tab** hides both sides. A strip at the left edge shuts the left panel alone, and
  that is remembered. Under 1180 pt the left panel gives way to the photo, and
  "Preset" is back on the rail.

## Not covered

* The canvas opens on Trước | Sau the first time; Y or "Hai khung" switches, and the choice is kept.
* The filmstrip stays under the canvas and does not run under the panels, which need
  the height.
* No eye icon to switch a group off for a moment, and no solo mode.
