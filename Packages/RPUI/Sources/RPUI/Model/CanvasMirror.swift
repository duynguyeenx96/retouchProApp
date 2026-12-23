import CoreGraphics
import Metal
import Observation
import RPCore

/// What the Mac editor's side panels need to know about the canvas: where it is
/// looking and what it last drew (docs/ADR-0041). ``CanvasView`` writes it, the
/// Navigator and the histogram read it.
@MainActor
@Observable
final class CanvasMirror {
    /// The part of the photo the canvas lays out, its crop or all of it while
    /// cropping. `nil` before a photo is decoded.
    var layout: CropFrame?
    /// The size of one pane, in points.
    var paneSize: CGSize = .zero

    #if os(macOS)
        let histogram = HistogramController()
    #endif

    /// Called after each graph run. Not observed: it asks one small `MTKView`
    /// to redraw, and no SwiftUI view has to be built again for that.
    @ObservationIgnored var onRender: (() -> Void)?

    func didRender(_ texture: any MTLTexture) {
        #if os(macOS)
            histogram.sample(texture)
        #endif
        onRender?()
    }
}
