# ADR-0053 — "Tẩy vết" has Lightroom's three kinds: Xoá, Vá, Sao chép

2026-12-24. Status: built, tested and clicked through in the app, "The hand" included.

The tool could only put down dots, and its bandage icon is the one Lightroom uses for
Heal. The user asked for Lightroom's Remove, Heal and Clone.

## What it does

* **Xoá**: click or paint, the app finds the source and blends it in.
* **Vá**: the same blending from a place picked with ⌥-click, or without one from where the
  app would take it, shown and ready to be dragged.
* **Sao chép**: the source as it is, for edges and straight lines. It needs ⌥-click first.

The tool takes the panel slot, as the crop does: kind, size, soft edge, strength, "Tìm
nguồn khác", "Bỏ vết này". The sliders belong to the stroke that is picked, otherwise to the
next one (see "The hand"). Q turns the tool on and off, ⌫ removes the picked stroke, `[` `]` size. A drag now
paints; the photo moves with the wheel, the trackpad, or the right button.

This is for marks, hairs and small things. It does not invent what was behind an object;
object removal stays out.

## How it is stored

`perImage["retouchStrokes"]`: kind, line, radius, way to the source, edge, strength, all in
fractions of the long side. Part of the photo's own document, so undo and the project file
have it, and presets and "copy settings" do not. The line is thinned to the points that
shape it. At most 256 strokes (it was 128 while clicks were dots; more than 128 is not measured).

A click is a stroke of one point. Dots of older versions stay in `blemishSpots` and are
healed as before (ADR-0028), so old photos look the same; ⌥-click takes one away.

## The hand

The first version gave a click two meanings: a mark, or, on something painted before, taking
it away or picking it. In the history of a real photo at least seven marks went away under
clicks meant for the skin beside them, and two strokes of Sao chép turned into Xoá because
the kind buttons changed the stroke just painted. So:

* **A plain press always paints**, on top of earlier strokes and on their sources too.
* **⌘-click picks** a stroke. Only then do kind, size, edge and strength belong to it, and its
  source can be dragged. After painting they are the next stroke's; "Tìm nguồn khác", "Bỏ vết
  này" and ⌫ work on the last one.
* **⌥-click**: with Xoá it takes away what is under the pointer, also what "Mụn" found; with
  Vá and Sao chép it picks the source. The stroke then shows on the photo while it is painted.
* The source of Sao chép runs along with the brush from one stroke to the next until ⌥ picks
  another; each stroke of Vá starts at the picked place. Photoshop's defaults.

**Nothing is drawn over what is finished** (2026-12-26). Every stroke used to keep its outline
while the tool was on, which hid the very place the user wanted to judge, most of all after
"Tóc con". Now the outlines show while ⌘ is held, or ⌥ with Xoá and Tóc con, or the phone's
buttons for the same are on, and round a stroke that was picked. After Vá only the ring of the
source stays, since it can be dragged.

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

**Over an outline** (jaw against a wall) the ring falls into two colours, each in one piece and
neither below a fifth of it.

* First another stretch of the same outline is looked for: every place within 12 radii, two
  pixels apart on the shrunk picture, then the best eight to the pixel. It has to match all
  round, run near the straight line between the two places where the outline leaves the
  stroke, and change at most a fifth of what the stroke covers. This also takes away what
  sticks out, such as a swollen spot on the jaw.
* With Xoá, a brush too thin to cover that grows, up to 2.6 times and 1.25 % of the long side.
* Without such a place the source is of the near side only and what is behind stays
  (`keepsOutline`, Xoá only; ADR-0052 has the rule for dots).

## Measured (M-series Mac)

* GPU against the Double reference: 79.8 dB for all three kinds.
* Search: about 10 ms. 20 strokes: 4 ms on the canvas, 17 ms at 24 MP, of which 2 ms is the
  copy. 128 strokes: 24 ms and 106 ms.
* Looked at on two photos: loose hairs over a forehead, and two red marks on a jaw line
  against a blue wall. Gone, with the grain and the outline intact.

* Outline: a swollen spot on a jaw, with the five strokes the user had tried and three more:
  gone in all eight. 70 dabs at random on outlines of five other photos (hair, sleeves,
  skin): about four left a small notch, on sharply folded cloth. 1 to 20 ms a stroke.

A first version kept the source off every earlier stroke. With two hairs side by side it
went to the eyebrow for its source. Earlier strokes are repaired by then, so that rule is gone.
