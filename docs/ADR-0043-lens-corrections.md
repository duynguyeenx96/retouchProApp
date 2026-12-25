# ADR-0043 — "Ống kính": lens corrections, and "Khớp màu" as a panel of its own

2026-12-23. Status: built and tested on macOS; the profile switch and the manual
sliders were clicked on the Mac and on the iPhone on 2026-12-25.

## Why

The user asked for Lightroom's Lens Corrections, and for colour matching out of the
"Màu" panel. Both work on the whole photo, so both stand on the rail right after
"Màu": Màu · Khớp màu · Ống kính · Mặt · Da · …

## Where the numbers come from

`CIRAWFilter.isLensCorrectionSupported` is false for every RAW the user has. The
Sony files carry the lens's tables themselves, in the first SubIFD
(`LensProfileReader`): 0x7032 falloff, 0x7035 red and blue shift, 0x7037 distortion.
Entry *i* of *n* stands at `(i + 0.5) / (n − 1)` of the way to the corner.

* distortion: photo radius = straight radius × (value / 2¹⁴ + 1);
* colour: red (blue) lies at green's radius × (value / 2²¹ + 1);
* falloff: light that arrives = 2^(0.5 − 2^(value / 2¹³ − 1)).

Checked on the sensor data of the user's files: neither macOS nor the camera has
taken the falloff out already, so nothing is corrected twice. The red shift agrees
with the table in direction, and roughly in size, on the lenses that have one. The
blue one is less sure. On the FE 24-70 the table asks for about twice what was
measured, and two of its exports came out no better; on the Tamron 70-180 it points
the other way in the middle of the frame, and blue came out slightly worse. The
measurement can be biased by colour from focus, so the maker's table is followed as
it is. The difference is about one pixel at most. To be looked at again if blue
fringes show.

The straightening is checked on made-up pictures and by eye on exports: the user's
photos have too few long straight edges near the border to measure it.

Other files (JPEG, DNG from Lightroom, other makes) have no such tables, and the
panel says so.

## Decisions

* **A section of its own, `lens`, outside `SectionKey.all`.** It describes the lens
  and not a look: copy and paste carries it, a preset never does, and applying a
  preset leaves it alone. Only the switch is stored, so a paste makes every photo
  follow *its own* profile.
* **Off until switched on**, so no photo edited before changes. "Bật hồ sơ cho N ảnh"
  sets it on a selection as one undo step and skips photos without a profile.
* **Straightening is part of `CropFrame`** (`LensWarp`), the one place that maps the
  picture shown to the photo stored. Faces, spots and brush strokes stay in the
  coordinates of the photo; canvas, Navigator, thumbnails and export cannot
  disagree. It is scaled so that no edge is empty and the pixel size stays. "Trước"
  shows the photo as the lens drew it.
* **Falloff is undone inside the RAW development** (`linearSpaceFilter`), where values
  are still light: there it is the same as exposure, pixel for pixel (tested). After
  the camera's tone curve the same gain would raise the contrast.
* **`LensRenderNode`**, after noise reduction and before colour: red and blue laid
  back over green, defringe, manual vignette.
* **Defringe** (replaced by ADR-0057) takes the colour out of a thin purple (green) line where light meets
  dark. "Thin" means that both sides across it are free of the colour, so a purple
  dress keeps its edge.

## Not done

* No profiles for other makes, and none to choose by hand.
* ~~No Transform (perspective) sliders.~~ ADR-0047.
* Lightroom presets' lens settings are not read; `crs:VignetteAmount` still goes to
  the "Hiệu ứng" vignette (ADR-0036).
* The "Hiệu ứng" vignette is placed without the straightening, so it can sit a few
  per cent off.
