# ADR-0050 — "Sửa da" tells skin from clothes with a model

Status: accepted — 2026-12-24. Changes how ADR-0049 finds the skin; its switch, its
strokes and "the face is the example" stay.

## Why

ADR-0049 went by colour alone. In 5 of 19 portraits cloth or straw of the skin's own
colour was taken as well: a pink dress (2 photos), a pink cuff, a cream robe, a
palm-leaf fan. No threshold can separate two things of one colour.

## Decisions

* **MediaPipe's multiclass segmenter** (hair, body skin, face skin, clothes, other
  things; Apache-2.0) says what each place is. Converted 1:1 to Core ML, 8 MB, bundled
  as `BodyParts6` (`Research/spikes/S7-body-parts`). It runs on the device.
* **It decides, the photo's colours refine.** Its map is 256 px wide, so its edges are
  coarse. The likeness to this photo's skin, against its hair and clothes, moves an
  unsure place either way and a sure one hardly. Colour alone never makes cloth into skin.
* **It is shown the people, not the whole photo**, and in 2 x 2 or 3 x 3 overlapping
  parts where faces are small, or it misses hands and necks in a group.
* **A face vouches for its body.** Vision's person mask leaves out some people in a
  group. Where it leaves out a face that was found, a box below that face is searched.
* **The body mask reaches into the face crop.** `rp_body_skin_union` is now a plain
  maximum: lips, eyes and hair are left out by the finder. The old rule kept a strip of
  shoulder bare. The neck comes from here too; the face model takes a sleeve held to the
  chin for a neck.
* Without the model nothing is found, and the panel says so.

## Measured

* Core ML against TFLite on six portraits: the same class at 99.8 % of the pixels or more.
* The 19 portraits of ADR-0049 and 4 not used before, by eye: the dresses, the robe and
  the fan are out in all of them, and an arm in deep shade that was missed is in. Left:
  part of a brown sleeve lining and of the pink cuff in one photo, a hand behind
  out-of-focus flowers and a forearm in the dark that are not found, and in 3 photos a
  bit of white sleeve held to the mouth, which comes from the face model.
* Drawn person whose shirt has the colour of the skin, six tones: over 90 % of the arm
  found, none of the shirt.
* The same drawing where the model is unsure of the arm, or where the arm is in other
  light than the face: about 89 % and 70 % of the arm. The tests hold those levels
  (85 % and 65 %); how much of the loss is only the drawing's narrow arm on a coarse
  map was not looked into.
* Group photos: only tried on portraits set side by side. Three people: all found. Six:
  the smallest hands are missed, and so is one person whose face is not detected.
* 35 to 40 ms per photo for the model on an M1 Pro, 135 to 145 ms in 2 x 2 parts, 280 ms
  in 3 x 3, plus about 50 ms for the finder. Once per photo; nothing while dragging.

## Not covered

* No real group photo, and no hand-painted truth, so no score for the photos.
* Not run on an iPhone, where "Sửa da" stays off.
