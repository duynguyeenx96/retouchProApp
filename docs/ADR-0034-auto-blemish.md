# ADR-0034 — "Mụn": finding blemishes automatically

Status: accepted — 2026-12-23. Scope: docs/PLAN.md Phase 5 **M3**.

## Decision

1. **Detector** (`BlemishDetector`, RPEngine, CPU, no model). The face is cut out
   of the full-size photo at 800 px wide at most. A mark is a round dark dot in
   the log of the **green** channel, where blood and pigment both absorb: the
   retoucher's black-and-white check layer. Five sizes, 0.35–1.4 % of the face
   width.
2. **A dot counts only when the skin is lighter all the way round it** (eight
   sectors). This is what rejects hairs, lashes, folds and collars. Its contrast
   must also be twice the grain around it.
3. **Searched area**: skin and nose masks, minus margins round eyes, brows, lips,
   hair and glasses, minus a disc round each nostril (FaceMesh 97/98, 326/327).
4. **Moles** are as dark in red as in green; a pimple nearly disappears in red.
   Moles are kept unless "Xoá cả nốt ruồi" is on.
5. **Stored per photo**: `perImage["blemishAuto"]` holds the marks with their
   contrast, the slider and the mole switch. Canvas, thumbnail and export heal
   the same list (`BlemishSpots.active`), and the slider is only a threshold, so
   a drag never searches again. It never enters a preset or a paste.
6. **"Tẩy vết" on a found mark keeps it** on the photo, also after searching
   again.
7. The search runs only when "Tìm mụn" is pressed, on the selected photos, and
   writes at the end. PLAN's `blemishAuto` flag was not added: nothing happens
   until the button is pressed, and `blemishHeal` still gates the healing.

## Measured

Eleven of the user's RAW portraits (not in the repo), one face each, 258–1248 px
wide. Marks were labelled by eye among the candidates of a looser detector.

| Slider | Contrast | Found | Not a labelled mark | Labelled marks found |
|---|---|---|---|---|
| 60 (default) | 0.13 | 41 | 2 | 33 of 36 |
| 70 | 0.10 | 50 | 3 | 38 of 42 |
| 100 | 0.05 | 68 | 18 | — |

* Counts include moles; doubtful candidates count neither way. At the default 26
  marks are healed and 15 moles are kept.
* **Optimistic**: the thresholds were tuned on the same photos, one person did the
  labelling, and a mark the looser detector also missed is not in the table.
* On one 33 MP photo, two marks healed: 344 pixels differ from the render without
  healing, none outside the two discs.
* Detection took 0.04–0.65 s per face on the Mac, decoding excluded, with other
  work running.

* Whole search, eleven 24–33 MP ARWs, optimised build, 16 GB Mac: 52.7 s one
  after another, **19.8 s three at a time** (peak 2.5 GB, 1.3 GB for one). Nearly
  all of it is decoding, so the app searches three photos at once, two on a Mac
  with less memory. A Debug build is several times slower.
* Decoding once and scaling down for the faces saved only about 20 % and moved the
  borderline marks, so each photo is still decoded at both sizes.
* Clicked through in the macOS app on 2026-12-23: search on four selected photos,
  slider, mole switch, "Tẩy vết" on a found mark, undo.

## Clusters and nostrils (2026-12-23, later)

Two more photos, with small clustered marks on the jaw and cheek.

* One of the eight sectors round a dot may now hold another small dark spot
  (sector average under 0.3 of the dot's contrast, contrast over 0.1 and over 2.5
  times the noise). On all thirteen photos this added seven real marks and two
  harmless ones on plain skin; the labelled score stays 38 of 42. Letting any one
  sector fail found 41 of 42, but also nose folds, hairs and a jumper.
* On a raised chin a nostril fell just outside its disc and was taken for a mole,
  so the mole switch would have healed it away. A large mole-like dot within 0.09
  of the face's width of a nostril is now dropped. Darkness cannot tell them
  apart: small moles in the set are as dark.
* Still missed: raised bumps with no colour of their own, and the most irregular
  patch of the cluster.

## Showing what was healed (2026-12-23, later)

The panel only said how many marks were found, so nobody could tell what had been
healed. While "Mụn" is open the healed marks are now red on "Trước" and thin red
rings on "Sau", which leaves the skin inside them visible. "Hiện chỗ đã xoá" turns
them off. They are drawn on the screen only and never reach an export.

## Not covered

* Inflamed acne, photos without a whole face and correcting the searched area:
  see ADR-0039.
* Large flat patches (melasma, redness) are not dots; that is "Mịn da".
* With a face in the photo, neck and shoulders are searched only where painted in
  by hand (ADR-0039).
* Not run on an iPhone.
