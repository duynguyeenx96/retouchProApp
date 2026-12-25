import CoreGraphics
import Foundation
import Metal
import RPCore

/// The strokes of the "Tẩy vết" tool (docs/ADR-0053): each is covered with the
/// picture beside it, blended into its new place or copied as it is; one of "Tóc con"
/// takes hairs off what is behind them (``FlyawayPass``).
///
/// Right after the dots of ``BlemishHealRenderNode``. A stroke works on what the
/// ones before it left, so a repaired place can be a source.
///
/// Pixels outside a stroke are not written at all. Gated by
/// `RPEngineFeatureFlags.blemishHeal`, the tool's flag.
public final class RetouchRenderNode: RenderNode, @unchecked Sendable {
    public let name = "retouch"
    public let stage = RenderStage.retouch

    private let context: MetalContext
    private let ringPipeline: any MTLComputePipelineState
    private let sidesPipeline: any MTLComputePipelineState
    private let fillPipeline: any MTLComputePipelineState
    private let flyaway: FlyawayPass

    private let lock = NSLock()
    /// Outlines, in the stroke's own unit, so a drag of one slider or of the
    /// source does not walk every stroke again.
    private var outlines: [Shape: [RetouchOutline.Sample]] = [:]

    private struct Shape: Hashable {
        var points: [CGPoint]
        var radius: Double
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.blemishHeal else {
            throw RPEngineFeatureDisabled(feature: "blemishHeal")
        }
        self.context = context
        self.ringPipeline = try context.computePipeline("rp_retouch_ring")
        self.sidesPipeline = try context.computePipeline("rp_retouch_sides")
        self.fillPipeline = try context.computePipeline("rp_retouch_fill")
        self.flyaway = FlyawayPass(context: context)
    }

    public func prewarm() throws {
        _ = try context.computePipeline("rp_render_copy")
        _ = try context.computePipeline("rp_retouch_ring")
        _ = try context.computePipeline("rp_retouch_sides")
        _ = try context.computePipeline("rp_retouch_fill")
        try flyaway.prewarm()
    }

    public func isActive(for request: RenderRequest) -> Bool {
        !RetouchStrokes.read(request.editState).isEmpty
    }

    /// One stroke in the pixels of a `width × height` picture.
    struct Prepared {
        var params: RetouchParams
        var samples: [RetouchSampleGPU]
        var line: [SIMD2<Float>]
        var box: (width: Int, height: Int)
    }

