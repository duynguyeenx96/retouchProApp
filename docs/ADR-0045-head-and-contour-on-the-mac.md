# ADR-0045 — "Đầu" and "Tạo khối" switched on, on the Mac

Status: accepted — 2026-12-23
Amends: ADR-0020 (jaw shading), ADR-0022 (head reshape)

## Context

Both groups had an engine and a panel, and were off for want of an iPhone number.
The product is the Mac app now, and both are measured there. Before switching
"Đầu" on, its warp was solved on 22 faces (22 photos, all three sliders at 100,
export grid). Four things were wrong, and only the first was known:

1. The face crop cut the hair above the brows on 22 of 22 faces.
2. "Thu nhỏ đầu" moved the shoulders (median 0.12 face widths) nearly as far as
   the crown (0.15): the head did not get smaller against the body.
3. With the head near the edge of the picture the mesh folded (smallest cell −3.3).
4. "Phồng tóc" pushed the hairline up with the hair, so the forehead grew.

## Decision

**A second parsing run for the head.** Same model, a crop of 2.5 × the face
instead of 1.87, read for hair and hat only (`AnalyzedFace.headParsing`,
`RenderMaskKind.headCover`). Skin, eyes and lips still come from the tight crop.

| crop | hair cut above the brows | agreement with the tight crop, worst |
|---|---|---|
| 1.87 | 22 of 22 | – |
| 2.2 | 4 | 0.79 |
| **2.5** | **2** (hair blown sideways) | 0.75 |
| 2.8 | 1 | 0.46 |
| 3.2 | 2 | 0.42 |

From 2.8 the model calls background hair or a hat. The run happens only in a build
with the head sliders on.

**Only the head moves.** The size slider ends at the shoulders. Identity points lie
over the body and round the head, and the picture's edges are pinned 24 times a
side. Points within half a face width of an edge move less, and not at all on it.
One person's still points are left out where another person's head is.

**The hairline stays.** A boundary point with hair further out along its ray is the
hairline; "Phồng tóc" does not move it.

**One jaw shadow.** The jaw was three ellipses a side with gaps between them. It is
five, each reaching to the centre of the next, where two falloffs add up to 1. The
weakest point of the band is 0.9 of the peak on 22 faces. The limit is 256 lobes,
17 faces.

## Measured

| at 100, 22 faces | before | after |
|---|---|---|
| smallest cell, any one slider | −3.34 | 0.41 |
| smallest cell, all three | −3.14 | 0.29 |
| body, median / worst (face widths) | 0.120 / 0.179 | 0.016 / 0.033 |
| face moved by "Phồng tóc", worst | 0.036 | 0.011 |
| crown moved by "Thu nhỏ đầu", median | 0.157 | 0.154 |
| picture edge, worst, 2048 px | not measured | 2.6 px |

A head slider renders in about 1.2 ms at 2048 px (M1 Pro).

The second parsing run adds 6 to 15 ms to the one analysis per photo (8 photos with one
face each, Release, M1 Pro: 23–39 ms without it, 31–54 ms with it). The jaw band was
looked at on four of those photos at 50 and 100 and is one line.

## Left open

* A shaved head has no hair to trace: the panel says so and the sliders do nothing.
* The amounts are not tuned by a retoucher. "Hẹp đầu" is the mildest.
* On an iPhone both groups stay off, and their panels say why. (On since ADR-0055.)
