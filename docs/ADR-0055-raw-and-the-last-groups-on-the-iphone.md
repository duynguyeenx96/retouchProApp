# ADR-0055 — RAW development, "Đầu", "Tạo khối" and "Sửa da" on the iPhone

2026-12-24. Status: on. Follows ADR-0033, 0045 and 0049, which left them off for want of an
iPhone number.

## Before

iOS answers every request for a RAW file's picture with the camera's small JPEG and reports
its size as the file's. The canvas showed that JPEG, and a 24 MP photo was **exported** at
1080×1616.

## Decision

* All four are on. `ImageDecoder` develops RAW files itself on iOS, so canvas, thumbnails
  larger than the embedded picture, and export show the same development as on the Mac.
* RAW only on iPhones with 8 GB or more (`AppEngineSetup.hasMemoryForRAW`). Others were not
  measured and keep the camera's JPEG, size included.
* The kept `CIContext` may hold 1024 MB on iOS. Without that a 33 MP mosaic (262 MB) does not
  fit and is read again on every change.

## Measured (iPhone 16 Pro, Release, `App/DeviceBench.swift`)

`Research/bench/p6-iphone-raw-head-contour-body.json`. Redraw at preview size, p50 ms:

| dragging | 24 MP ARW | 33 MP ARW | 20 MP DNG |
|---|---|---|---|
| nothing set | 1.3 | 1.2 | 1.4 |
| Tạo khối | 2.0 | 2.0 | 2.1 |
| Đầu | 2.2 | 2.2 | 2.3 |
| Da with Sửa da | 9.3 | 12.6 | 17.1 |
| exposure and white balance in the RAW | 5.1 | 5.9 (158 before the limit) | 32.9 |
| all at once | 20.4 | 25.0 | 45.7 |

* Opening a photo: about 200 ms of analysis instead of 60, once.
* Export at full size: 0.6–0.8 s. Memory peaks at 2.3 GB for 33 MP; iOS gives the app 3.4.
* The same photo and the same exposure and temperature exported on the Mac: 0.03–0.17 / 255
  apart on average, at most 0.7 in any of 32 × 32 areas.

## Limits

* iOS fetches a profile for each camera model from Apple, on Wi-Fi only, and waits 5 s for it
  the first time that model is opened in a launch. Seen on mobile data, where it never
  arrives; the colours above were the same without it. Not yet seen with the profile there.
* That wait holds up everything that touches the file, ImageIO's thumbnails too: 10.4 s for the
  first photo of a launch, measured the same day. Three things make it bearable:
  * library thumbnails and a stand-in for the photo being opened are the JPEG the camera put in
    the file, read by our own code (`CameraJPEG`): 25 ms. Sony's place for it only; other files
    still wait;
  * the stand-in shows after 0.4 s, with a line saying what it is;
  * opening a project opens one RAW file of each camera model (four at most) in the background.
* An export frees the graph's textures before it crops and reads back, and lets the graph write
  over the source. 33 MP with everything on: peak 2.67 GB instead of 2.94, and 0.7 GB left
  instead of 0.44.
* Files over 33 MP were not tried; memory grows with the size.
* One portrait was looked at with everything at 60. How strong the sliders should be is still
  for a retoucher to say.

## Addendum 2026-12-25 — exports of untouched photos

The numbers above are for photos with a colour correction or a lens profile, which were
developed straight into a texture. One with neither was decoded to a picture, and copying that
to the GPU took most of the export: 5.6 s at 24 MP, 7.7 and 11.1 s at 33 MP, unedited photos on
an iPhone 16 Pro. Where the app develops the file itself, the export now always develops into a
texture.

| photo | before | after |
|---|---|---|
| 24 MP, untouched | 6.0 s | 0.5 s |
| 33 MP, untouched | 8.1 s and 11.5 s | 0.6 s and 0.8 s |
| 24 MP with edits and a profile | 0.75 s | 0.8 s |

The old and new JPEG of two of these are 0.02 / 255 apart on average, 8 at most. The wait of 5 s
for a camera's profile, once a launch and only without Wi-Fi, is still there.

A phone that is hot (`thermalState` serious) pauses the batch between photos and says so. It
happened during these tests, and went on by itself after a minute.
