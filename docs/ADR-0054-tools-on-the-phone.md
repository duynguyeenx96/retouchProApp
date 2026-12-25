# ADR-0054 — The Mac toolbar's tools on the iPhone

2026-12-24. Status: on the user's iPhone, and tried by the user. The gestures below marked
"checked" were run on it with touches sent into the app itself.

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
* No groups that cannot be used. Ống kính was left out at first and is in since ADR-0056:
  "Tự động" switches the lens profile on, and that has to be seen and undone.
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

## Sliders in a list that scrolls

The user found the list hard to scroll. A `DragGesture` has the touch before it can tell that
the finger goes up, so a flick that began on a slider moved nothing, and a tap to stop the
list set a value. The rows were also 71 pt high in a sheet of 250.

* `TouchPan` decides once, as the finger starts to move: sideways is the slider's, anything
  else scrolls. A finger anywhere on the row moves the thumb by as much as it moves itself. One
  tap changes nothing, a double tap resets.
* The rows are 52 pt high.
* The tone curve takes a finger within 24 pt of its line; beside it the list scrolls.

Checked: scrolling from a slider, dragging one by its label, both taps, the curve, holding the
photo, opening and shutting the sheet. The swipe to the next photo turned out never to have
worked: the first points of it ended the fit it asks for. Fixed.

## The canvas while the sheet moves

UIKit does not draw a view again when its size changes, it stretches the last picture, and
SwiftUI's update comes before the size. The canvas now asks for a redraw on every size and
cuts instead of stretching. The sheet no longer covers the last 14 pt of the photo.

## Instead of ⌥ and ⌘

Buttons in the sheet arm the next touch: "Chọn nguồn" (in Xoá "Bỏ một vết") is ⌥, "Chọn vết"
is ⌘. Good for one touch, or again after one that hit nothing. Choosing Sao chép arms "Chọn
nguồn" by itself, since nothing can be copied before that.

## Not on the phone

Histogram and two panes.

## Addendum 2026-12-25 — tapped through on the phone

With XCUITest on a throw-away project: tools, sheets, brushes, sliders, presets, marks, crop,
multi-select, export, stop. What it turned up, all fixed:

* Sliders written on one line ("Làm thẳng", the brush of "Tẩy vết") could not be dragged: only
  the two-line rows had `TouchPan`.
* A sheet opened where the last one had been scrolled to.
* The labels of the bottom row shrank under a sheet with two rows of tabs.
* The export sheet was cut off at the top and its sizes at the side. It takes the height of what
  it shows; the sizes read "4000px" under "Cạnh dài".
* The tick of a chosen photo lay over its RAW tag.
