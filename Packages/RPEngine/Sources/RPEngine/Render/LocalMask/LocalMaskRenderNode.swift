import CoreGraphics
import Foundation
import Metal
import RPCore

/// One mask, ready to be drawn (docs/ADR-0065).
public struct LocalMaskLayer: Sendable {
    public var id: LocalMask.ID
    /// Where it works before it is inverted. `nil` when the photo has nothing of the kind.
    public var coverage: RenderMask?
    /// What was painted onto it by hand.
    public var brush: SkinRegionCoverage?
    public var isInverted: Bool
    public var amount: Double
    public var values: EditSection
    /// Drawn in red over the picture, instead of applied.
    public var isTint: Bool

    public init(
        _ mask: LocalMask, coverage: RenderMask?, brush: SkinRegionCoverage? = nil,
        isTint: Bool = false
    ) {
        id = mask.id
        self.coverage = coverage
        self.brush = brush
        isInverted = mask.isInverted
        amount = mask.amount
        values = mask.values
        self.isTint = isTint
    }

    /// Without anyone or anything to work on, an inverted mask must not take the whole photo.
    var isEmpty: Bool { coverage == nil && brush == nil }

    /// What a photo's masks come to, in order. `tinted` is drawn last, in red.
    public static func layers(
        for state: EditState, tinted: LocalMask.ID? = nil,
        coverage: (LocalMask) -> RenderMask?, brush: (LocalMask.ID) throws -> SkinRegionCoverage?
    ) rethrows -> [LocalMaskLayer] {
        let masks = state.localMasks
        var layers = try masks.filter { !$0.isNeutral }.map {
            LocalMaskLayer($0, coverage: coverage($0), brush: try brush($0.id))
        }
        if let tinted, let mask = masks.first(where: { $0.id == tinted }) {
            layers.append(
                LocalMaskLayer(
                    mask, coverage: coverage(mask), brush: try brush(mask.id), isTint: true))
        }
        return layers.filter { !$0.isEmpty }
    }
}

/// Light and colour for parts of the photo. Each mask is the same maths as the "Màu" panel
/// over the whole frame, laid in through the mask, on top of the masks before it.
public final class LocalMaskRenderNode: RenderNode, @unchecked Sendable {
    public let name = "localMask"
    public let stage = RenderStage.localMask

    private let context: MetalContext
    private let colour: ColorRenderNode
    private let detail: DetailRenderNode
    private let lock = NSLock()
    private var scratch: [Int: any MTLTexture] = [:]
    private var uploaded: [LocalMask.ID: (mask: RenderMask, texture: any MTLTexture)] = [:]

    struct Params {
        var rowX: SIMD4<Float>
        var rowY: SIMD4<Float>
        var size: SIMD2<UInt32>
        var amount: Float
        var inverted: UInt32
        var hasCoverage: UInt32
        var hasBrush: UInt32
        var tints: UInt32
    }

    public init(context: MetalContext) throws {
        self.context = context
        colour = try ColorRenderNode(context: context, layer: .look)
        detail = try DetailRenderNode(context: context)
        try prewarm()
    }

    public func prewarm() throws { _ = try context.computePipeline("rp_local_mask") }

    public func isActive(for request: RenderRequest) -> Bool { !request.localMasks.isEmpty }

    public func releaseIntermediates() {
        lock.withLock {
            scratch = [:]
            uploaded = [:]
        }
        colour.releaseIntermediates()
        detail.releaseIntermediates()
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let layers = request.localMasks
        guard !layers.isEmpty else {
            return try RenderGraph.encodeCopy(
                into: commandBuffer, context: context, source: source, destination: destination)
        }
        forget(allBut: Set(layers.map(\.id)))
        var input = source
        for (index, layer) in layers.enumerated() {
            // Every other step lands in `destination`, and so does the last.
            let output =
                (layers.count - 1 - index).isMultiple(of: 2)
                ? destination : try texture(0, like: destination)
            let adjusted =
                layer.isTint
                ? input : try adjust(input, layer, request, into: commandBuffer, like: destination)
            try blend(input, adjusted, layer, into: commandBuffer, destination: output)
            input = output
        }
    }

