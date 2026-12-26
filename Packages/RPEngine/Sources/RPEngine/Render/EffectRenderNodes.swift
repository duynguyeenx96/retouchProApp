import CoreGraphics
import Metal
import RPCore

/// Texture, Clarity and Dehaze (docs/ADR-0036): after the colour layers, before
/// healing and skin.
public final class DetailRenderNode: RenderNode, @unchecked Sendable {
    public let name = "detail"
    public let stage = RenderStage.detail

    /// Long side of the grid Clarity and Dehaze are measured on.
    static let gridSide = 512
    /// Clarity's window, as a fraction of the long side.
    static let radiusFraction = 0.022
    /// Spacing of Texture's 5×5 window, as a fraction of the long side.
    static let textureSpacing = 0.0006

    private let context: MetalContext
    private let lock = NSLock()
    private var grids: [any MTLTexture] = []

    struct GridParams {
        var size: SIMD2<UInt32>
        var gridSize: SIMD2<UInt32>
        var radius: Int32
    }

    struct Params {
        var size: SIMD2<UInt32>
        var gridSize: SIMD2<UInt32>
        var texture: Float
        var clarity: Float
        var dehaze: Float
        var spacing: Float
        var usesGrid: UInt32
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.colorSliders else {
            throw RPEngineFeatureDisabled(feature: "colorSliders")
        }
        self.context = context
        try prewarm()
    }

    public func prewarm() throws {
        for name in ["rp_fx_stats", "rp_fx_box_h", "rp_fx_box_v", "rp_fx_lines", "rp_fx_detail"] {
            _ = try context.computePipeline(name)
        }
    }

    public func isActive(for request: RenderRequest) -> Bool {
        EffectSliders(request.editState).changesDetail
    }

    public func releaseIntermediates() {
        lock.lock()
        grids = []
        lock.unlock()
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        try encode(
            EffectSliders(request.editState), into: commandBuffer, source: source,
            destination: destination)
    }

    /// Also for ``LocalMaskRenderNode``.
    func encode(
        _ sliders: EffectSliders, into commandBuffer: any MTLCommandBuffer,
        source: any MTLTexture, destination: any MTLTexture
    ) throws {
        let longSide = max(source.width, source.height)
        let shrink = min(1, Double(Self.gridSide) / Double(longSide))
        let width = max(1, Int((Double(source.width) * shrink).rounded()))
        let height = max(1, Int((Double(source.height) * shrink).rounded()))
        let usesGrid = sliders.clarity != 0 || sliders.dehaze != 0

        let grids = try self.grids(width: width, height: height)
        if usesGrid {
            var params = GridParams(
                size: SIMD2(UInt32(source.width), UInt32(source.height)),
                gridSize: SIMD2(UInt32(width), UInt32(height)),
                radius: Int32(max(1, (Double(max(width, height)) * Self.radiusFraction).rounded())))
            for (function, input, output) in [
                ("rp_fx_stats", source, grids[0]),
                ("rp_fx_box_h", grids[0], grids[1]), ("rp_fx_box_v", grids[1], grids[0]),
                ("rp_fx_lines", grids[0], grids[1]),
                ("rp_fx_box_h", grids[1], grids[0]), ("rp_fx_box_v", grids[0], grids[1]),
            ] {
                try context.encodeEffect(
                    function, [input, output], &params, width: width, height: height,
                    into: commandBuffer)
            }
        }
        // On a picture too small to show pores, Texture fades out instead of
        // working on something bigger.
        let spacing = Double(longSide) * Self.textureSpacing
        var params = Params(
            size: SIMD2(UInt32(source.width), UInt32(source.height)),
            gridSize: SIMD2(UInt32(width), UInt32(height)),
            texture: Float(sliders.texture / 100 * min(1, spacing)),
            clarity: Float(sliders.clarity / 100), dehaze: Float(sliders.dehaze / 100),
            spacing: Float(max(1, spacing)), usesGrid: usesGrid ? 1 : 0)
        try context.encodeEffect(
            "rp_fx_detail", [source, grids[1], destination], &params, width: source.width,
            height: source.height, into: commandBuffer)
    }

