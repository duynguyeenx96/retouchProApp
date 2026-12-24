# ADR-0052 — "Vùng sáng" the way Lightroom runs it; marks at the outline; skin outside "Cọ mask"

2026-12-24. Status: built and tested; not clicked through in the app yet.

## "Vùng sáng" is turned round

Positive now brightens highlights and negative brings them back, as in Lightroom. It ran
the other way since ADR-0012, and ADR-0016 kept that so as not to change saved photos.
The user asked for Lightroom's direction.

* `EditState` and `Preset` are at **schema 2**. A file of schema 1, or without a number,
  has `highlights` negated in `color` and in the preset layer `look` as it is read: photos,
  undo steps, the preset library, project presets and the built-in ones. Nothing looks
  different; only the number on the slider changes its sign.
* An older version of the app would read a schema 2 file the wrong way round.
* What was already exported is compared in the form schema 1 wrote
  (`EditState.inFirstSchema`), so a second run of a batch still skips those files.
* Lightroom presets are read as they are, without the negation.

## Marks at the outline of the face

Seen on a close-up against a blue wall: small red marks right at the jaw were not found,
and one that was found was healed with blue in it.

* **Healing.** When the ring round a spot falls into two colours far apart, each in one
  piece, it lies on an outline. Only the samples on the mark's side count, the donor has to
  be skin all over, and a pixel is healed by as much as it is not background. A spot with
  no skin next to it to heal from is left alone.
* **Finding.** The search stopped 1.2 % of the face's width before the outline. A second
  pass covers it, for red spots only. The mask is a few pixels off, so skin and background
  are told apart by colour there. "Outline" is where the head meets the background: next to
  brows, hair, lips and glasses it is not one, and a fold to the neck or ear is not either.
* **Pale flecks** (a scale, the shine on a swollen spot) measure the same as finger nails, a
  nose ring and a glasses frame. One counts only on red skin beside an inflamed spot that
  was found. Any other is for "Tẩy vết".

On the user's photo: all three marks they pointed at. On 23 RAW portraits: four new false
finds, each about 7–14 px (a hair, a necklace, a frame). One photo had marks of this
kind, so how many are still missed is not known.

## "Hiện vùng da" with a "Cọ mask"

The red showed only where the sliders act. With an old "Cọ mask" on the photo, skin painted
in outside it stayed without colour, as if the brush did nothing. Skin outside the "Cọ mask"
is now shown in a paler red, and the panel says why, with a button that removes the
"Cọ mask" (one undo step).
