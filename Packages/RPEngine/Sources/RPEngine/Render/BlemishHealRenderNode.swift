import CoreGraphics
import Foundation
import Metal
import RPCore

/// "Tẩy vết" — spot healing of the ``BlemishSpots`` list (docs/PLAN.md Phase 5
/// M1, docs/ADR-0028). No model: a classical healing brush in two GPU passes.
///
/// ## The maths (mirrored by `BlemishHealReference` in the tests)
/// For a spot with centre `c` and radius `r` (pixels of the texture being
/// rendered, ``BlemishSpot`` × long side, at least 1.5 px):
///
/// 1. **Boundary ring.** 32 samples on the circle around `c`; sample `k` is the
///    mean of 9 bilinear taps — radii 1.05 r, 1.15 r, 1.25 r × angles
///    θ_k and θ_k ± (2π/32)/3. Averaging makes the ring a *low-frequency*
///    description of the boundary: skin texture on the ring would otherwise be
///    smeared inwards by step 3.
/// 2. **Donor patch.** 16 candidates: 8 directions (every 45°) × distances
///    2.25 r and 3 r, the offset rounded to whole pixels so the donor is an
///    exact texel copy. Each is scored by
///    `mean_k |ring_candidate[k] − ring_target[k]|²` (does it sit in the same
///    light?) `+ mean over 9 interior points |donor − membrane(ring_candidate)|²`
///    (is it itself a blemish?) and gets `+1e6` when its 1.25 r disk leaves the
///    image or reaches into another spot. Lowest score wins, earliest index on a
///    tie.
/// 3. **Heal.** Inside the disk,
///    `healed(p) = S(p + offset) + membrane(p − c; ring_target − ring_donor)`,
///    where `membrane` is the harmonic interpolation of the 32 ring values into
///    the disk of radius `R = 1.15 r` — the discrete Poisson integral, weights
///    `(1 − ρ²)/(1 − 2 q·e_k/R + ρ²)` normalised to sum to 1 so a constant ring
///    is reproduced exactly. That is the plan's split stated as one line: the
///    low frequency comes from the target's own boundary (the membrane), the
///    high frequency is the donor's texture (the donor minus *its* membrane).
/// 4. **Feather.** `w = 1 − smoothstep(0.6 r, r, |p − c|)`; spots are applied in
///    list order, each blending `mix(value, healed, w)` over the running value,
///    every one of them from the untouched source.
///
/// **At an outline** (docs/ADR-0052) the ring lies partly on what is behind the
/// face. When it falls into two colours far apart, each in one piece, only the
/// samples on the mark's own side count, the donor has to be of that side all
/// over, and a pixel is healed by as much as it is not background.
///
/// Pixels outside every spot's disk (`|p − c| ≥ r`) are written from the source
/// unchanged — bit-exact, which `BlemishHealRenderNodeTests` checks.
///
/// ## Stage
/// ``RenderStage/blemish`` (150): after Color, so the donor is picked on the
/// picture the user sees; before Skin, so the smoothing runs on skin that is
/// already clean; before Warp, so spot coordinates are original-image
/// coordinates.
///
/// ## Flags
/// Gated by `RPEngineFeatureFlags.blemishHeal` alone; borrows no other group's
/// kernel.
public final class BlemishHealRenderNode: RenderNode, @unchecked Sendable {
    public let name = "blemish"
    public let stage = RenderStage.blemish

    /// Smallest radius in texture pixels a spot is healed at. Below this the
    /// ring taps collapse into the pixels next to the centre.
    public static let minimumPixelRadius: Double = 1.5

    static let ringCount = 32
    static let tapsPerSample = 3
    static let candidateCount = 16
    static let healStride = 35

    /// The 96 unit vectors the shader reads instead of calling cos/sin:
    /// entry `3k + j` is angle `2πk/32 + (j − 1)(2π/32)/3`. Computed in Double,
    /// handed over as Float; the reference uses the same Float values.
    static let directions: [SIMD2<Float>] = {
        var out: [SIMD2<Float>] = []
        let step = 2 * Double.pi / Double(ringCount)
        for k in 0..<ringCount {
            for j in 0..<tapsPerSample {
                let angle = Double(k) * step + Double(j - 1) * step / 3
                out.append(SIMD2<Float>(Float(cos(angle)), Float(sin(angle))))
            }
        }
        return out
    }()

    private let context: MetalContext
    private let choosePipeline: any MTLComputePipelineState
    private let compositePipeline: any MTLComputePipelineState
    private let directionBuffer: any MTLBuffer