    private func adjust(
        _ input: any MTLTexture, _ layer: LocalMaskLayer, _ request: RenderRequest,
        into commandBuffer: any MTLCommandBuffer, like template: any MTLTexture
    ) throws -> any MTLTexture {
        let sliders = ColorSliders(layer.values)
        let effects = EffectSliders(layer.values)
        var current = input
        if !sliders.isIdentity {
            let output = try texture(1, like: template)
            try colour.encode(
                sliders, developsExposure: true, into: commandBuffer, source: current,
                destination: output, request: request)
            current = output
        }
        if effects.changesDetail {
            let output = try texture(2, like: template)
            try detail.encode(effects, into: commandBuffer, source: current, destination: output)
            current = output
        }
        return current
    }

    private func blend(
        _ input: any MTLTexture, _ adjusted: any MTLTexture, _ layer: LocalMaskLayer,
        into commandBuffer: any MTLCommandBuffer, destination: any MTLTexture
    ) throws {
        var toMask = CGAffineTransform.identity
        var coverage: (any MTLTexture)?
        if let mask = layer.coverage {
            coverage = try upload(mask, for: layer.id, into: commandBuffer)
            toMask = mask.imageToMask.concatenating(
                CGAffineTransform(
                    scaleX: 1 / CGFloat(mask.width), y: 1 / CGFloat(mask.height)))
        }
        var params = Params(
            rowX: SIMD4(Float(toMask.a), Float(toMask.c), Float(toMask.tx), 0),
            rowY: SIMD4(Float(toMask.b), Float(toMask.d), Float(toMask.ty), 0),
            size: SIMD2(UInt32(input.width), UInt32(input.height)),
            amount: Float(min(max(layer.amount / 100, 0), 1)),
            inverted: layer.isInverted ? 1 : 0, hasCoverage: coverage == nil ? 0 : 1,
            hasBrush: layer.brush == nil ? 0 : 1, tints: layer.isTint ? 1 : 0)
        // What the kernel does not read still has to be bound to something.
        try context.encodeEffect(
            "rp_local_mask",
            [
                input, adjusted, coverage ?? input, layer.brush?.added.texture ?? input,
                layer.brush?.removed.texture ?? input, destination,
            ], &params, width: input.width, height: input.height, into: commandBuffer)
    }

    // MARK: - Textures

    private func texture(_ index: Int, like template: any MTLTexture) throws -> any MTLTexture {
        try lock.withLock {
            if let first = scratch.values.first,
                first.width != template.width || first.height != template.height
                    || first.pixelFormat != template.pixelFormat
            {
                scratch = [:]
            }
            if let made = scratch[index] { return made }
            let made = try SpikeTextureIO.makeTexture(
                width: template.width, height: template.height, device: context.device,
                pixelFormat: template.pixelFormat, usage: [.shaderRead, .shaderWrite])
            scratch[index] = made
            return made
        }
    }

    private func forget(allBut ids: Set<LocalMask.ID>) {
        lock.withLock { uploaded = uploaded.filter { ids.contains($0.key) } }
    }

    private func upload(
        _ mask: RenderMask, for id: LocalMask.ID, into commandBuffer: any MTLCommandBuffer
    ) throws -> any MTLTexture {
        if let known = lock.withLock({ uploaded[id] }), known.mask == mask { return known.texture }
        let texture = try SpikeTextureIO.makeTexture(
            width: mask.width, height: mask.height, device: context.device, pixelFormat: .r8Unorm,
            usage: [.shaderRead])
        guard
            let staging = mask.values.withUnsafeBytes({
                context.device.makeBuffer(
                    bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }), let blit = commandBuffer.makeBlitCommandEncoder()
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: mask.values.count) }
        blit.copy(
            from: staging, sourceOffset: 0, sourceBytesPerRow: mask.width,
            sourceBytesPerImage: mask.values.count,
            sourceSize: MTLSize(width: mask.width, height: mask.height, depth: 1),
            to: texture, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        lock.withLock { uploaded[id] = (mask, texture) }
        return texture
    }
}
