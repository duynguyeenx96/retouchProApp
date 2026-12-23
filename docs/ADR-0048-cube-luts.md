# ADR-0048 — Presets from `.cube` files

Status: accepted — 2026-12-24

## Why

Looks are also traded as `.cube` files. Of the preset files this was planned with,
none of the `.xmp` ones carries a table (`crs:RGBTable`), while there were twenty
`.cube` files next to them.

## Decision

* The preset import takes `.cube` as well as `.xmp`, single files and folders, with the
  same rules for names already taken, for skipped files and for removing.
* A LUT is a preset like any other: a colour section with one value, `lut`, the name of
  the table. So the strength slider, the eye, batch, undo and saving a new preset from
  the photo work without knowing about it.
* **The table's name is its content** (SHA-256, 128 bits of it). It is kept as a
  compact file in `luts/` of the preset library, and copied into `luts/` of a project
  the moment one of its photos uses it: a project opens on another Mac, and removing
  the preset does not change photos already edited.
* It is applied after the preset's own sliders and before texture, healing and skin
  (`RenderStage.table`), to gamma-encoded sRGB, by tetrahedra, so greys stay on the
  table's grey line. Colours outside the table's domain are taken at its edge.
* A table that cannot be found leaves the photo as it is.
* A preset saved from a photo keeps the table and the strength it was seen with. Its
  sliders come before the table, which is how the picture was made.

## Measured

All twenty files are read: 16³, 33³ and 65³. Up to 75 ms each (65³), 1–10 ms for the
others (Release, M1 Pro). The shader and `ColorTable.color(for:)` differ by less than
2·10⁻⁴ on random tables.

## Not done

* LUTs made for log footage (S-Log3, Apple Log, D-Log) are applied as they are. On a
  finished photo they come out far too contrasty; the app cannot tell them apart.
* `crs:RGBTable` in `.xmp`, 1D LUTs (refused by name), `.look`, `.3dl`.
