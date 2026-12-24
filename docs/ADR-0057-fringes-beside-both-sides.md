# ADR-0057 — A fringe is what neither side of an edge has; "Tự động" takes it out

Status: accepted — 2026-12-24. Replaces the defringe of ADR-0043, adds to ADR-0051.

## Why

The user asked "Tự động" to take out purple and green fringes. The sliders were not fit for it.
At 100, on 13 RAW photos:

* the purple on the edge of brown hair before a white shirt stayed. It is not a purple colour,
  only 0.05 more red and blue than hair and shirt mixed;
* red tassels got black patches, pink petals and velvet grey ones, leaves went grey. Anything
  with more red and blue than green counted as purple, and what was found was made grey.

## Decisions

* **Compared with the mix of both sides.** Between bright and dark a pixel should lie between
  the two colours, as far along as its brightness. What it has of red *and* blue beyond that
  is purple fringe, what it lacks of both is green.
* **Only that much is taken off**, at the same luma. Hair stays brown up to its edge.
* **Left alone:** a red cord (red without blue); an edge whose bright side is itself pink or
  green; anything brighter than the bright side; for green, anything darker than both sides.
* Read 7 and 14 pixels away in a 24 MP photo, as fringes were up to 14 wide.
* **`LensFringes` counts them on the canvas-size photo**, with the lens profile on, using the
  slider's own function. It counts in tiles of 32 pixels and skips tiles where the colour is
  also a thing's own, as in leaves and blossom.
* **"Tự động"** sets the slider from 0 at 4 ten-thousandths of the frame to 80 at 8.

## Measured

* Purple: 8.0 and 10.2 in the two photos with a fringe to be seen (sliders 79 and 80),
  under 4 in the other 11 (0).
* Green: under 3 in all 13, so 0. **None of them has a clear green fringe;** that side has only
  been checked on made-up pictures.
* Compared by eye at full size on those photos: hair, tassels, flowers, leaves and knitwear
  keep their colours. In the user's photo 0.2 % of the pixels change by more than 4 of 255.
* M-series Mac: 4.8 ms at canvas size (1.4 with the profile alone), 42 ms at 24 MP. Counting
  takes 45 ms.
* iPhone 16 Pro: redraw while dragging with the profile and "Viền tím" on 3.1 ms (p50), counting
  36–69 ms. It counts 7.6 and 11.4 in the same two photos.

## Limits

* A photo already edited with these sliders looks a little different now.
* A thin thing that is really purple, before white, still loses colour.
