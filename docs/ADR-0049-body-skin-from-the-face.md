# ADR-0049 — "Sửa da" learns the skin from the face in the photo

Status: accepted — 2026-12-24. Replaces the classifier of ADR-0021; its union and its
per-photo switch stay. How the skin is found, and the neck, changed again in ADR-0050.

## Why

ADR-0021 looked for skin with fixed colour rules. They reject deep skin outright and
prefer wood to real skin, so the feature stayed off. Tried on 19 RAW portraits, the old
classifier found no skin at all in one, missed faces in the shade in others, and took
hair, sleeves and a fan for skin.

## Decisions

* **The face is the example.** Its parsed skin gives the middle and spread of two
  colour ratios, which light and shade barely move, and a range of lightness. One such
  look per face, so a group may have several skin tones (`BodySkinFinder`).
* **Hair and clothes are the counter-examples.** The parsing model labels them in the
  same crop. A colour that is seen more often there than on the skin does not count.
* **Only the person is searched.** Without a person mask, or without a face, nothing is
  found, and the panel says "Không phát hiện được da."
* **The neck inside the face crop counts too**, together with the ears, but only while
  the body does (`RenderMaskKind.bareSkin`). It used to be left out, so shoulders
  would have been smoothed and the neck between them and the face not.
* **It can be seen and corrected.** "Hiện vùng da", "Thêm vùng da" and "Bớt vùng da" are
  in this panel as well, and the strokes have the last word (ADR-0039).
* On in the Mac app; still off for every photo until its switch is turned on.

## Measured

* Drawn person, the six skin tones of ADR-0021 in front of a wooden wall: over 98 % of
  the arm found in each, nothing beside it.
* The 19 RAW portraits, by eye: clean in 14. In 5 something of the skin's own colour is
  taken as well: a pink dress (2 photos), a pink cuff, a cream robe in warm light, a
  palm-leaf fan.
  A small strand of hair or a hem is left in a few of the others.
* 48 ms per photo on an M1 Pro, once, plus about 27 ms for the person mask; nothing
  while dragging.

## Not covered

* Cloth or straw of exactly the skin's colour, which needs "Bớt vùng da".
* No hand-painted truth exists for the photos, so no score, only the look of them.
* Not run on an iPhone. (Measured and on since ADR-0055.)
