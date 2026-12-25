import CoreGraphics
import Foundation
import Metal
import RPCore

/// "Bóng tóc", "Sáng tóc", "Tối tóc" (docs/ADR-0061), wherever
/// ``RenderRequest/hairMask`` says the photo shows hair: anybody's, however long.
public final class HairRenderNode: RenderNode, @unchecked Sendable {
    public let name = "hair"
    public let stage = RenderStage.hair

    /// Mean of the mask below which there is no hair to speak of.
    static let leastCoverage = 0.001
    /// How far round a strand its surroundings reach, in face widths.
    static let reach = 0.08

    public static let noHairNotice = "Không nhận ra tóc trong ảnh này."

    private let context: MetalContext
    private let guidedFilter: GuidedFilter
    private let mask: MaskRasteriser
    private let pipeline: any MTLComputePipelineState
    private let lock = NSLock()
    private var layers: Layers?

    private struct Layers {
        var width: Int
        var height: Int
        var subsample: Int
        var low: any MTLTexture
        var filter: GuidedFilter.Resources
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.hairSliders else {
            throw RPEngineFeatureDisabled(feature: "hairSliders")
        }
        self.context = context
        self.guidedFilter = try GuidedFilter(context: context)
        self.mask = try MaskRasteriser(wholeFrame: context)
        self.pipeline = try context.computePipeline("rp_hair_composite")
    }

    public func prewarm() throws {}

    public func isActive(for request: RenderRequest) -> Bool {
        request.hairMask != nil && !HairSliders(request.editState).isIdentity
    }

    /// The mask, or `nil` when it shows next to nothing.
    public static func usable(_ mask: RenderMask?) -> RenderMask? {
        guard let mask, !mask.values.isEmpty else { return nil }
        let sum = mask.values.reduce(0) { $0 + Int($1) }
        return Double(sum) >= leastCoverage * 255 * Double(mask.values.count) ? mask : nil
    }

    public func releaseIntermediates() {
        lock.lock()
        layers = nil
        lock.unlock()
        mask.releaseIntermediates()
    }

    static func radius(for request: RenderRequest, longSide: Int) -> Int {
        let face = request.faces.map(\.faceWidth).max() ?? 0.15 * Double(longSide)
        return min(192, max(3, Int((reach * face).rounded())))
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let sliders = HairSliders(request.editState)
        let (width, height) = (source.width, source.height)
        guard let hair = request.hairMask, !sliders.isIdentity,
            let coverage = try mask.encode(
                into: commandBuffer, masks: [hair], width: width, height: height)
        else {
            return try RenderGraph.encodeCopy(
                into: commandBuffer, context: context, source: source, destination: destination)
        }
        let layers = try self.layers(
            width: width, height: height, subsample: request.quality.guidedSubsample)
        // With so large an epsilon it is a plain blur.
        guidedFilter.encode(
            into: commandBuffer, source: source, destination: layers.low,
            resources: layers.filter,
            options: GuidedFilter.Options(
                radius: Self.radius(for: request, longSide: max(width, height)), epsilon: 1e6,
                subsample: layers.subsample, amount: 1))
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in [source, layers.low, coverage, destination].enumerated() {
            encoder.setTexture(texture, index: index)
        }
        var params = HairParams(
            size: SIMD2(UInt32(width), UInt32(height)), gloss: Float(sliders.gloss / 100),
            exponent: Float(sliders.lightnessExponent))
        encoder.setBytes(&params, length: MemoryLayout<HairParams>.stride, index: 0)
        let size = MetalContext.threadgroups(forWidth: width, height: height, pipeline: pipeline)
        encoder.dispatchThreadgroups(
            size.threadgroups, threadsPerThreadgroup: size.threadsPerThreadgroup)
        encoder.endEncoding()
    }

    /// What the last render took for the surroundings and the hair. For the tests.
    func debugLayers() -> (low: (any MTLTexture)?, hair: (any MTLTexture)?) {
        lock.lock()
        defer { lock.unlock() }
        return (layers?.low, mask.output)
    }

    private func layers(width: Int, height: Int, subsample: Int) throws -> Layers {
        lock.lock()
        defer { lock.unlock() }
        if let layers, layers.width == width, layers.height == height,
            layers.subsample == subsample
        {
            return layers
        }
        let made = Layers(
            width: width, height: height, subsample: subsample,
            low: try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite]),
            filter: try guidedFilter.makeResources(
                width: width, height: height, options: GuidedFilter.Options(subsample: subsample)))
        layers = made
        return made
    }
}

// Must match HairShaders.metal; `HairRenderNodeTests` pins the stride.
struct HairParams {
    var size: SIMD2<UInt32>
    var gloss: Float
    var exponent: Float
}
