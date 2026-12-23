import CoreGraphics
import Foundation
import Metal

/// What "Khử đỏ" and "Đều màu da" pull the skin towards (docs/ADR-0039,
/// `SkinToneShaders.metal`), worked out on a small grid.
///
/// The grid gives a face the same number of pixels whatever the photo's size, so
/// the canvas and the export agree.
final class SkinToneLayers: @unchecked Sendable {
    static let faceWidthOnGrid: CGFloat = 100
    static let maximumGridSide: CGFloat = 2048

    private let context: MetalContext
    private let lock = NSLock()
    private var textures: [any MTLTexture] = []
    private let center: any MTLBuffer

    private static let functions = [
        "rp_tone_down", "rp_tone_blur", "rp_tone_center", "rp_tone_weight", "rp_tone_shade",
        "rp_tone_excess", "rp_tone_calm", "rp_tone_even", "rp_tone_area",
    ]

    init(context: MetalContext) throws {
        self.context = context
        guard let center = context.device.makeBuffer(length: 4, options: .storageModePrivate)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: 4) }
        self.center = center
    }

    static func prewarm(context: MetalContext) throws {
        for function in functions { _ = try context.computePipeline(function) }
    }

    static func gridSize(width: Int, height: Int, faceWidth: CGFloat) -> (width: Int, height: Int) {
        let long = CGFloat(max(width, height))
        let scale = min(1, faceWidthOnGrid / max(faceWidth, 1), maximumGridSide / long)
        return (max(1, Int(CGFloat(width) * scale)), max(1, Int(CGFloat(height) * scale)))
    }

    var allocatedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return textures.reduce(0) { $0 + $1.width * $1.height * 8 }
    }

    func releaseIntermediates() {
        lock.lock()
        textures = []
        lock.unlock()
    }

    /// Small textures the composite samples; see `rp_tone_apply`.
    struct Output {
        var healthy: any MTLTexture
        var calm: any MTLTexture
        var even: any MTLTexture
        var evenCalm: any MTLTexture
        var all: [any MTLTexture] { [healthy, calm, even, evenCalm] }
    }

    func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture, mask: any MTLTexture,
        faceWidth: CGFloat
    ) throws -> Output {
        let grid = Self.gridSize(width: source.width, height: source.height, faceWidth: faceWidth)
        let t = try textures(width: grid.width, height: grid.height)
        let (skin, wide, healthy, excess) = (t[0], t[1], t[2], t[3])
        let (around, calmed, shaded, even, scratch) = (t[4], t[5], t[6], t[7], t[8])
        let (calm, evenCalm, cells) = (t[9], t[10], t[11])
        // Pixels of the grid per face width.
        let face = Float(faceWidth) * Float(grid.width) / Float(source.width)
        var params = SkinToneParams(
            size: SIMD2(UInt32(grid.width), UInt32(grid.height)),
            fullSize: SIMD2(UInt32(source.width), UInt32(source.height)))

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalContext.Failure.noCommandQueue
        }
        defer { encoder.endEncoding() }
        func run(
            _ function: String, _ textures: [any MTLTexture], usesCenter: Bool = false,
            single: Bool = false
        ) throws {
            let pipeline = try context.computePipeline(function)
            encoder.setComputePipelineState(pipeline)
            for (index, texture) in textures.enumerated() {
                encoder.setTexture(texture, index: index)
            }
            encoder.setBytes(&params, length: MemoryLayout<SkinToneParams>.stride, index: 0)
            if usesCenter { encoder.setBuffer(center, offset: 0, index: 1) }
            if single {
                // `kRPToneCenterSide` threads, each with a sum of two floats.
                encoder.setThreadgroupMemoryLength(96 * 8, index: 0)
                encoder.dispatchThreadgroups(
                    MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 96, height: 1, depth: 1))
                return
            }
            let dispatch = MetalContext.threadgroups(
                forWidth: grid.width, height: grid.height, pipeline: pipeline)
            encoder.dispatchThreadgroups(
                dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        }
        func blur(_ from: any MTLTexture, to: any MTLTexture, _ fraction: Float) throws {
            params.sigma = max(0.5, fraction * face)
            params.direction = SIMD2(1, 0)
            try run("rp_tone_blur", [from, scratch])
            params.direction = SIMD2(0, 1)
            try run("rp_tone_blur", [scratch, to])
        }

        try run("rp_tone_down", [source, mask, calmed, healthy])
        try blur(calmed, to: skin, 0.010)
        try run("rp_tone_center", [skin], usesCenter: true, single: true)
        params.pass = 0
        try run("rp_tone_weight", [skin, skin, healthy], usesCenter: true)
        // In two steps: the second skips pixels.
        try blur(healthy, to: wide, 0.05)
        try blur(wide, to: wide, 0.346)
        params.pass = 1
        try run("rp_tone_weight", [skin, wide, calmed], usesCenter: true)
        try blur(calmed, to: healthy, 0.13)
        // The skin once more, now without what is no skin beside `healthy`.
        try run("rp_tone_down", [source, mask, cells, healthy])
        try blur(cells, to: skin, 0.010)
        try blur(cells, to: wide, 0.04)
        try run("rp_tone_shade", [skin, wide, healthy, shaded])
        try run("rp_tone_excess", [skin, shaded, excess])
        try blur(excess, to: around, 0.045)
        try run("rp_tone_calm", [cells, shaded, excess, around, calm, calmed])
        try blur(calmed, to: calmed, 0.010)
        try blur(calmed, to: around, 0.035)
        try run("rp_tone_even", [calmed, around, shaded, evenCalm])
        try blur(skin, to: around, 0.035)
        try run("rp_tone_even", [skin, around, shaded, even])
        return Output(healthy: shaded, calm: calm, even: even, evenCalm: evenCalm)
    }

    /// `rp_tone_area`: the area to look at with "Cọ da" in play.
    func encodeArea(
        into commandBuffer: any MTLCommandBuffer, found: (any MTLTexture)?,
        around: any MTLTexture, output: any MTLTexture
    ) throws {
        let pipeline = try context.computePipeline("rp_tone_area")
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalContext.Failure.noCommandQueue
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(found ?? around, index: 0)
        encoder.setTexture(around, index: 1)
        encoder.setTexture(output, index: 2)
        let size = SIMD2(UInt32(output.width), UInt32(output.height))
        var params = SkinToneParams(size: size, fullSize: size)
        params.pass = found == nil ? 0 : 1
        encoder.setBytes(&params, length: MemoryLayout<SkinToneParams>.stride, index: 0)
        let dispatch = MetalContext.threadgroups(
            forWidth: output.width, height: output.height, pipeline: pipeline)
        encoder.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        encoder.endEncoding()
    }

    private func textures(width: Int, height: Int) throws -> [any MTLTexture] {
        lock.lock()
        defer { lock.unlock() }
        if let first = textures.first, first.width == width, first.height == height {
            return textures
        }
        textures = []
        textures = try (0..<12).map { _ in
            try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite])
        }
        return textures
    }
}

/// Must match `SkinToneParams` in SkinToneShaders.metal.
struct SkinToneParams {
    var size: SIMD2<UInt32>
    var fullSize: SIMD2<UInt32>
    var direction = SIMD2<Float>(0, 0)
    var sigma: Float = 1
    var pass: UInt32 = 0
}
