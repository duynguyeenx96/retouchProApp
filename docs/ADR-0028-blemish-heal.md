# ADR-0028 — "Tẩy vết": spot-healing node and the manual heal tool

Status: accepted — 2026-09-30.
Scope: docs/PLAN.md Phase 5 **M1** (`BlemishHealRenderNode`, `RenderStage.blemish`)
and **M2** (the macOS toolbar tool "Tẩy vết"). M3 (automatic acne detection) is
not part of this decision.

## Context

Phase 5 was rewritten on 2026-09-30 to "xoá mụn tự động + tẩy vết bằng tay". All
three steps share one heal kernel. The plan fixed the approach — no ML model,
a classical healing brush — and the bar: a `Double` reference, golden ≥ 45 dB,
identity on an empty list, pixels outside the spots bit-exact (the ADR-0011
pattern). LaMa (~200 MB) is explicitly out until a large spot heals badly.

## Decision

### 1. A spot is `(x, y, r)` in fractions of the long side, in `perImage`

`BlemishSpot` stores centre and radius as fractions of the image's long side,
top-left origin, y down — `ManualMaskStroke`'s unit (ADR-0025). The same list
renders at the 2048 px preview and the full-size export with nothing
size-dependent stored.

The list lives in `EditState.perImage["blemishSpots"]` as
`[{"x":…, "y":…, "r":…}]`, read and written only through `RPEngine.BlemishSpots`
(the `FaceSelection` pattern: RPCore fixes the bucket, the engine owns the
meaning). Consequences, all inherited rather than built:

* **Never in a preset or a paste** — `Preset(from:)` drops `perImage`,
  `EditState.applying` never touches it (tested: `BlemishToolTests.notInPresets`,
  `BlemishHealRenderNodeTests.storage`).
* **Undo/redo and persistence** — a click goes through
  `EditorModel.commitEditState()`, so it is one step of the shot's persisted
  history and is written to `edits/<id>.json` (ADR-0025). No new file, no new
  history entry kind.
* A malformed entry is skipped, not fatal; the list is capped at 256 spots
  (the composite is linear in the count).

`RPCore/EditState.swift` was **not** edited: `PerImageState` is an open JSON bag
precisely so image-bound data can arrive without a schema change.

### 2. The node: `RenderStage.blemish = 150`

After Color (the donor is chosen on the graded picture the user sees), before
Skin (smoothing runs on skin that is already clean), before Warp (spot
coordinates are original-image coordinates, which is what the canvas maps a
click to). Registered in `RenderGraph.standard` behind its own flag
`RPEngineFeatureFlags.blemishHeal`; `isActive` is "the list is non-empty", so
an untouched document never pays for it and renders bit-identically.

### 3. The maths (two Metal passes, `BlemishShaders.metal`)

For a spot of radius `r` pixels (≥ 1.5):

1. **Ring**: 32 samples around the centre, each the mean of 9 bilinear taps
   (radii 1.05/1.15/1.25 r × three angles one third of a step apart) — a
   low-frequency description of the boundary.
2. **Donor**: 16 candidates, 8 directions × {2.25 r, 3 r}, offset rounded to
   whole pixels. Score = mean squared ring difference (same light) + mean squared
   departure of 9 interior samples from the candidate's own membrane (is the
   donor itself a blemish?) + 1e6 if its 1.25 r disk leaves the frame or reaches
   another spot. Lowest wins, earliest index on a tie.
3. **Heal**: `healed(p) = S(p + offset) + membrane(p − c; ring_target − ring_donor)`,
   the membrane being the discrete Poisson integral over R = 1.15 r, normalised
   by its weights (exact on a constant ring). Low frequency from the target's
   boundary, high frequency (texture) from the donor — the plan's split in one
   line, and exactly a classical healing brush.
4. **Feather**: weight 1 to 0.6 r, smoothstep to 0 at r. Spots apply in list
   order over a running value, each from the untouched source. Outside every
   disk the source is written unchanged.

Pass 1 (`rp_blemish_choose`) is one thread per spot and writes
`(offset, candidate, score)` + 32 ring differences to a buffer; pass 2
(`rp_blemish_composite`) is per pixel. Direction vectors are a Float table
computed on the CPU in Double — the shader never calls `cos`/`sin`, so
fast-math trig cannot make it disagree with the reference. Bilinear taps are
done by hand with `read`, not a sampler (hardware filter weights are quantised).

