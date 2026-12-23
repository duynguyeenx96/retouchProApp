# ADR-0044 — The "Mặt" sliders go both ways

Status: accepted — 2026-12-23. Amends ADR-0010 and ADR-0016 for the "Mặt" group.

## Context

Every "Mặt" slider ran 0…100 in the one direction a retoucher was assumed to want:
slimmer, narrower, shorter. A thin face had no way to be filled out.

## Decision

All fifteen run −100…100 with 0 in the middle. The positive half is unchanged, so
saved projects and presets render as before. "Đầu" and "Tạo khối" write to the same
section and stay 0…100, which is why `Slider.bidirectionalParameters` lists the keys.

The negative half is the same move with the sign turned, with two exceptions:

* **Môi đầy** thins the lip from its inner edge, by the same 22 %. Measured from the
  mouth's centre line, as the positive half is, the outer edge of an open mouth would
  be pulled through the inner one.
* A pull **toward the midline** is capped at half a point's distance from it. The
  outward one now has the same cap, or widening the bridge of the nose would tear the
  two sides of a point on the midline apart.

## Measured

Smallest cell of the warp mesh over the 11 a6300 faces (1 = unmoved, below 0 = the
picture folds over itself), 65-point grid:

| | +100 | −100 |
|---|---|---|
| Bóp mặt | 0.48 | 0.88 |
| Gò má | 0.82 | 0.89 |
| Hàm | 0.72 | 0.81 |
| Bóp mặt + Gò má + Hàm | 0.48 | 0.77 |
| weakest single slider | 0.48 (Bóp mặt) | 0.58 (Khoảng cách mắt) |
| all fifteen | −0.08 | 0.45 |

Three sliders pushed to opposite ends on the same spot can still fold at the export
grid: eyes together + eyes larger + bridge wider (−0.16). So could the old positive
half with everything at 100 (−0.65). `FaceReshapeTests` holds every slider at −100
and mixes of both signs at ±50 above 0.1.
