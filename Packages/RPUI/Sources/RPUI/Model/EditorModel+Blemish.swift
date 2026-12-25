import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// The arithmetic behind the "Tẩy vết" tool (docs/PLAN.md Phase 5 M2,
/// docs/ADR-0028), kept out of the view so it is testable without a window.
///
/// Units: spots and radii are fractions of the image's **long side**
/// (``BlemishSpot``); points on screen become that unit through the same
/// canvas → image-pixel mapping the mask brush and the face outlines use
/// (``ManualMaskBrushGeometry`` / ``FaceOverlayGeometry``).
public enum BlemishBrush {
    /// Default spot radius as a fraction of the face width — a typical pimple
    /// is 1/25…1/50 of a face across, and a spot should be a little larger
    /// than what it covers.
    public static let faceWidthFraction = 0.02
    /// Default when the photo has no face (neck, hand, background), as a
    /// fraction of the long side: 12 px on a 2048 px preview.
    public static let noFaceFraction = 0.006
    /// `[` / `]` step.
    public static let step = 1.25

    /// Default radius for a photo whose preview is `imageSize` with faces
    /// `faceWidths` wide (preview pixels). The widest face decides, the same
    /// rule the render nodes use for their blur radii.
    public static func defaultRadius(faceWidths: [CGFloat], imageSize: CGSize) -> Double {
        let longSide = Double(max(imageSize.width, imageSize.height))
        guard longSide > 0, let widest = faceWidths.max(), widest > 0 else {
            return noFaceFraction
        }
        return clamp(Double(widest) * faceWidthFraction / longSide)
    }

    public static func clamp(_ radius: Double) -> Double {
        guard radius.isFinite else { return noFaceFraction }
        return min(BlemishSpots.radiusRange.upperBound, max(BlemishSpots.radiusRange.lowerBound, radius))
    }

    /// The size slider, 0...100: each step is the same part of the size.
    static func size(of radius: Double) -> Double {
        let (low, high) = (BlemishSpots.radiusRange.lowerBound, BlemishSpots.radiusRange.upperBound)
        return 100 * log(clamp(radius) / low) / log(high / low)
    }

    static func radius(ofSize size: Double) -> Double {
        let (low, high) = (BlemishSpots.radiusRange.lowerBound, BlemishSpots.radiusRange.upperBound)
        return clamp(low * pow(high / low, size / 100))
    }

    /// `]` (grow) or `[` (shrink).
    public static func resized(_ radius: Double, larger: Bool) -> Double {
        clamp(larger ? radius * step : radius / step)
    }

    /// Which pane of the canvas a click at `viewPoint` hit, and the image pixel
    /// under it, or `nil` for a click on no picture (letterbox, the gap, off the
    /// image).
    ///
    /// In the Mac's Trước | Sau comparison **both panes count**: they show the
    /// same pixels of the same photograph in the same place, so a click on the
    /// untouched "Trước" side — where the blemish is still visible after it has
    /// been healed on the "Sau" side — means that same image point. That is
    /// what makes "click the mark you can still see on the left to put it back"
    /// work.
    public static func imagePoint(
        viewPoint: CGPoint, paneWidth: CGFloat, afterPaneOriginX: CGFloat,
        imageSize: CGSize, frame: CGRect
    ) -> CGPoint? {
        let originX: CGFloat
        if afterPaneOriginX > 0, viewPoint.x < afterPaneOriginX {
            // The "Trước" pane, or the gap to its right.
            guard viewPoint.x <= paneWidth else { return nil }
            originX = 0
        } else {
            originX = afterPaneOriginX
        }
        guard viewPoint.x - originX <= paneWidth,
            let point = ManualMaskBrushGeometry.maskPoint(
                viewPoint: viewPoint, paneOriginX: originX, imageSize: imageSize, frame: frame),
            point.x >= 0, point.y >= 0, point.x <= imageSize.width, point.y <= imageSize.height
        else { return nil }
        return point
    }

    /// Image pixels → the long-side fractions a ``BlemishSpot`` stores.
    public static func normalized(_ imagePoint: CGPoint, imageSize: CGSize) -> CGPoint? {
        let longSide = max(imageSize.width, imageSize.height)
        guard longSide > 0 else { return nil }
        return CGPoint(x: imagePoint.x / longSide, y: imagePoint.y / longSide)
    }
}

extension EditorModel {
    /// Everything healed on the open shot: "Tẩy vết" spots, oldest first, then
    /// what "Mụn" found.
    public var blemishSpots: [BlemishSpot] { BlemishSpots.active(activeEditState) }

    /// The default brush radius for the open shot (long-side fraction).
    public var defaultBlemishRadius: Double {
        BlemishBrush.defaultRadius(
            faceWidths: live?.faces.map(\.faceWidth) ?? [],
            imageSize: live?.sourceSize ?? .zero)
    }

    /// The brush of "Tóc con" covers a band of hairs, not a spot.
    static let hairBrushScale = 5.0

    /// The brush of "Tẩy vết" in long-side fractions.
    func retouchRadius(_ chrome: EditorChrome) -> Double {
        chrome.retouchMode == .hair
            ? chrome.hairRadius ?? BlemishBrush.clamp(Self.hairBrushScale * defaultBlemishRadius)
            : chrome.healRadius ?? defaultBlemishRadius
    }

    /// On an existing spot it removes that spot, anywhere else it adds one of
    /// `radius` there. A spot "Mụn" found is left on the photo from then on. `point`
    /// is in long-side fractions. The tool only takes dots away with it now: a click
    /// is a stroke (docs/ADR-0053).
    ///
    /// The spot list is part of the shot's edit document
    /// (`perImage.blemishSpots`), so this goes through exactly the path a face
    /// selection does: memory and GPU now, then ``commitEditState()``, which
    /// makes it one undo step and writes `edits/<id>.json` (docs/ADR-0025).
    /// It never reaches a preset or a "copy settings": both drop `perImage`.
    public func toggleBlemishSpot(at point: CGPoint, radius: Double) async {
        guard activeShot != nil,
            let state = BlemishSpots.toggling(at: point, radius: radius, in: activeEditState)
        else { return }
        replaceActiveEditState(state)
        await commitEditState()
    }
}