    private func grids(width: Int, height: Int) throws -> [any MTLTexture] {
        lock.lock()
        defer { lock.unlock() }
        if let first = grids.first, first.width == width, first.height == height { return grids }
        grids = try (0..<2).map { _ in
            try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: .rgba32Float,
                usage: [.shaderRead, .shaderWrite])
        }
        return grids
    }
}

/// Vignette and grain (docs/ADR-0036): last, on the retouched picture.
public final class FinishRenderNode: RenderNode, @unchecked Sendable {
    public let name = "finish"
    public let stage = RenderStage.finish

    /// Grain at 100, as a change of a mid grey.
    static let grainMax = 0.16

    private let context: MetalContext
    /// ``ColorResponse/unbase(_:)`` and ``ColorResponse/base(_:)``.
    private let tables: any MTLBuffer

    struct Params {
        var origin: SIMD2<Float>
        var stepX: SIMD2<Float>
        var stepY: SIMD2<Float>
        var size: SIMD2<UInt32>
        var vignette: Float
        var middle: Float
        var grain: Float
        var cell: Float

        init(_ sliders: EffectSliders, crop: PhotoCrop, imageSize: CGSize) {
            // The vignette sits on what the crop leaves.
            let frame = CropFrame.cropped(crop, imageSize: imageSize)
            func unit(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Double> {
                let p = frame.outputPoint(ofImage: CGPoint(x: x, y: y))
                return SIMD2(p.x / frame.size.width, p.y / frame.size.height) * 2 - 1
            }
            let zero = unit(0, 0)
            origin = SIMD2<Float>(zero)
            stepX = SIMD2<Float>(unit(1, 0) - zero)
            stepY = SIMD2<Float>(unit(0, 1) - zero)
            size = SIMD2(UInt32(imageSize.width), UInt32(imageSize.height))
            // Lightroom's, measured (docs/ADR-0062): this much of the light goes in the corner,
            // and half as much `middle` of the way there.
            let amount = abs(sliders.vignette) / 100
            vignette = Float((1 - pow(1 - amount, 2.36)) * (sliders.vignette < 0 ? -1 : 1))
            middle = Float(0.64 + 0.0025 * sliders.vignetteReach)
            let longSide = Double(max(imageSize.width, imageSize.height))
            let size = (sliders.grainSize + 100) / 200
            let cell = longSide * (0.0002 + 0.0006 * size)
            self.cell = Float(max(cell, 1))
            // Grains finer than a pixel average out.
            grain = Float(sliders.grain / 100 * Self.grainStrength * min(1, cell))
        }

        private static let grainStrength = FinishRenderNode.grainMax
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.colorSliders else {
            throw RPEngineFeatureDisabled(feature: "colorSliders")
        }
        self.context = context
        let steps = (0..<ColorResponse.count).map { Double($0) / Double(ColorResponse.count - 1) }
        let values = (steps.map(ColorResponse.unbase) + steps.map(ColorResponse.base)).map(Float.init)
        let bytes = values.count * MemoryLayout<Float>.stride
        guard let tables = context.device.makeBuffer(bytes: values, length: bytes) else {
            throw MetalContext.Failure.cannotMakeBuffer(bytes: bytes)
        }
        self.tables = tables
        try prewarm()
    }

    public func prewarm() throws { _ = try context.computePipeline("rp_fx_finish") }

    public func isActive(for request: RenderRequest) -> Bool {
        EffectSliders(request.editState).changesFinish
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        var params = Params(
            EffectSliders(request.editState), crop: request.crop,
            imageSize: CGSize(width: source.width, height: source.height))
        try context.encodeEffect(
            "rp_fx_finish", [source, destination], &params, buffers: [tables], width: source.width,
            height: source.height, into: commandBuffer)
    }
}

extension MetalContext {
    func encodeEffect<Params>(
        _ function: String, _ textures: [any MTLTexture], _ params: inout Params,
        buffers: [any MTLBuffer] = [], width: Int, height: Int, into commandBuffer: any MTLCommandBuffer
    ) throws {
        let pipeline = try computePipeline(function)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        for (index, buffer) in buffers.enumerated() {
            encoder.setBuffer(buffer, offset: 0, index: index + 1)
        }
        let dispatch = MetalContext.threadgroups(forWidth: width, height: height, pipeline: pipeline)
        encoder.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        encoder.endEncoding()
    }
}
