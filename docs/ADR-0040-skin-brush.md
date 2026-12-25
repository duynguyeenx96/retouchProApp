# ADR-0040 — "Cọ da": retouch where the brush passes

2026-12-23. Status: built and tested on macOS; the new buttons have not been
clicked through in the app yet. (2026-12-24: "Mịn da" and "Đều màu" have. 2026-12-25:
"Khử đỏ", "Sáng lên" and "Tối đi" on the iPhone; nothing changed outside the strokes.)

## Why

The sliders work on an area the app finds. Where it finds the wrong one, or the
photo needs work in one place only, the user wants to decide: pick what the brush
does, paint, and paint again for more, as with dodge & burn. And "Khử đỏ" had
taken pores off the nose, which ADR-0039 claimed it did not.

## Decisions

* **Five brushes** on the skin panels: Mịn da, Khử đỏ, Đều màu, Sáng lên, Tối đi.
  They change what they pass over and nothing else, need no face or skin found,
  and neither the skin area nor "Cọ mask" limits them. The sliders stay; at 0
  nothing is automatic.
* **Passes add up.** Each takes "Lực mỗi lượt" of what is left, so 30 % gives 30,
  51, 66 …, also when going back and forth within one stroke; a click is one pass.
  "Tẩy bớt" takes the same share off. Exposures add in the exponent, so the order
  and grouping of stamps do not matter: live, reopened and exported are the same.
* **"Mịn da" of the brush is frequency separation.** It takes out what is coarser
  than 0.004 of the face's width and flatter than features; pores stay however
  often it passes. The slider is as before, and still takes pores with it: changing
  it would change the look of saved projects and presets.
* **"Khử đỏ" and "Đều màu" look round the stroke** for healthy skin, three radii
  wide, or at the skin found.
* **Without a face** sizes assume one half as wide as the photo's short side.
* **Strokes are the photo's**, in 0–1 coordinates, one undo step each, beside those
  of the other brushes: document version 3, only written when used. An older build
  refuses the file rather than losing them.
* **Tone corrections are worked out on the grid only** and added to every pixel
  alike (this replaces the per-pixel correction of ADR-0039). A pore is redder than
  the skin round it, so correcting each pixel by itself flattened pores. Two guards
  keep the light rim off a nostril: cells with little skin count for little, and a
  pixel lighter than its cell is lifted that much less.

## Measured

Contrast left on the inflamed-acne close-up, 1 = the original (pores: finer than
0.0025 of its width; blotches: 0.005 to 0.013). It was judged on this one photo.

| | pores, nose | pores, cheek | blotches, cheek |
|---|---|---|---|
| slider Khử đỏ 100, before | 0.86 | 0.88 | 0.70 |
| slider Khử đỏ 100 | 1.02 | 0.99 | 0.79 |
| slider Đều màu 100 | 1.01 | 0.98 | 0.73 |
| Mịn 40 + Giữ texture 50 + Khử đỏ 80 + Đều màu 50 | 0.91 | 0.82 | 0.54 |
| brush Mịn da, 3 passes | – | 0.99 | 0.83 |
| brush Mịn da, 8 passes | – | 0.99 | 0.75 |
| healing + Mịn 4, Khử đỏ 2, Đều màu 2 passes | – | 0.97 | 0.64 |

The tone table of ADR-0039 (15 photos) came out within 0.01 of what it was.

Speed (M1 Pro): all five brushes together 9 ms a frame on the 2048 px canvas, 70 ms
at full size. Dragging a slider with every group on: 14–15 ms, as before.

## Not covered

* Not run on an iPhone.
* Marks themselves are for "Tìm mụn" and "Tẩy vết"; no number of passes removes one.
