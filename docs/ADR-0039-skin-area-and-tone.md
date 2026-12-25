# ADR-0039 — Skin without a whole face, an area the user can correct, and tone

2026-12-23. Status: built and tested on macOS; the new buttons have not been
clicked through in the app yet. (All of them have by 2026-12-25; "Về vùng tự nhận" on the iPhone only.)

## Why

The skin sliders and "Tìm mụn" needed a detected face. A close-up of a cheek got
nothing, and where the area was wrong there was no way to correct it. "Khử đỏ" and
"Đều màu da" pulled towards a blur that contained the acne itself, which turned
marks grey-brown.

## Decisions

* **No face found:** the parsing model runs on the whole photo at two framings.
  Skin counts only where both agree, over enough of the picture, and of about one
  colour (`SkinOnlyParser`). The space round the photo is grey: black made the
  model take a white cuff for skin.
* **The user's word is final.** "Thêm vùng da" and "Bớt vùng da" paint over what
  was found, the later stroke winning; "Hiện vùng da" shows the result and "Về
  vùng tự nhận" drops the strokes. They are per-photo strokes in 0–1 coordinates
  with undo, stored beside those of "Cọ mask" (document version 2, only written
  when used). All skin sliders, the search and the export follow them. "Cọ mask"
  stays a limit on top and does not change what counts as healthy skin.
* **The nose is skin.** The model labels it apart, and it had been left out.
* **Tone goes to the healthy skin nearby**: a blur over skin only, in which redder
  and darker skin counts for little (`SkinToneShaders.metal`), worked out on a grid
  that gives a face 100 px, so canvas and export agree. Only colour and lightness
  of a patch move. (This first version did cost pores: 0.86 of their contrast left
  on a nose with "Khử đỏ" at 100. Corrected in ADR-0040.)
* **Shade is not redness.** Shadow on skin is warmer than lit skin. It darkens red
  as well as green, blood hardly darkens red; measured over an area wider than a
  mark, that part is taken out of the correction. It can only reduce a correction.
* **What is no skin is left alone** even inside the area: nostrils, hairs, and
  anything with less than about half the redness of the healthy skin there. A share,
  not a fixed step, or a white sleeve beside pale skin is dyed.
* **Search:** heads of pus and swollen red spots have searches of their own,
  beside the one for dark dots (ADR-0034).

## Measured

* 85 crops of retouching photos: skin alone in 54, a face in 15, **nothing in 16**
  (tight cheeks, foreheads, half faces); those need the brush. None of 70
  pictures without people was taken for skin.
* Search: 38 of the 42 labelled marks, as before. The close-up with inflamed acne
  went from 38 to 59 marks. Hairs and glitter had been false finds of the first
  version and set the limits.
* Tone, 15 photos, slider at 100. "Left" is the contrast of the reddest marks
  against their ring; "shade" and "white" are how far (ΔE in a, b) shadowed skin
  and white cloth inside the area move.

  | | left | shade | white |
  |---|---|---|---|
  | Khử đỏ, before shade was split off | 0.68 | 2.3 | 0.1 |
  | Khử đỏ | 0.71 | 0.2 | 0.1 |
  | Đều màu da, before | 0.61 | 3.6 | 1.8 |
  | Đều màu da | 0.62 | 1.2 | 0.2 |

* Speed (M1 Pro, 2048 px canvas, every group on): 14 ms a frame while dragging,
  8 ms before this change. A first version took 43 ms: its grid gave a face 200 px,
  which for a small face is nearly the whole picture; 100 px gives the same figures
  in the table above. All skin sliders on a full-size photo: 74 ms, 34 before.

## Not covered

* Inflamed acne was judged on one photo. In deep shadow its redness is taken off
  less than in the light.
* With a face in the photo, other bare skin has to be painted in for the search.
* Not run on an iPhone.
