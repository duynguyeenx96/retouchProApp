import Foundation
import Metal
import RPCore

/// "Khử noise" (docs/ADR-0037). First of all: every later step would sharpen or
/// lift the noise.
///
/// The cleaned picture does not depend on the sliders, which only mix it in, so
/// it is kept while the source stays the same (``RenderRequest/sourceVersion``).
public final class NoiseRenderNode: RenderNode, @unchecked Sendable {
    public let name = "noise"
    public let stage = RenderStage.noise

    /// Side of the measuring grid at most, in blocks of 16 pixels.
    private static let grid = 128
    /// Rows per dispatch, so that a big export does not hold up the screen.
    private static let band = 512

    private let context: MetalContext
    private let lock = NSLock()
    private var guide: (any MTLTexture)?
    private var clean: (any MTLTexture)?
    private var cleaned: (source: any MTLTexture, version: Int)?

    struct Params {
        var size: SIMD2<UInt32>
        var blocks: SIMD2<UInt32>
        var row: UInt32 = 0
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
        for name in ["guide", "measure", "choose", "average", "mix"] {
            _ = try context.computePipeline("rp_dn_" + name)
        }
    }

    public func isActive(for request: RenderRequest) -> Bool {
        EffectSliders(request.editState).changesNoise
    }

    public func releaseIntermediates() {
        lock.lock()
        guide = nil
        clean = nil
        cleaned = nil
        lock.unlock()
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let sliders = EffectSliders(request.editState)
        let width = source.width
        let height = source.height
        var params = Params(
            size: SIMD2(UInt32(width), UInt32(height)),
            blocks: SIMD2(
                UInt32(min(width / 16, Self.grid)), UInt32(min(height / 16, Self.grid))),
            luma: Float(sliders.noise / 100), chroma: Float(sliders.noiseColour / 100))

        lock.lock()
        defer { lock.unlock() }
        let kept = cleaned.map { $0.source === source && $0.version == request.sourceVersion }
        let clean: any MTLTexture
        if let have = self.clean, kept == true {
            clean = have
        } else {
            cleaned = nil
            clean = try encodeClean(source, &params, into: commandBuffer)
            if let version = request.sourceVersion {
                commandBuffer.addCompletedHandler { [weak self] buffer in
                    guard buffer.status == .completed, let self else { return }
                    self.lock.lock()
                    if self.clean === clean { self.cleaned = (source, version) }
                    self.lock.unlock()
                }
            }
        }
        try context.encodeEffect(
            "rp_dn_mix", [source, clean, destination], &params, width: width, height: height,
            into: commandBuffer)
    }

    private func encodeClean(
        _ source: any MTLTexture, _ params: inout Params, into commandBuffer: any MTLCommandBuffer
    ) throws -> any MTLTexture {
        let width = source.width
        let height = source.height
        func texture() throws -> any MTLTexture {
            try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite])
        }
        if guide?.width != width || guide?.height != height {
            guide = nil
            clean = nil
        }
        let guide = try self.guide ?? texture()
        let clean = try self.clean ?? texture()
        self.guide = guide
        self.clean = clean

        let blocks = Int(params.blocks.x * params.blocks.y)
        guard
            let found = context.device.makeBuffer(
                length: max(blocks, 1) * 16, options: .storageModePrivate),
            let levels = context.device.makeBuffer(length: 9 * 4, options: .storageModePrivate)
        else { throw MetalContext.Failure.noCommandQueue }
        try context.encodeEffect(
            "rp_dn_guide", [source, guide], &params, width: width, height: height,
            into: commandBuffer)
        if blocks > 0 {
            try context.encodeEffect(
                "rp_dn_measure", [guide], &params, buffers: [found], width: Int(params.blocks.x),
                height: Int(params.blocks.y), into: commandBuffer)
        }
        try context.encodeEffect(
            "rp_dn_choose", [], &params, buffers: [found, levels], width: 1, height: 1,
            into: commandBuffer)
        for row in stride(from: 0, to: height, by: Self.band) {
            params.row = UInt32(row)
            try context.encodeEffect(
                "rp_dn_average", [source, guide, clean], &params, buffers: [levels], width: width,
                height: min(Self.band, height - row), into: commandBuffer)
        }
        return clean
    }
}
