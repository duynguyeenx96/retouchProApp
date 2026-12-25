# ADR-0062 — An imported preset looks the way it does in Lightroom

2026-12-26. Replaces the formulas of ADR-0032 and ADR-0035, keeps their controls.

## Why

The same RAW with the same imported preset came out bright and green here, dark and blue in
Lightroom. The mean difference was 45 of 255. Three causes: the preset's white balance was not
imported, the sliders shared Lightroom's names but not its response, and colours were mixed after
the tone curve instead of before it.

## Decision

Camera Raw, the engine Lightroom uses, was given test charts and four RAW photos with one slider
moved at a time. What came out was fitted with our own formulas and small tables
(`LightroomTables.swift`). Nothing was taken from Adobe's profiles or files.

In linear ProPhoto, in this order:

1. Undo the base tone curve. Calibration matrix, hue / saturation / luminance per colour,
   saturation, a preset's exposure. Do the base tone curve again.
2. Vibrance.
3. Highlights and Shadows: one gain per colour, by its lightness.
4. Whites, Blacks, Contrast and the drawn curve: the largest and smallest channel go through the
   curve, the third keeps its place between them, so hues stay.
5. The red, green and blue curves.
6. Colour grading, on odds l / (1 − l), so black and white stay.

* **Highlights, Shadows, Whites up and Blacks down follow the picture**, as they do in Lightroom.
  A pass of 320 pixels width measures its median, spread, white and black.
* **A preset's white balance** is a target in Kelvin and tint, for RAW only. It is reached from the
  photo's as-shot value. What the photo had been corrected by is where it starts from, and what the
  user moves afterwards is on top. "Khớp màu" and "As Shot" set the start again.
* **That white balance fades out towards white**, from 75 % up. Where the sensor was full there is
  no colour of light to correct; before this a blown sky took a tint and an outline.
* **A dark vignette is less light before the tone curve**, `1 − (1 − (1 − a)^2.36) · s(r)` with a
  logistic `s`, so bright skies give way last. It is about three times as strong as ADR-0036's at
  the same number. Lightroom's lens-correction vignette is gentler: the import turns it into the
  same slider at a lower amount and further out.
* **Drawn curves are natural cubic splines**, like Lightroom's.
* The photo's own exposure and white balance keep ADR-0023: a plain gain in linear light, which
  "Khớp màu" relies on.

## Measured

Mean difference from Camera Raw over 13 presets, of 255:

| photo | without the preset | with it, in the app |
|---|---|---|
| evening portrait | 25.9 | 7.5 |
| bright portrait | 27.4 | 8.1 |
| hazy, against the light | 21.6 | 11.5 |
| daylight, landscape format | 24.4 | 7.2 |

For the pair the complaint was about, the app was at 45.2 before and is at 4.8 now. All effects are included.
The kernel agrees with a `Double` reference at 52 dB with everything on, at 64 dB or more with
one slider.

## Limits

* Edits made by hand before this look different now.
* Presets imported before this have no white balance, no blending and the old parametric curve
  until they are imported again.
* On a hazy photo against the light, heavy presets stay bluer in the dark greens than in
  Lightroom.
* Hazy photos also keep a little less contrast than in Lightroom.
* The vignette's feather and roundness are not read.
* Texture, Clarity, Dehaze and grain are still this app's own (ADR-0036).
* Fitted on Sony cameras with Adobe Color. Other cameras start from another base.
* "Shadow tint" of the calibration does nothing in current Camera Raw and is ignored.
