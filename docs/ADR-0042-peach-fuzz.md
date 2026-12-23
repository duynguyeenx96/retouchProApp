# ADR-0042 — "Lông tơ": a brush for fine hair on the skin

2026-12-23. Status: built and tested on macOS; not clicked through in the app yet.

## Why

Side light catches the down on a cheek or a jaw. "Mịn da" leaves it, because it
keeps everything as fine as pores, and healing it hair by hair takes for ever.

## Decisions

* **A sixth brush of "Cọ da"** (ADR-0040), with its rules: it works where it passes,
  passes add up, "Tẩy bớt" takes off. No slider: brows, lashes and hair are fine
  lines too, and only the user knows which to keep.
* **A hair is a line that differs from the skin on both sides.** Twelve directions
  are tried at each painted pixel, the mean along a short line against the means
  beside it. Lighter and darker hairs both count. A pore is as long as it is wide
  and averages away; the edge of a shadow has one side only.
* **A faint hair has its height taken off**, so the skin's grain stays. A strong one
  is covered with the skin beside it.
* **It runs before the other corrections**, inside the same pass, and costs nothing
  where nothing is painted.

## Measured

On the inflamed-acne close-up, the whole photo painted. Contrast of detail finer than
about five pixels, 1 = the original. It was judged on this one photo.

| passes at 30 % | cheek with fuzz | cheek, little fuzz | nose, pores only |
|---|---|---|---|
| 1 | 0.71 | 0.85 | 0.99 |
| 3 | 0.50 | 0.74 | 0.98 |
| 8 | 0.50 | 0.71 | 0.98 |

All six brushes at once: 9.9 ms a frame on the 2048 px canvas (five took 9.4), 71 ms
at full size.

## Not covered

* Strands of hair across the face are wider than what it looks for. Use "Tẩy vết".
* Where the down is dense, faint traces of its direction stay.
* On a noisy photo some of the noise under the brush goes too.
* Not tried on dark hair above a lip: there is no such photo here.
