# ADR-0059 — "Trang điểm" brings out the makeup the model already wears

2026-12-25. Status: on, Mac. Replaces the painted makeup of the `feat/5-makeup-sliders`
branch, which stays unmerged.

## Why

The branch drew lipstick, blush and eye shadow of its own on the face. The user tried it and
found it terrible, and asked instead: "find the makeup the model has on, and make that stand
out". Also asked for: a button that shows what was found, as "Hiện vùng da" does.

## Decision

* **Three sliders, Son, Má hồng, Mắt.** Nothing is painted. Each takes the difference between
  the makeup and the bare skin of the same face, and adds more of it. No makeup, no difference,
  next to no change.
* **Colour is compared as chroma over lightness, in OKLab.** Light and shadow leave it alone, so
  a shaded cheek is not taken for blush. Bare skin is the median over the face without lips,
  eyes and brows.
* **A small upright map per face**, always 320 pixels for the width of the face, so a preview and
  an export find the same. The mesh says where makeup can be, the parsing masks take out hair,
  hands and glasses.
* **The strength is worked out on the map, the picture is changed pixel by pixel.** Texture and
  noise stay what they were.
* **"Hiện vùng trang điểm" tints what was found blue.** Lips and blush are red already, red over
  them would show nothing. It is a view, never saved or exported.
* Runs after the skin (270), before the shape of the face, so the map sees the face it was
  measured on.

## Measured

* Against a reference in Double: 87.5 and 84.1 dB.
* Eleven RAW portraits at 2048 pixels, 17 to 34 ms each, first run included. At 50 and at 100
  each looks natural, dark photos do not turn purple, the blue lies on lips, cheeks and lids.
  Hair and fingers over the face are mostly left out, not entirely.

## Limits

* A face without a whole mesh (strong profile) gets nothing.
* Cheeks red from sun or a laugh count as blush.
* No retoucher has tuned it. Not measured on the iPhone.
