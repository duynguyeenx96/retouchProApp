# ADR-0064: Black, grey or light

Date: 2026-12-26. Status: accepted. Changes ADR-0063, which knew black only.

## Context

The user asked how to switch between dark and light and found no settings at all. They
then asked why dark is not Lightroom's grey, since a grey surround helps to judge the
photo. It does: next to black a photo looks lighter than it is, next to white darker.

## Decision

- Settings, behind ⌘, and a gear in the project list on the Mac, behind the same gear on
  the iPhone. One choice in it, "Giao diện": Đen, Xám, Sáng, Theo máy (Đen or Sáng, with
  the system). Đen stays what the app starts with, as the user chose it in ADR-0063.
- Xám: `#555555` round the photo, `#2E2E2E` panels. Picked by eye to be of Lightroom's
  kind, not measured from it.
- Sáng: near-white panels, black text and controls, `#B4B4B4` round the photo.
- Every `RPTheme` colour carries its values itself, so views still name a colour and
  nothing else. Dark and light are told apart by the colour scheme; black and grey, both
  dark to the system, by `DarkSurfaces`, which the surfaces read.
- Captions over a photo and the histogram stay on a dark plate in every set.
- On the Mac the choice is set on `NSApplication`, on iOS as the preferred scheme.
  `UIUserInterfaceStyle` is no longer pinned; the launch screen names its own black.

## Consequences

- A new colour belongs in `RPTheme` with a light value. A literal `.white` or `.black`
  is right only on top of a photo.
- `AppAppearanceTests` holds text at 4.5:1 or more on every surface of every set.
- The Share Extension stays black.
