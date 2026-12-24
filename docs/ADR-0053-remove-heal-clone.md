# ADR-0053 — "Tẩy vết" has Lightroom's three kinds: Xoá, Vá, Sao chép

2026-12-24. Status: built and tested; not clicked through in the app yet.

The tool could only put down dots, and its bandage icon is the one Lightroom uses for
Heal. The user asked for Lightroom's Remove, Heal and Clone.

## What it does

* **Xoá**: click or paint, the app finds the source and blends it in.
* **Vá**: the same blending. The source starts where the app would take it, is shown, and
  can be dragged; ⌥-click picks it beforehand.
* **Sao chép**: the source as it is, for edges and straight lines.

The tool takes the panel slot, as the crop does: kind, size, soft edge, strength, "Tìm
nguồn khác", "Bỏ vết này". The sliders belong to the stroke that is picked, otherwise to the
next one. Q turns the tool on and off, ⌫ removes the picked stroke, `[` `]` size. A drag now
paints; the photo moves with the wheel, the trackpad, or the right button.

This is for marks, hairs and small things. It does not invent what was behind an object;
object removal stays out.

## How it is stored

`perImage["retouchStrokes"]`: kind, line, radius, way to the source, edge, strength, all in
fractions of the long side. Part of the photo's own document, so undo and the project file
have it, and presets and "copy settings" do not. The line is thinned to the points that
shape it. At most 128 strokes.

A click with Xoá is still a dot in `blemishSpots`, healed as before (ADR-0028). Old photos
look the same.

**The source is chosen once and stored.** The dots choose theirs at every render; a source
the user can see and drag cannot do that, and the canvas and the export must agree.

## How it is drawn

`RetouchRenderNode`, stage 160, after the dots. Strokes run in order, each on what the ones
before it left. Up to 512 samples lie evenly round the stroke at 1.15 radii. The filled-in
pixel is the source plus the differences at those samples, weighted by 1 / distance². Round
a dab that is exactly the dots' Poisson integral, so one rule serves every shape.

The search (`RetouchSource`) tries 24 directions at 5 to 7 distances, on the picture shrunk
until the brush is 8 px, with the dots' score: the light round the source is that round the
stroke, and nothing stands out inside it.

**Over an outline** (jaw against a wall) no shifted source fits. When the ring falls into two
colours, each in one piece and neither below a fifth of it, the source is taken from the near
side only and what is behind stays (`keepsOutline`, Xoá only; ADR-0052 has the rule for dots).

## Measured (M-series Mac)

* GPU against the Double reference: 79.8 dB for all three kinds.
* Search: about 10 ms. 20 strokes: 4 ms on the canvas, 17 ms at 24 MP, of which 2 ms is the
  copy. 128 strokes: 24 ms and 106 ms.
* Looked at on two photos: loose hairs over a forehead, and two red marks on a jaw line
  against a blue wall. Gone, with the grain and the outline intact.

A first version kept the source off every earlier stroke. With two hairs side by side it
went to the eyebrow for its source. Earlier strokes are repaired by then, so that rule is gone.
