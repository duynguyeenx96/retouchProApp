import CoreGraphics
import Testing

@testable import RPUI

@Suite("Canvas zoom / pan arithmetic")
struct CanvasViewportTests {
    static let view = CGSize(width: 800, height: 600)
    static let image = CGSize(width: 6000, height: 4000)

    @Test("Fit scales the long edge to the view and never magnifies past 100 %")
    func fitting() {
        #expect(
            CanvasViewport.fitZoom(imageSize: Self.image, in: Self.view)
                == min(800.0 / 6000, 600.0 / 4000))

        // A small image in a big window stays at 100 % rather than being blown up.
        let small = CGSize(width: 200, height: 100)
        #expect(CanvasViewport.fitZoom(imageSize: small, in: Self.view) == 1)

        // Degenerate inputs must not produce NaN.
        #expect(CanvasViewport.fitZoom(imageSize: .zero, in: Self.view) == 1)
        #expect(CanvasViewport.fitZoom(imageSize: Self.image, in: .zero) == 1)
    }

    @Test("Zooming keeps the image point under the anchor under the anchor")
    func zoomAnchorIsStable() {
        var viewport = CanvasViewport()
        viewport.fit(imageSize: Self.image, in: Self.view)

        let anchor = CGPoint(x: 620, y: 180)
        let before = imagePoint(under: anchor, viewport: viewport)
        viewport.setZoom(viewport.zoom * 3, anchor: anchor, viewSize: Self.view)
        let after = imagePoint(under: anchor, viewport: viewport)

        #expect(abs(before.x - after.x) < 0.001)
        #expect(abs(before.y - after.y) < 0.001)
    }

    /// The reason `zoomStep` can drop its `viewSize` parameter.
    @Test("Side by side, zooming over either pane keeps what is under the pointer")
    func zoomAnchorInEitherPane() {
        let pane = CGSize(width: 488, height: 626)
        let origin: CGFloat = 490
        for anchorInPane in [CGPoint(x: 250, y: 190), CGPoint(x: 40, y: 600)] {
            for canvasX in [anchorInPane.x, anchorInPane.x + origin] {
                var viewport = CanvasViewport(zoom: 0.2, isFittingToWindow: false)
                let anchor = CanvasViewport.paneAnchor(
                    CGPoint(x: canvasX, y: anchorInPane.y), afterPaneOriginX: origin)
                #expect(anchor == anchorInPane)
                viewport.zoom(by: 6, anchor: anchor, viewSize: pane)
                // The image point that was there at 20 % is still there.
                let now = (anchorInPane.x - pane.width / 2 - viewport.offset.width) / viewport.zoom
                #expect(abs(now - (anchorInPane.x - pane.width / 2) / 0.2) < 0.001)
            }
        }
        // One pane: nothing to fold.
        #expect(
            CanvasViewport.paneAnchor(CGPoint(x: 700, y: 1), afterPaneOriginX: 0).x == 700)
    }

    @Test("Centre-anchored step matches an explicit centre anchor")
    func centreAnchoredStepMatchesExplicitAnchor() {
        var stepped = CanvasViewport(zoom: 0.4, offset: CGSize(width: 37, height: -12))
        var anchored = stepped

        stepped.zoomStep(.in)
        anchored.setZoom(
            0.4 * 1.25,
            anchor: CGPoint(x: Self.view.width / 2, y: Self.view.height / 2),
            viewSize: Self.view)

        #expect(abs(stepped.zoom - anchored.zoom) < 1e-9)
        #expect(abs(stepped.offset.width - anchored.offset.width) < 1e-9)
        #expect(abs(stepped.offset.height - anchored.offset.height) < 1e-9)
    }

    @Test("Zoom is clamped to the 5 %…1600 % range")
    func zoomIsClamped() {
        var viewport = CanvasViewport(zoom: 1)
        for _ in 0..<200 { viewport.zoomStep(.in) }
        #expect(viewport.zoom == CanvasViewport.maxZoom)
        for _ in 0..<400 { viewport.zoomStep(.out) }
        #expect(viewport.zoom == CanvasViewport.minZoom)

        // A non-finite zoom is a bug upstream, not a request for 1600 %: it
        // resets to 100 % rather than propagating.
        #expect(CanvasViewport(zoom: CGFloat.nan).zoom == 1)
        #expect(CanvasViewport(zoom: CGFloat.infinity).zoom == 1)
    }

    @Test("Dragging a fitted photo leaves it fitted; a zoomed one moves up to its edge")
    func panKeepsFit() {
        var viewport = CanvasViewport()
        viewport.fit(imageSize: Self.image, in: Self.view)
        let fitted = viewport
        viewport.pan(by: CGSize(width: 9, height: -4), imageSize: Self.image, viewSize: Self.view)
        #expect(viewport == fitted)

        viewport.actualSize()
        viewport.pan(by: CGSize(width: 9, height: -4), imageSize: Self.image, viewSize: Self.view)
        #expect(viewport.offset == CGSize(width: 9, height: -4) && !viewport.isFittingToWindow)
        viewport.pan(by: CGSize(width: 1e6, height: 0), imageSize: Self.image, viewSize: Self.view)
        #expect(viewport.offset.width == CGFloat(6000 - 800) / 2)
    }

    @Test("A photo left smaller than it fits is fitted when it opens; a larger zoom is kept")
    func refitsWhenTooSmall() {
        let fit = CanvasViewport.fitZoom(imageSize: Self.image, in: Self.view)
        var small = CanvasViewport(zoom: fit / 2, isFittingToWindow: false)
        small.refitIfFollowingWindow(imageSize: Self.image, in: Self.view)
        #expect(small.zoom == fit && small.isFittingToWindow)
        var large = CanvasViewport(zoom: fit * 2, isFittingToWindow: false)
        large.refitIfFollowingWindow(imageSize: Self.image, in: Self.view)
        #expect(large.zoom == fit * 2 && !large.isFittingToWindow)
    }

    @Test("An image smaller than the view is pinned centred; a larger one cannot be dragged off")
    func clampingOffsets() {
        // Fitted: displayed size <= view on both axes, so any pan snaps back.
        var fitted = CanvasViewport()
        fitted.fit(imageSize: Self.image, in: Self.view)
        fitted.pan(by: CGSize(width: 500, height: 500))
        fitted.clampOffset(imageSize: Self.image, viewSize: Self.view)
        #expect(fitted.offset == .zero)

        // At 100 % the 6000 px image is much wider than the 800 pt view.
        var zoomed = CanvasViewport()
        zoomed.actualSize()
        zoomed.pan(by: CGSize(width: 100_000, height: 100_000))
        zoomed.clampOffset(imageSize: Self.image, viewSize: Self.view)
        #expect(zoomed.offset.width == CGFloat(6000 - 800) / 2)
        #expect(zoomed.offset.height == CGFloat(4000 - 600) / 2)

        let frame = zoomed.imageFrame(imageSize: Self.image, viewSize: Self.view)
        // The image's left/top edge has been dragged to the view's left/top edge
        // and no further: the view stays covered.
        #expect(abs(frame.minX) < 0.001)
        #expect(abs(frame.minY) < 0.001)
    }

    @Test("Fit follows the window until the user takes over")
    func fitFollowsWindowUntilUserActs() {
        var viewport = CanvasViewport()
        viewport.refitIfFollowingWindow(imageSize: Self.image, in: Self.view)
        #expect(viewport.isFittingToWindow)
        let fitted = viewport.zoom

        // A resize re-fits.
        viewport.refitIfFollowingWindow(
            imageSize: Self.image, in: CGSize(width: 1600, height: 1200))
        #expect(viewport.zoom > fitted)

        // An explicit zoom stops the following, and later resizes leave it alone.
        viewport.zoomStep(.in)
        #expect(!viewport.isFittingToWindow)
        let held = viewport.zoom
        viewport.refitIfFollowingWindow(imageSize: Self.image, in: Self.view)
        #expect(viewport.zoom == held)
    }

    @Test("The zoom readout is the true percentage of image pixels")
    func zoomReadout() {
        var viewport = CanvasViewport()
        viewport.actualSize()
        #expect(viewport.zoomPercentText == "100%")
        viewport.setZoom(0.375, anchor: .zero, viewSize: Self.view)
        #expect(viewport.zoomPercentText == "38%")
    }

    @Test("The image frame is centred plus the offset")
    func imageFrameGeometry() {
        var viewport = CanvasViewport(zoom: 0.1, offset: CGSize(width: 20, height: -10))
        let frame = viewport.imageFrame(imageSize: Self.image, viewSize: Self.view)
        #expect(frame.size == CGSize(width: 600, height: 400))
        #expect(frame.midX == CGFloat(800) / 2 + 20)
        #expect(frame.midY == CGFloat(600) / 2 - 10)

        viewport.pan(by: CGSize(width: CGFloat.nan, height: 5))
        #expect(viewport.offset == CGSize(width: 20, height: -10))
    }

    /// Image-space coordinates of the point currently drawn at `anchor`.
    @Test("The Navigator's frame is what the pane shows, and pressing there moves it there")
    func navigator() {
        let image = CGSize(width: 2000, height: 1000)
        let pane = CGSize(width: 500, height: 500)
        var viewport = CanvasViewport()
        viewport.fit(imageSize: image, in: pane)
        #expect(
            viewport.visibleFraction(imageSize: image, viewSize: pane)
                == CGRect(x: 0, y: 0, width: 1, height: 1))

        viewport.actualSize()
        viewport.centre(on: CGPoint(x: 0.6, y: 0.5), imageSize: image, viewSize: pane)
        let seen = viewport.visibleFraction(imageSize: image, viewSize: pane)
        #expect(abs(seen.midX - 0.6) < 1e-9 && abs(seen.midY - 0.5) < 1e-9)
        #expect(abs(seen.width - 0.25) < 1e-9 && abs(seen.height - 0.5) < 1e-9)
        #expect(!viewport.isFittingToWindow)

        // A corner cannot be in the middle: the frame stops at the edge.
        viewport.centre(on: CGPoint(x: 1, y: 0), imageSize: image, viewSize: pane)
        let corner = viewport.visibleFraction(imageSize: image, viewSize: pane)
        #expect(abs(corner.maxX - 1) < 1e-9 && abs(corner.minY) < 1e-9)
    }

    private func imagePoint(under anchor: CGPoint, viewport: CanvasViewport) -> CGPoint {
        let centre = CGPoint(
            x: Self.view.width / 2 + viewport.offset.width,
            y: Self.view.height / 2 + viewport.offset.height
        )
        return CGPoint(
            x: (anchor.x - centre.x) / viewport.zoom,
            y: (anchor.y - centre.y) / viewport.zoom
        )
    }
}

@Suite("Editor layout rule")
struct EditorLayoutTests {
    @Test("Three panes only when the canvas would still be usable")
    func layoutThreshold() {
        #expect(EditorLayout.forWidth(1440) == .threePane)
        #expect(EditorLayout.forWidth(EditorLayout.threePaneMinimumWidth) == .threePane)
        #expect(EditorLayout.forWidth(EditorLayout.threePaneMinimumWidth - 1) == .compact)
        #expect(EditorLayout.forWidth(390) == .compact)
    }

    @Test("The threshold leaves the canvas wider than the two side panels")
    func thresholdIsConsistentWithMetrics() {
        let sides = EditorMetrics.sidePanelsWidth
        #expect(EditorLayout.threePaneMinimumWidth - sides >= 320)
        let left = RPTheme.Metrics.macLeftPanelWidth + RPTheme.Metrics.macPanelHandleWidth
        #expect(EditorLayout.leftPanelMinimumWidth - sides - left >= 500)
    }
}
