# ADR-0068: The skin sliders reach the whole body, and stop at clothes

Date: 2026-12-26. Status: accepted. Changes the default of ADR-0021 and ADR-0049.

## Context

Skin on the body was found for every photo, but used only once a switch in "Sửa da" was on.
The user opened "Hiện vùng da", saw a red face over a bare neck, and took it for a failure.
In the same photo a white sleeve held to the mouth was red too: the face model takes it for
skin (known since ADR-0050).

## Decision

- **On by default.** The switch is now "Chỉ làm da mặt" and is off. The document stores the
  exception (`mask.faceSkinOnly`). `bodySkinSync` of older documents is no longer read.
- **Clothes are cut out of the face.** The model of ADR-0050 also says where clothes are, with a
  cleaner edge than the face model has. Where it is sure, the skin of the face ends. This holds
  for the canvas and the export, also with "Chỉ làm da mặt".
- The masks "Quần áo" and "Da mặt" (ADR-0065) follow the same rule; before, the sleeve was
  missing from the clothes.
- An export looks for skin and clothes only when a skin slider or "Cọ da" is used.
- `ExportLedger.renderVersion` goes up: photos exported before are rendered again.

## Consequences

- **Photos already edited with skin sliders change**: their neck, shoulders and arms are now
  treated like the face.
- "Tìm mụn" still searches the face only (ADR-0039).

## Looked at

Nine photos, by eye. Neck, chest and arms are in, clothes and hair out, five people in one
photo included. The cut changes three of the nine: the sleeve is gone in one, and in one part
of an ear is lost. Fingers that show over a sleeve are missed, and so is one hand on
a skirt; "Thêm vùng da" adds them. Part of a pink sleeve lining, of the colour of the skin
beside it, is still taken for skin (as in ADR-0050); "Bớt vùng da" takes it out.
