import CoreGraphics
import Foundation
import Metal
import OSLog
import RPCore

/// Thumbnails that show the photo's **colour** edits; every other request is
/// passed to `original` untouched.
///
/// Colour only, on purpose: after a preset or a paste over 300 photos, colour is
/// what a 256 px cell can show. The face groups need a face analysis per photo
/// (hundreds of ms) and move a pixel or two at this size. Callers therefore put
/// only the colour and look sections in the request, so a skin slider does not redraw the
/// grid.
public final class EditedThumbnailRenderer: PreviewRendering {
    public var appliesEditState: Bool { true }
    public var preferredPreviewPixelSize: Int { original.preferredPreviewPixelSize }

    private let original: any PreviewRendering
    private let colour: Colour?

    public init(
        original: any PreviewRendering = PassthroughPreviewRenderer(),
        context: MetalContext? = MetalContext.shared
    ) {
        self.original = original
        self.colour = context.map(Colour.init)
    }

    public func renderPreview(_ request: PreviewRequest) async throws -> PreviewImage {
        coloured(try await original.renderPreview(request), for: request)
    }

    func coloured(_ image: PreviewImage, for request: PreviewRequest) -> PreviewImage {
        guard request.maxPixelSize <= PassthroughPreviewRenderer.thumbnailPixelLimit,
            !request.editState.isDefault, RPEngineFeatureFlags.colorSliders, let colour
        else { return image }
        do {
            return PreviewImage(
                cgImage: try colour.render(image.cgImage, editState: request.editState),
                sourcePixelSize: image.sourcePixelSize)
        } catch {
            // The untouched picture still identifies the photo; a broken-image
            // icon would not.
            Logger(subsystem: "com.duynguyen.RetouchPro", category: "thumbnail").error(
                "colour failed for \(request.originalURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            return image
        }
    }

    /// One graph, one render at a time.
    private final class Colour: @unchecked Sendable {
        private let lock = NSLock()
        private let context: MetalContext
        /// Built on first use: the app sets the feature flags after launch.
        private var graph: RenderGraph?

        init(context: MetalContext) { self.context = context }

        func render(_ image: CGImage, editState: EditState) throws -> CGImage {
            lock.lock()
            defer { lock.unlock() }
            return try autoreleasepool {
                let graph = try self.graph
                    ?? RenderGraph(
                        context: context,
                        nodes: [
                            try ColorRenderNode(context: context),
                            try ColorRenderNode(context: context, layer: .look),
                        ])
                self.graph = graph
                let source = try ExportImageBuilder.makeTexture(
                    from: image, space: RenderQuality.preview.pixelSpace,
                    device: context.device, queue: context.commandQueue)
                let destination = try SpikeTextureIO.makeTexture(
                    width: source.width, height: source.height, device: context.device,
                    pixelFormat: .rgba16Float, usage: [.shaderRead, .shaderWrite, .renderTarget])
                _ = try graph.render(
                    source: source, destination: destination,
                    request: RenderRequest(editState: editState, faces: [], quality: .preview))
                return try ExportImageBuilder.makeCGImage(
                    from: destination, queue: context.commandQueue, bitsPerComponent: 8,
                    colorSpace: SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace)
            }
        }
    }
}
