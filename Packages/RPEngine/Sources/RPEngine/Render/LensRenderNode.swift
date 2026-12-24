import Foundation
import Metal
import RPCore

/// "Ống kính" (docs/ADR-0043), all but the straightening, which is where the
/// picture is shown (``LensWarp``), and the profile's falloff, which is put
/// right in the RAW (``RAWDeveloper``).
///
/// Right after the noise reduction, which keeps its result by source, and before
/// colour, so that no edit has moved the fringes apart.
public final class LensRenderNode: RenderNode, @unchecked Sendable {
    public let name = "lens"
    public let stage = RenderStage.lens

    /// How far from a fringe its surroundings are read, as a fraction of the
    /// long side: 7 pixels of a 24 MP photo. Read at twice that too.
    static let reach = 0.0012
    /// Stops at the corner at ±100.
    static let vignetteStops = 2.0

    private let context: MetalContext

    /// Must match `RPLensParams` in LensShaders.metal.
    struct Params {
        var size: SIMD2<UInt32>
        var purple: Float
        var green: Float
        var vignette: Float
        var falloffPower: Float
        var reach: Float
        var shiftsColours: UInt32
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.colorSliders else {
            throw RPEngineFeatureDisabled(feature: "colorSliders")
        }
        self.context = context
        try prewarm()
    }

    public func prewarm() throws { _ = try context.computePipeline("rp_lens") }

    private static func profile(for request: RenderRequest) -> LensProfile? {
        guard LensSettings(request.editState).usesProfile, let profile = request.lensProfile,
            (profile.red + profile.blue).contains(where: { $0 != 1 })
        else { return nil }
        return profile
    }

    /// Red then blue, how far out relative to green.
    static func shifts(of profile: LensProfile?, context: MetalContext) throws -> any MTLBuffer {
        let steps = LensWarp.steps
        let shifts = [profile?.red ?? [], profile?.blue ?? []].flatMap { table in
            (0..<steps).map { Float(LensProfile.value(table, at: Double($0) / Double(steps - 1)) - 1) }
        }
        guard
            let buffer = context.device.makeBuffer(
                bytes: shifts, length: shifts.count * MemoryLayout<Float>.stride)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: shifts.count * 4) }
        return buffer
    }

    static func reach(in source: any MTLTexture) -> Float {
        Float(max(1.5, Double(max(source.width, source.height)) * reach))
    }

    public func isActive(for request: RenderRequest) -> Bool {
        let settings = LensSettings(request.editState)
        return settings.vignette != 0 || settings.defringePurple != 0
            || settings.defringeGreen != 0 || Self.profile(for: request) != nil
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let settings = LensSettings(request.editState)
        let profile = Self.profile(for: request)
        let buffer = try Self.shifts(of: profile, context: context)
        var params = Params(
            size: SIMD2(UInt32(source.width), UInt32(source.height)),
            purple: Float(settings.defringePurple / 100),
            green: Float(settings.defringeGreen / 100),
            vignette: Float(settings.vignette / 100 * Self.vignetteStops),
            falloffPower: Float(2.5 * pow(2, settings.midpoint / 80)),
            reach: Self.reach(in: source),
            shiftsColours: profile == nil ? 0 : 1)
        try context.encodeEffect(
            "rp_lens", [source, destination], &params, buffers: [buffer], width: source.width,
            height: source.height, into: commandBuffer)
    }
}