### 4. The tool (M2, macOS)

`EditorChrome.MacTool.heal` is no longer `isPlanned` (`.brush` still is).
With it selected, on the canvas:

* **click** (press + release without moving > 3 pt) → add a spot there, or remove
  the spot under the pointer (the most recent one wins where two overlap);
* **drag** still pans, scroll/⌥scroll still pan/zoom — no tool switch needed to
  move around a 100 % view;
* **`[` / `]`** shrink / grow the radius ×1.25, clamped to 0.1 %…10 % of the long
  side; the size is chrome (`EditorChrome.healRadius`), not document;
* the default radius is 2 % of the widest detected face's width, or 0.6 % of the
  long side when there is no face (works on neck, hands, background);
* the pointer is a crosshair with a circle of the brush's real footprint;
  existing spots are drawn as faint dashed circles (on both panes); a pill at the
  top, under the Trước/Sau badges, states the diameter and the keys.

Mapping: canvas point → image pixel through the same `CanvasViewport.imageFrame`
+ `ManualMaskBrushGeometry` the mask brush and face outlines use, so zoom and pan
are handled once. In the **Trước | Sau** comparison, a click on **either** pane
means the same image point — both panes show the same pixels in the same place,
and the "Trước" side is where a healed mark is still visible, which is what
makes "click it on the left to bring it back" work. Split mode shares one frame.
The full-frame original peek disables the tool.

The tool and the mask brush ("Cọ mask") are mutually exclusive: arming either
disarms the other; leaving the editor tab resets the tool to pan.

## Measurements

`Research/bench/p5-blemish-heal-macos.json` (macOS host, Apple M-series GPU —
**not** an iPhone number):

| | |
|---|---|
| golden PSNR inside the spots vs `Double` reference | **154.1 dB** (bar 45), max abs diff 6e-8 |
| donor choice GPU vs reference | identical (both spots) |
| pixels changed outside every disk | **0** |
| empty list | graph passthrough, bit-exact |
| synthetic blob, luma contrast core − annulus | −0.195 → **−0.0004** |
| redness (R−G) contrast | +0.102 → **+0.0003** |
| high-pass std in the healed core vs blob-free skin | 0.0126 vs 0.0124 (texture kept) |
| 20 spots, 2048 × 1365 | 2.9 ms GPU |
| 20 spots, 6000 × 4000 | 9.0 ms GPU |

## Clicked on the Mac Debug build (2026-09-30)

Project "Shoot 2026-09-07", `DSC05122.ARW` (a6300), 100 % preview, Trước | Sau:
three clicks on facial skin (forehead, cheek, chin — the 2048 px preview shows
no strong blemish, so these prove wiring, not quality), `]` ×6 then one click on
a white shirt button (off-face, Ø 35 px): the button disappears on "Sau" into
the black fabric, "Trước" unchanged. Undo removed the last spot, redo put it
back, a click on the button on the **Trước** pane removed it again; the JSON on
disk tracked each step (4 → 3 → 4 → 3 spots). Quit + relaunch + reopen: the 3
spots, the zoom and "Hoàn tác" were all restored. First pass had the hint pill
at the bottom over the "Mặt 1" chip — moved to the top. The user's project was
restored from a backup afterwards.

## Known limits

* **Warp interaction.** Spots are original-image coordinates and are healed
  before the warp. With "Mặt"/"Đầu" reshape active, the "Sau" pane shows warped
  pixels, so a click there lands a few pixels off where the warp moved things.
  Correct fix: invert the warp for the click (or map through the mesh); not done.
* **Large spots** (≫ pore scale) rely on one donor patch; a spot on an edge
  (eyelid, lip line, hairline) can pull a mismatched structure. That is the case
  LaMa was deferred for.
* **Donor choice across resolutions** is recomputed per render size, so the
  preview and the export may pick different (equally scored) donors for the
  same spot. Both are valid heals; they are not guaranteed pixel-identical.
* The phone editor has no toolbar tool yet; M2 is macOS-only.
