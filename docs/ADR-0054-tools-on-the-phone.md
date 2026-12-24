# ADR-0054 — The Mac toolbar's tools on the iPhone

2026-12-24. Status: built, tested, and running on the user's iPhone; the gestures have not
been tried by hand yet.

"Tự động", "Cắt & xoay", "Tẩy vết", the white picker, undo and redo existed only in the
Mac's toolbar. The user asked for them on the phone.

## Where they are

* The bottom row: Màu, then Tự động, Cắt & xoay and Tẩy vết, then the groups.
* Cắt & xoay and Tẩy vết take the whole sheet, tabs included, until "Xong".
* Undo and redo are in the top bar. "Nhập" made room for them and is in "···" now; the
  library still has its own button.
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

Histogram and two panes (no room). Tạo khối, Đầu, Sửa da and developing from RAW data stay off
there until they are measured on a phone (ADR-0033, ADR-0045, ADR-0049).
