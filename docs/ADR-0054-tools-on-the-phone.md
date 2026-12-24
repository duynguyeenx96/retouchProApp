# ADR-0054 — The Mac toolbar's tools on the iPhone

2026-12-24. Status: on the user's iPhone. The second layout below and the gestures have been
tested in code, not by hand.

"Tự động", "Cắt & xoay", "Tẩy vết", the white picker, undo and redo existed only in the
Mac's toolbar. The user asked for them on the phone.

## Where they are

The user tried the first version the same day and wanted the phone built for few steps, not
for detail like the Mac:

* The edited photo has the screen. A finger resting on it shows the original; there are no two
  panes. (They had appeared because the wide layout is up for a moment before the width is
  known, and switched them on.)
* The bottom row has Màu fixed at the left and Tự động fixed at the right. Between them scroll
  Preset, Mặt, Da, Tẩy vết, Cắt & xoay, Khớp màu and Cọ mask. A tap opens that sheet, a second
  tap or a pull on the grabber shuts it.
* No Ống kính, and no groups that cannot be used. "Tự động" still switches the lens profile on.
* Cắt & xoay and Tẩy vết take the whole sheet, row included, until "Xong".
* A swipe across a photo that is not zoomed in goes to the next or the previous one.
* The face chips and "Mọi khuôn mặt" are there from two faces on. The outlines only show: the
  face is where the finger goes to see the original. The "Nữ" pill did nothing and is gone.
* Undo and redo are in the top bar, "Nhập" is in "···", the zoom shows while zoomed in.
* The white picker is next to "As Shot", as on the Mac.

## Fingers

One finger is the tool's, two move and zoom the photo. `ToolTouch` holds the rules and knows
nothing of UIKit, so they are tested on the Mac; `ToolTouchSurface` only feeds it.

* Nothing is passed on until the finger has moved 6 pt or lifted, so the first finger of a
  pinch paints nothing.
* A second finger takes back a stroke shorter than 40 pt. A longer one was meant, and the side
  of a hand must not undo it.
* The mask and skin brushes go through the same surface. Before, they had no way to move a
  zoomed photo, and a pinch left a dab.

The crop handles are larger to the finger, and the photo keeps 24 pt round it while cropping:
a finger at the edge of the screen would swipe back.

## Instead of ⌥ and ⌘

Buttons in the sheet arm the next touch: "Chọn nguồn" (in Xoá "Bỏ một vết") is ⌥, "Chọn vết"
is ⌘. Good for one touch, or again after one that hit nothing. Choosing Sao chép arms "Chọn
nguồn" by itself, since nothing can be copied before that.

## Not on the phone

Histogram, two panes and Ống kính.
