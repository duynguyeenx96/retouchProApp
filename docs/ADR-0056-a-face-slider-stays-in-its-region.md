# ADR-0056: a face slider stays in its region

2026-12-24. The user, on the iPhone: "Rộng miệng" at +100 made the whole head larger.

## Cause

A slider only gave the warp the points of its own region. Nothing held the rest, so the
moving-least-squares field carried it along: asked for 2 % of the face width at the lips, it moved
the face outline 3 to 7 % and the eyes 3 to 6 %, more the smaller the face is in the frame.
"Khoảng cách mắt", "Thu nhỏ mũi" and the others did the same. The lens correction was not
involved: it is applied after the reshape, on the finished picture.

## Decision

* Every feature the sliders do not touch is held where it is, and so are two rings round the head
  (2 and 5 times the face outline). A ring point on another face is left out.
* The lattice gets denser for a small face (65, 129 or 257 a side, at least 24 cells across the
  smallest face), in the preview and in the export.
* Clicks on the edited picture solve the deformation at the point instead of on a second lattice.

`FaceReshapeTests.aSliderStaysInItsRegion` checks it for all fifteen sliders and three face sizes.
Photos already edited with these sliders look different: only the chosen part changes now.

"Ống kính" is back in the phone's row, since "Tự động" switches the lens profile on
(changes ADR-0054).
