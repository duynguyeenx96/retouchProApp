import Foundation
import Metal
import RPCore

/// "Khử noise" (docs/ADR-0037). First of all: every later step would sharpen or
/// lift the noise.
public final class NoiseRenderNode: RenderNode, @unchecked Sendable {
    public let name = "noise"
    public let stage = RenderStage.noise

    static let levels = 5
    /// Expected noise at 100, of the finest level of the file's own pixels, and
    /// how much of it each level holds of the one before (as a power of two).
    static let luma = (top: 0.060, fall: 0.9)
    static let chroma = (top: 0.030, fall: 0.5)

    private let context: MetalContext
    private let lock = NSLock()
    private var scratch: [any MTLTexture] = []

    struct Params {
        var size: SIMD2<UInt32>
        var spacing: Int32
        var first: UInt32
        var luma: Float
        var chroma: Float
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.colorSliders else {
            throw RPEngineFeatureDisabled(feature: "colorSliders")
        }
        self.context = context
        try prewarm()
    }

    public func prewarm() throws {
        for name in ["rp_dn_blur", "rp_dn_remove"] { _ = try context.computePipeline(name) }
    }

    public func isActive(for request: RenderRequest) -> Bool {
        EffectSliders(request.editState).changesNoise
    }

    public func releaseIntermediates() {
        lock.lock()
        scratch = []
        lock.unlock()
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let sliders = EffectSliders(request.editState)
        let width = source.width
        let height = source.height
        let scratch = try self.scratch(width: width, height: height)
        // A shrunk picture has lost the finest levels, and their noise with them.
        let lost = max(0, -log2(max(request.sourceScale, 1e-3)))
        var current = source
        // An odd number of steps, so the last one lands in `destination`.
        var picture = source
        for level in 0..<Self.levels {
            let depth = Double(level) + lost
            var params = Params(
                size: SIMD2(UInt32(width), UInt32(height)), spacing: Int32(1 << level),
                first: level == 0 ? 1 : 0,
                luma: Float(sliders.noise / 100 * Self.luma.top * exp2(-Self.luma.fall * depth)),
                chroma: Float(
                    sliders.noiseColour / 100 * Self.chroma.top * exp2(-Self.chroma.fall * depth)))
            let next = scratch[level % 2]
            let cleaned = level % 2 == 0 ? destination : scratch[2]
            try context.encodeEffect(
                "rp_dn_blur", [current, next], &params, width: width, height: height,
                into: commandBuffer)
            try context.encodeEffect(
                "rp_dn_remove", [current, next, picture, cleaned], &params, width: width,
                height: height, into: commandBuffer)
            current = next
            picture = cleaned
        }
    }

    private func scratch(width: Int, height: Int) throws -> [any MTLTexture] {
        lock.lock()
        defer { lock.unlock() }
        if let first = scratch.first, first.width == width, first.height == height {
            return scratch
        }
        scratch = []
        scratch = try (0..<3).map { _ in
            try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite])
        }
        return scratch
    }
}
