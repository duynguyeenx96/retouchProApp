# ADR-0051 — "Tự động": one press, values measured from the photo

Status: accepted — 2026-12-24. Brings back a one-tap auto, removed on 2026-09-28
(PLAN §6.5), in another form and at the user's request.

## Why

The old one wrote a fixed recipe. With whole-frame dodge & burn in it photos went hazy
and yellow; without it hardly anything changed. The user now wants a wand as in iOS
Photos that does white balance, lens and retouch, and leaves the look and the face shape
to them; and asked whether the unevenness seen in frequency separation can set the amounts.

## Decisions

* **Every value is measured on the untouched photo and written to the ordinary
  sliders**: white balance, exposure, highlights, shadows, the lens profile when the file
  carries one, colour fringes (ADR-0057), marks ("Mụn"), and smooth, even tone, redness, shine and dark circles.
  Nothing is baked, so the user goes on from there. Pressing it twice gives the same.
* **Untouched:** face shape, presets, colour look, every other slider, and
  `autoDodgeBurn`, which works on the whole frame.
* **Skin amounts come from bands** (`SkinMeasurement`), as in frequency separation:
  bumps coarser than pores set "Mịn da", redness patches set "Đều màu da" and "Khử đỏ".
  Lengths are shares of the face, colours are logarithms. Spreads are taken in small
  windows and the calmer part of the face answers, as nostrils and stray hair are uneven
  on everyone. Clean skin gets 0; "Mịn da" stops at 32, because it takes pores with it.
* **Blush is not a flaw.** It has the colour of a red mark, only wider. Where wide red
  areas are found, "Khử đỏ" goes to 0 and "Đều màu da" to about a third.
* **Grain is not roughness.** On a grainy photo smoothing shows as a clean patch, so it
  fades out.
* **The skin limits the white balance.** Pink blossom looks like pink light, and balancing
  it turned faces green. The balance is shrunk until the skin is still skin.
  A face before a light blue wall went orange (temperature +73, tint +100), as only the
  green side was checked. Now the warm side is too, and skin sent far past it (red over
  blue above 1.3 as a logarithm; 23 balanced portraits end at 1.25) means the estimate is
  the wall, so it is dropped. Of 30 photos only that one changed. "Tự động" of the white
  balance (ADR-0029) drops it as well, and says the photo is worth a look.
* **Exposure goes 60 % of the way, 0.8 stops at most**: a dark face may be meant so.
* **One batch**: measured first, all written at the end. "Dừng" leaves every photo alone;
  undo is per photo or "Hoàn tác cả lượt". Without a clear face only light and lens are set,
  and the message says so.
* "Vùng sáng" is written **negative** to calm highlights, as in Lightroom (ADR-0052). A
  first version had the sign wrong for the slider of that time; a test now checks the
  picture.
* A button with a wand in the toolbar, ⌘U as in Lightroom.

## Measured

23 RAW portraits, before and after compared by eye at face size: pores, moles and
glitter stay, blush stays in the made-up faces, no face turns green. Clicked in the real app on
2026-12-24: one RAW at a time. Limits: the first
constants (smooth to 45, shine to 40) made skin flat and grey and were cut. In a warm,
moody interior the balance takes some of the warmth away. The lens profile lifts dark corners,
so a bright overcast sky gets whiter: in the worst photo near-white went from 3 % to 22 %
of the frame, and "Vùng sáng" cannot bring that back because it holds white in place. The constants come from these
photos, mostly young East Asian women; other skin has not been checked.