    static func prepare(
        _ stroke: RetouchStroke, outline: [RetouchOutline.Sample], width: Int, height: Int
    ) -> Prepared? {
        let longSide = Double(max(width, height))
        let radius = stroke.radius * longSide
        let box = CGRect(
            x: stroke.bounds.minX * longSide, y: stroke.bounds.minY * longSide,
            width: stroke.bounds.width * longSide, height: stroke.bounds.height * longSide
        ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard box.width >= 1, box.height >= 1, !outline.isEmpty else { return nil }
        return Prepared(
            params: RetouchParams(
                size: SIMD2(UInt32(width), UInt32(height)),
                origin: SIMD2(UInt32(box.minX), UInt32(box.minY)),
                offset: SIMD2(
                    Int32((stroke.offset.dx * longSide).rounded()),
                    Int32((stroke.offset.dy * longSide).rounded())),
                sampleCount: UInt32(outline.count), pointCount: UInt32(stroke.points.count),
                radius: Float(radius), feather: Float(stroke.feather),
                opacity: Float(stroke.opacity), blends: stroke.mode.blends ? 1 : 0,
                keepsOutline: stroke.mode == .remove && stroke.keepsOutline ? 1 : 0),
            samples: outline.map {
                RetouchSampleGPU(
                    point: SIMD2(Float($0.point.x * longSide), Float($0.point.y * longSide)),
                    normal: SIMD2(Float($0.normal.dx), Float($0.normal.dy)))
            },
            line: stroke.points.map { SIMD2(Float($0.x * longSide), Float($0.y * longSide)) },
            box: (Int(box.width), Int(box.height)))
    }

    /// Below ``BlemishHealRenderNode/minimumPixelRadius`` the averages round the
    /// edge fall together.
    static func drawn(_ stroke: RetouchStroke, longSide: Double) -> RetouchStroke {
        var drawn = stroke
        drawn.radius = max(BlemishHealRenderNode.minimumPixelRadius / longSide, stroke.radius)
        return drawn
    }

    private func outline(of stroke: RetouchStroke) -> [RetouchOutline.Sample] {
        let shape = Shape(points: stroke.points, radius: stroke.radius)
        lock.lock()
        let known = outlines[shape]
        lock.unlock()
        if let known { return known }
        let made = RetouchOutline.samples(of: stroke.points, radius: stroke.radius)
        lock.lock()
        if outlines.count >= 2 * RetouchStrokes.maximumCount { outlines.removeAll() }
        outlines[shape] = made
        lock.unlock()
        return made
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer,
        source: any MTLTexture,
        destination: any MTLTexture,
        request: RenderRequest
    ) throws {
        try RenderGraph.encodeCopy(
            into: commandBuffer, context: context, source: source, destination: destination)
        let (width, height) = (source.width, source.height)
        let longSide = Double(max(width, height))
        enum Step {
            case covers(Prepared)
            case frees(FlyawayPass.Plan)
        }
        let strokes = RetouchStrokes.read(request.editState).compactMap { stroke -> Step? in
            let drawn = Self.drawn(stroke, longSide: longSide)
            guard drawn.mode.needsSource else {
                return FlyawayPass.plan(drawn, width: width, height: height).map(Step.frees)
            }
            return Self.prepare(
                drawn, outline: outline(of: drawn), width: width, height: height
            ).map(Step.covers)
        }
        let boxes = strokes.map { step in
            switch step {
            case .covers(let stroke): stroke.box
            case .frees(let plan):
                (width: Int(plan.params.boxSize.x), height: Int(plan.params.boxSize.y))
            }
        }
        guard !strokes.isEmpty else { return }
        // What a stroke makes of its box, before it goes back into the picture.
        let patch = try SpikeTextureIO.makeTexture(
            width: boxes.map(\.width).max() ?? 1, height: boxes.map(\.height).max() ?? 1, device: context.device,
            pixelFormat: destination.pixelFormat, usage: [.shaderRead, .shaderWrite])
        for stroke in strokes {
            switch stroke {
            case .covers(let stroke):
                try encode(stroke, into: commandBuffer, picture: destination, patch: patch)
            case .frees(let plan):
                try flyaway.encode(plan, into: commandBuffer, picture: destination, patch: patch)
                putBack(
                    patch, into: commandBuffer, picture: destination, at: plan.params.box,
                    width: Int(plan.params.boxSize.x), height: Int(plan.params.boxSize.y))
            }
        }
    }

    private func encode(
        _ stroke: Prepared, into commandBuffer: any MTLCommandBuffer,
        picture: any MTLTexture, patch: any MTLTexture
    ) throws {
        var params = stroke.params
        let device = context.device
        let ringLength = MemoryLayout<SIMD4<Float>>.stride * stroke.samples.count
        guard
            let samples = device.makeBuffer(
                bytes: stroke.samples,
                length: MemoryLayout<RetouchSampleGPU>.stride * stroke.samples.count,
                options: .storageModeShared),
            let line = device.makeBuffer(
                bytes: stroke.line, length: MemoryLayout<SIMD2<Float>>.stride * stroke.line.count,
                options: .storageModeShared),
            let ring = device.makeBuffer(length: ringLength, options: .storageModePrivate),
            let seen = device.makeBuffer(length: ringLength, options: .storageModePrivate),
            let sides = device.makeBuffer(
                length: 2 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModePrivate)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: ringLength) }

        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        compute.setTexture(picture, index: 0)
        compute.setTexture(patch, index: 1)
        compute.setBytes(&params, length: MemoryLayout<RetouchParams>.stride, index: 0)
        compute.setBuffer(samples, offset: 0, index: 1)
        compute.setBuffer(ring, offset: 0, index: 2)
        compute.setBuffer(line, offset: 0, index: 3)
        compute.setBuffer(seen, offset: 0, index: 4)
        compute.setBuffer(sides, offset: 0, index: 5)
        compute.setComputePipelineState(ringPipeline)
        let perGroup = min(ringPipeline.maxTotalThreadsPerThreadgroup, 32)
        compute.dispatchThreadgroups(
            MTLSize(width: (stroke.samples.count + perGroup - 1) / perGroup, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: perGroup, height: 1, depth: 1))
        if params.keepsOutline != 0 {
            compute.setComputePipelineState(sidesPipeline)
            let one = MTLSize(width: 1, height: 1, depth: 1)
            compute.dispatchThreadgroups(one, threadsPerThreadgroup: one)
        }
        compute.setComputePipelineState(fillPipeline)
        let dispatch = MetalContext.threadgroups(
            forWidth: stroke.box.width, height: stroke.box.height, pipeline: fillPipeline)
        compute.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        compute.endEncoding()

        putBack(
            patch, into: commandBuffer, picture: picture, at: params.origin,
            width: stroke.box.width, height: stroke.box.height)
    }

    private func putBack(
        _ patch: any MTLTexture, into commandBuffer: any MTLCommandBuffer,
        picture: any MTLTexture, at origin: SIMD2<UInt32>, width: Int, height: Int
    ) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(
            from: patch, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: picture, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: Int(origin.x), y: Int(origin.y), z: 0))
        blit.endEncoding()
    }

    public func releaseIntermediates() {
        lock.lock()
        outlines.removeAll()
        lock.unlock()
    }
}

// MARK: - Shader structs
//
// Must match RetouchShaders.metal; `RetouchRenderNodeTests` pins the strides.

struct RetouchSampleGPU {
    var point: SIMD2<Float>
    var normal: SIMD2<Float>
}

struct RetouchParams {
    var size: SIMD2<UInt32>
    var origin: SIMD2<UInt32>
    var offset: SIMD2<Int32>
    var sampleCount: UInt32
    var pointCount: UInt32
    var radius: Float
    var feather: Float
    var opacity: Float
    var blends: UInt32
    var keepsOutline: UInt32
    /// `uint3`, sixteen bytes and aligned to them, in the shader.
    var pad = SIMD3<UInt32>()
}