    private let lock = NSLock()
    /// The `heal` buffer of the most recent encode, for the tests.
    private var lastHeal: (buffer: any MTLBuffer, count: Int)?

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.blemishHeal else {
            throw RPEngineFeatureDisabled(feature: "blemishHeal")
        }
        self.context = context
        self.choosePipeline = try context.computePipeline("rp_blemish_choose")
        self.compositePipeline = try context.computePipeline("rp_blemish_composite")
        let directions = Self.directions
        guard
            let buffer = context.device.makeBuffer(
                bytes: directions, length: MemoryLayout<SIMD2<Float>>.stride * directions.count,
                options: .storageModeShared)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: 8 * directions.count) }
        self.directionBuffer = buffer
    }

    public func prewarm() throws {
        _ = try context.computePipeline("rp_render_copy")
        _ = try context.computePipeline("rp_blemish_choose")
        _ = try context.computePipeline("rp_blemish_composite")
    }

    public func isActive(for request: RenderRequest) -> Bool {
        !BlemishSpots.active(request.editState).isEmpty
    }

    /// Spots in the pixels of a `width × height` texture, in the layout the
    /// shader reads.
    static func gpuSpots(_ spots: [BlemishSpot], width: Int, height: Int) -> [BlemishSpotGPU] {
        let longSide = Double(max(width, height))
        return spots.map { spot in
            BlemishSpotGPU(
                center: SIMD2<Float>(Float(spot.x * longSide), Float(spot.y * longSide)),
                radius: Float(max(minimumPixelRadius, spot.radius * longSide)), pad: 0)
        }
    }

    /// `(offset x, offset y, candidate index, score)` per spot from the most
    /// recent encode. Internal: the golden test compares the GPU's donor choice
    /// against the reference's before comparing pixels.
    func debugChoices() -> [SIMD4<Float>]? {
        lock.lock()
        defer { lock.unlock() }
        guard let lastHeal else { return nil }
        let pointer = lastHeal.buffer.contents().bindMemory(
            to: SIMD4<Float>.self, capacity: lastHeal.count * Self.healStride)
        return (0..<lastHeal.count).map { pointer[$0 * Self.healStride] }
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer,
        source: any MTLTexture,
        destination: any MTLTexture,
        request: RenderRequest
    ) throws {
        let spots = BlemishSpots.active(request.editState)
        guard !spots.isEmpty else {
            try RenderGraph.encodeCopy(
                into: commandBuffer, context: context, source: source, destination: destination)
            return
        }
        let width = source.width
        let height = source.height
        var gpu = Self.gpuSpots(spots, width: width, height: height)
        let device = context.device
        let healLength = MemoryLayout<SIMD4<Float>>.stride * Self.healStride * gpu.count
        guard
            let spotBuffer = device.makeBuffer(
                bytes: &gpu, length: MemoryLayout<BlemishSpotGPU>.stride * gpu.count,
                options: .storageModeShared),
            let healBuffer = device.makeBuffer(length: healLength, options: .storageModeShared)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: healLength) }
        lock.lock()
        lastHeal = (healBuffer, gpu.count)
        lock.unlock()

        var params = BlemishParams(
            size: SIMD2<UInt32>(UInt32(width), UInt32(height)), spotCount: UInt32(gpu.count),
            pad: 0)

        guard let choose = commandBuffer.makeComputeCommandEncoder() else { return }
        choose.setComputePipelineState(choosePipeline)
        choose.setTexture(source, index: 0)
        choose.setBytes(&params, length: MemoryLayout<BlemishParams>.stride, index: 0)
        choose.setBuffer(spotBuffer, offset: 0, index: 1)
        choose.setBuffer(directionBuffer, offset: 0, index: 2)
        choose.setBuffer(healBuffer, offset: 0, index: 3)
        let perGroup = min(choosePipeline.maxTotalThreadsPerThreadgroup, 32)
        choose.dispatchThreadgroups(
            MTLSize(width: (gpu.count + perGroup - 1) / perGroup, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: perGroup, height: 1, depth: 1))
        choose.endEncoding()

        guard let composite = commandBuffer.makeComputeCommandEncoder() else { return }
        composite.setComputePipelineState(compositePipeline)
        composite.setTexture(source, index: 0)
        composite.setTexture(destination, index: 1)
        composite.setBytes(&params, length: MemoryLayout<BlemishParams>.stride, index: 0)
        composite.setBuffer(spotBuffer, offset: 0, index: 1)
        composite.setBuffer(directionBuffer, offset: 0, index: 2)
        composite.setBuffer(healBuffer, offset: 0, index: 3)
        let dispatch = MetalContext.threadgroups(
            forWidth: width, height: height, pipeline: compositePipeline)
        composite.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        composite.endEncoding()
    }
}

// MARK: - Shader structs
//
// Must match BlemishShaders.metal; `BlemishHealRenderNodeTests` pins the strides.

struct BlemishSpotGPU {
    var center: SIMD2<Float>
    var radius: Float
    var pad: Float
}

struct BlemishParams {
    var size: SIMD2<UInt32>
    var spotCount: UInt32
    var pad: UInt32
}
