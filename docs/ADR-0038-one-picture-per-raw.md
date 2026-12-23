# ADR-0038 — One picture per RAW file

2026-12-23. Corrects ADR-0033.

A DNG saved by Lightroom holds the RAW data and a finished JPEG with Lightroom's
edits, grain included. Asked for the image itself (`FromImageAlways`), ImageIO
still answers with that JPEG for some sizes and some orders of calls, and with the
RAW for others. The canvas got the JPEG, the sliders develop the RAW: the first
touch of the temperature changed tone, contrast and grain at once (23.5 / 255 on
average for a step of half a unit).

On macOS every RAW except Sony's is now developed by `CIRAWFilter` in
`ImageDecoder` too, with the settings `RAWDeveloper` has at 0. The same step now
changes 0.14 / 255. Sony files keep ImageIO: measured on 24 and 33 MP bodies, it
develops them at every size and agrees with `CIRAWFilter`.

- The photo opens as the RAW, without Lightroom's edits, as an ARW always has.
  Those edits stay in the file's XMP; the app does not read them from a DNG yet.
- Grid cells still use the embedded JPEG until the photo is edited, so a cell and
  the canvas can differ in colour.
- Opening a 20 MP DNG at canvas size: 0.4–0.5 s instead of 0.07 s.
- Canon, Nikon and Fuji files take the new way unmeasured: none were at hand.
