# ADR-0058 — "Tạo khối" stronger, with softer edges

2026-12-25. Status: on, Mac and iPhone. Changes the constants of ADR-0020 and ADR-0045.

## Why

With all three sliders at 100 a photo changed by 19/255 at most, and more of it was shadow
than light. The user asked for more, "with the edges a little softer".

## Decision

* **The light does the work.** A first version had both halves about twice as strong. The
  user's answer: it blackens the face. The mean over the face had gone from −0.6 to −1.8 of
  255. Now the highlights are more than twice as strong as before, the shadows lighter
  than before and wider, and the face as a whole stays as bright as it was.
* **Curves of its own.** Gamma 0.60 for highlights and 1.60 for shadows. Auto D&B keeps its
  0.81 and 1.22.
* **The colour of the skin stays.** A gamma on each channel turned shadows red and highlights
  pale, scaling the colour turned shadows grey like dirt. Highlights are half scaling, shadows
  a quarter.
* **Wider and softer.** Cheekbone 0.31 × 0.16 face widths (was 0.26 × 0.11), hollow 0.36 × 0.16
  (0.24 × 0.085), nose 0.075 (0.055), jaw 0.13 (0.07). The jaw band fades in at the ear and out
  before the chin.
* **No dark patch where hollow and jaw meet.** The hollow sits further in, and the jaw starts
  below it.
* **Highlights lower**, on the bone and not over the eye.
* **Turned faces.** The nose highlight follows the nose, not the middle of the face. The lobes
  of the side turned away get narrower with it; they lay over the nose.

## Measured

Eleven RAW portraits, frontal, turned, laughing, with a hand or a sleeve over the jaw, all
three at 100. The new column was computed in Python from the photos and their landmarks; that
script was within 1.2 of 255 of the app on four photos, for the first version.

| luminance, of 255 | before | first version | now |
|---|---|---|---|
| largest highlight | 8 to 15 | 18 to 37 | 18 to 34 |
| largest shadow | 10 to 19 | 22 to 31 | 9 to 13 |
| mean over the face | −0.4 to −0.7 | −1.2 to −2.0 | −0.2 to +0.8 |

## Limits

* Photos that already use these sliders look different: brighter, with less shadow.
* A sleeve or hand over the jaw is shaded too, a little. The group reads no mask.
* No retoucher has tuned it.
