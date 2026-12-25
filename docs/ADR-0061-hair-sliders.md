# ADR-0061 — "Tóc": gloss, lighter, darker

2026-12-25. Status: on, Mac. Dyeing hair is dropped.

## Decision

* **Wherever the photo shows hair**, by the body-part model that "Sửa da" uses already: long hair
  and hair over the shoulder too, which the face masks do not reach.
* **Half sure is not sure.** The mask is coarse and its edge lies on the background, so it only
  counts from 0.35 and fully from 0.85.
* **"Bóng tóc"** sets strands further apart from their surroundings and lifts those that shine.
* **"Sáng tóc" and "Tối tóc"** multiply all three channels by one factor, so brown stays brown.
* **The gaps between strands follow their surroundings.** With a plain gamma, 100 filled the hair
  with flat black or laid a fog over it. What is darker than its surroundings now changes as much
  as they do. Exponents 0.72 and 1.35.
* The group says "Không nhận ra tóc trong ảnh này." when there is none. `RPDisableGroups` turns
  it off as `hair`; it goes with `bodySkin`.

## Measured

Eleven RAW portraits, each slider at 100: hair was found in all of them, strands stay visible, no
change on skin, clothes or background that could be seen.

## Limits

* Loose strands outside the head are not in the mask and keep their colour.
* Very thin fringe over the forehead is partly left out.
* No retoucher has tuned it. Not measured on the iPhone.
