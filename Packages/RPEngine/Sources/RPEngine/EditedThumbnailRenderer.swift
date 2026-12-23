import CoreGraphics
import Foundation
import Metal
import OSLog
import RPCore

/// Thumbnails that show the photo's **colour** edits, its lens correction and its crop; every other request is
/// passed to `original` untouched.
///
/// Colour only, on purpose: after a preset or a paste over 300 photos, colour is
/// what a 256 px cell can show. The face groups need a face analysis per photo
/// (hundreds of ms) and move a pixel or two at this size. Callers therefore put
/// only the colour, look and lens sections and the crop in the request, so a skin
/// slider does not redraw the grid.
public final class EditedThumbnailRenderer: PreviewRendering {
    public var appliesEditState: Bool { true }
    public var preferredPreviewPixelSize: Int { original.preferredPreviewPixelSize }

    private let original: any PreviewRendering
    private let colour: Colour?
    private let rawQueue = RAWQueue()

    public init(
        original: any PreviewRendering = PassthroughPreviewRenderer(),
        context: MetalContext? = MetalContext.shared
    ) {
        self.original = original
        self.colour = context.map(Colour.init)
    }

    public func renderPreview(_ request: PreviewRequest) async throws -> PreviewImage {
        let image = try await original.renderPreview(request)
        guard request.maxPixelSize <= PassthroughPreviewRenderer.thumbnailPixelLimit,
            RAWDevelopment(request.editState, url: request.originalURL) != nil
        else { return coloured(image, for: request) }
        return await rawQueue.run { self.coloured(image, for: request) }
    }

    /// One RAW development at a time (~0.2 s each). The callers wait without
    /// holding a thread, so a grid full of them cannot stall the rest of the app.
    private actor RAWQueue {
        func run(_ body: @Sendable () -> PreviewImage) -> PreviewImage { body() }
    }

    func coloured(_ image: PreviewImage, for request: PreviewRequest) -> PreviewImage {
        guard request.maxPixelSize <= PassthroughPreviewRenderer.thumbnailPixelLimit,
            !request.editState.isDefault, let colour
        else { return image }
        do {
            return PreviewImage(
                cgImage: try colour.render(
                    image.cgImage, editState: request.editState, url: request.originalURL),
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

        /// With the colour feature off a crop still shows.
        private func makeGraph() throws -> RenderGraph {
            guard RPEngineFeatureFlags.colorSliders else {
                return RenderGraph(context: context, nodes: [])
            }
            let made = RenderGraph(
                context: context,
                nodes: [
                    try LensRenderNode(context: context),
                    try ColorRenderNode(context: context),
                    try ColorRenderNode(context: context, layer: .look),
                    try DetailRenderNode(context: context),
                    try FinishRenderNode(context: context),
                ])
            graph = made
            return made
        }

        func render(_ image: CGImage, editState: EditState, url: URL) throws -> CGImage {
            try autoreleasepool {
                // ~0.2 s, so outside the lock.
                var editState = editState
                let source: any MTLTexture
                if let settings = RAWDevelopment(editState, url: url) {
                    source = try RAWDeveloper(
                        url: url, size: CGSize(width: image.width, height: image.height),
                        context: context
                    ).developed(settings)
                    editState = RAWDevelopment.remainder(of: editState)
                } else {
                    source = try ExportImageBuilder.makeTexture(
                        from: image, space: RenderQuality.preview.pixelSpace,
                        device: context.device, queue: context.commandQueue)
                }
                lock.lock()
                defer { lock.unlock() }
                let graph = try self.graph ?? makeGraph()
                let destination = try SpikeTextureIO.makeTexture(
                    width: source.width, height: source.height, device: context.device,
                    pixelFormat: .rgba16Float, usage: [.shaderRead, .shaderWrite, .renderTarget])
                var request = RenderRequest(editState: editState, faces: [], quality: .preview)
                request.lensProfile = LensProfileReader.profile(of: url)
                _ = try graph.render(source: source, destination: destination, request: request)
                let lens = LensSettings(editState).warp(
                    profile: request.lensProfile,
                    imageSize: CGSize(width: source.width, height: source.height))
                let picture =
                    CropPass.isNeeded(crop: editState.crop, lens: lens)
                    ? try CropPass.render(
                        destination, crop: editState.crop, lens: lens, context: context)
                    : destination
                return try ExportImageBuilder.makeCGImage(
                    from: picture, queue: context.commandQueue, bitsPerComponent: 8,
                    colorSpace: SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace)
            }
        }
    }
}
