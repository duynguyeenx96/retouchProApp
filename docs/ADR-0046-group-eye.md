# ADR-0046 — The eye: switching one group off

Status: accepted — 2026-12-23

## Why

To judge one group ("Da", "Màu"…) it has to be taken off for a moment without losing
its numbers. "Xem gốc" takes everything off. Lightroom has the same switch per panel.

## Decision

* An eye in the panel's header, next to "Đặt lại". It is part of the document: one
  undo step, saved with the photo, followed by canvas, thumbnails and export alike.
* The document lists **what** each switched-off group hides (`EditState.hiddenGroups`:
  a section, a parameter, a value of this photo, or the strokes of "Cọ da").
  `EditState.visible` leaves those out. So nothing that renders has to know the panels,
  and there are four places that call it: canvas, thumbnails, export, and the
  reference of "Khớp màu".
* Moving a slider of a group that is off, painting with its brush, a preset or a batch
  that changes it: the group comes on again. A change nobody can see looks like a bug.
* A paste carries the switches along with the values, except those about something only
  one photo has (found acne). A preset saved from the photo is what the photo looks
  like, so without the groups that are off.
* "Cọ da" belongs to "Mịn da", the first of the three panels that show it.
