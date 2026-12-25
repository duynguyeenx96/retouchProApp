import CoreGraphics
import Foundation
import Metal
import RPCore

/// "Trang điểm": more of the makeup that is already there (docs/ADR-0059).
///
/// Bare skin of the same face says what its colour is without makeup; the lips, cheeks
/// and eyelids are compared with that, and the difference grows. Before the warp, so
/// the face mesh still fits the picture.
///
/// Pixels no slider reaches are copied. Gated by `RPEngineFeatureFlags.makeupSliders`.
public final class MakeupRenderNode: RenderNode, @unchecked Sendable {
    public let name = "makeup"
    public let stage = RenderStage.makeup

    public static let maskKinds: Set<RenderMaskKind> = [.skin, .eyes, .brows, .lips]

    private static let kernels = [
        "rp_makeup_gather", "rp_makeup_histogram", "rp_makeup_median", "rp_makeup_layers",
        "rp_makeup_blur", "rp_makeup_fields", "rp_makeup_composite", "rp_makeup_tint",
    ]
    static let binCount = 512
    /// Sigmas of the two averages, in face widths.
    static let wideSigma = 0.03
    static let closeSigma = 0.007

    private let context: MetalContext
    private let lock = NSLock()
    private var drawn: [Drawn] = []
    private var scratch: [any MTLTexture] = []
    private var bins: (any MTLBuffer)?

    /// The maps of one face, which only its mesh and masks decide.
    private struct Drawn {
        let face: FaceRenderInput
        let map: MakeupMap
        let first: any MTLTexture
        let second: any MTLTexture
        let skin: any MTLBuffer
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.makeupSliders else {
            throw RPEngineFeatureDisabled(feature: "makeupSliders")
        }
        self.context = context
    }

    public func prewarm() throws {
        for kernel in Self.kernels + ["rp_render_copy"] {
            _ = try context.computePipeline(kernel)
        }
    }

    private static func usable(_ faces: [FaceRenderInput]) -> [FaceRenderInput] {
        faces.filter { !$0.isSkinOnly && $0.landmarks.count >= 468 }
    }

    public func isActive(for request: RenderRequest) -> Bool {
        (request.showsMakeupArea || !MakeupSliders(request.editState).isIdentity)
            && !Self.usable(request.faces).isEmpty
    }

    public func releaseIntermediates() {
        lock.lock()
        defer { lock.unlock() }
        drawn = []
        scratch = []
        bins = nil
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        try RenderGraph.encodeCopy(
            into: commandBuffer, context: context, source: source, destination: destination)
        let sliders = MakeupSliders(request.editState)
        guard request.showsMakeupArea || !sliders.isIdentity else { return }
        lock.lock()
        defer { lock.unlock() }
        let faces = try maps(for: Self.usable(request.faces))
        guard !faces.isEmpty else { return }
        let textures = try scratchTextures()
        let bins = try histogram()
        for face in faces {
            try encode(
                face, sliders, tints: request.showsMakeupArea, into: commandBuffer, source: source,
                destination: destination, textures: textures, bins: bins)
        }
    }

    private func encode(
        _ face: Drawn, _ sliders: MakeupSliders, tints: Bool,
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, textures: [any MTLTexture], bins: any MTLBuffer
    ) throws {
        let (width, height) = (MakeupMap.width, MakeupMap.height)
        let corners = CGRect(x: 0, y: 0, width: width, height: height).applying(face.map.toImage)
        let box = corners.integral.intersection(
            CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard box.width >= 1, box.height >= 1,
            let compute = commandBuffer.makeComputeCommandEncoder()
        else { return }
        defer { compute.endEncoding() }
        func row(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat) -> SIMD4<Float> {
            SIMD4(Float(a), Float(b), Float(c), 0)
        }
        let (there, back) = (face.map.toImage, face.map.toImage.inverted())
        let pixel = Double(face.face.faceWidth) / MakeupMap.faceWidth
        var params = MakeupParams(
            toImage0: row(there.a, there.c, there.tx), toImage1: row(there.b, there.d, there.ty),
            toMap0: row(back.a, back.c, back.tx), toMap1: row(back.b, back.d, back.ty),
            size: SIMD2(UInt32(source.width), UInt32(source.height)),
            origin: SIMD2(UInt32(box.minX), UInt32(box.minY)),
            mapSize: SIMD2(UInt32(width), UInt32(height)),
            taps: UInt32(min(8, max(1, pixel.rounded(.up)))),
            lips: Float(sliders.lips / 100), blush: Float(sliders.blush / 100),
            eyes: Float(sliders.eyes / 100))
        let (gathered, wide, close, spare) = (textures[0], textures[1], textures[2], textures[3])
        let (colour, parts, rest) = (textures[4], textures[5], textures[6])

        func run(
            _ kernel: String, _ bound: [(any MTLTexture)?], width: Int, height: Int
        ) throws {
            let pipeline = try context.computePipeline(kernel)
            compute.setComputePipelineState(pipeline)
            for (index, texture) in bound.enumerated() where texture != nil {
                compute.setTexture(texture, index: index)
            }
            compute.setBytes(&params, length: MemoryLayout<MakeupParams>.stride, index: 0)
            compute.setBuffer(bins, offset: 0, index: 1)
            compute.setBuffer(face.skin, offset: 0, index: 2)
            let dispatch = MetalContext.threadgroups(
                forWidth: width, height: height, pipeline: pipeline)
            compute.dispatchThreadgroups(
                dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        }
        func blur(_ texture: any MTLTexture, sigma: Double) throws {
            let pipeline = try context.computePipeline("rp_makeup_blur")
            compute.setComputePipelineState(pipeline)
            let pixels = sigma * MakeupMap.faceWidth
            for (from, to, step) in [
                (texture, spare, SIMD2<Int32>(1, 0)), (spare, texture, SIMD2<Int32>(0, 1)),
            ] {
                var blur = MakeupBlurParams(
                    step: step, sigma: Float(pixels), radius: Int32((3 * pixels).rounded(.up)))
                compute.setTexture(from, index: 0)
                compute.setTexture(to, index: 1)
                compute.setBytes(&blur, length: MemoryLayout<MakeupBlurParams>.stride, index: 0)
                let dispatch = MetalContext.threadgroups(
                    forWidth: width, height: height, pipeline: pipeline)
                compute.dispatchThreadgroups(
                    dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
            }
        }

        try run("rp_makeup_gather", [source, gathered], width: width, height: height)
        try run("rp_makeup_histogram", [gathered, face.first], width: width, height: height)
        try run("rp_makeup_median", [], width: 1, height: 1)
        try run("rp_makeup_layers", [gathered, face.first, wide, close], width: width, height: height)
        try blur(wide, sigma: Self.wideSigma)
        try blur(close, sigma: Self.closeSigma)
        try run(
            "rp_makeup_fields", [wide, close, face.first, face.second, colour, parts, rest],
            width: width, height: height)
        try run(
            tints ? "rp_makeup_tint" : "rp_makeup_composite",
            [source, colour, parts, rest, destination], width: Int(box.width),
            height: Int(box.height))
    }

    // MARK: - Resources

    private func maps(for faces: [FaceRenderInput]) throws -> [Drawn] {
        if drawn.map(\.face) == faces { return drawn }
        let known = drawn
        drawn = try faces.compactMap { face in
            if let same = known.first(where: { $0.face == face }) { return same }
            guard let map = MakeupMap(face) else { return nil }
            guard
                let skin = context.device.makeBuffer(
                    length: MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
            else { throw MetalContext.Failure.cannotMakeBuffer(bytes: 16) }
            return Drawn(
                face: face, map: map, first: try texture(map.first),
                second: try texture(map.second), skin: skin)
        }
        return drawn
    }

    private func texture(_ bytes: [UInt8]) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: MakeupMap.width, height: MakeupMap.height,
            mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let made = context.device.makeTexture(descriptor: descriptor) else {
            throw RenderGraphError.cannotAllocate(bytes: bytes.count)
        }
        bytes.withUnsafeBytes {
            made.replace(
                region: MTLRegionMake2D(0, 0, MakeupMap.width, MakeupMap.height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 4 * MakeupMap.width)
        }
        return made
    }

    private func scratchTextures() throws -> [any MTLTexture] {
        if scratch.isEmpty {
            scratch = try (0..<7).map { _ in
                try SpikeTextureIO.makeTexture(
                    width: MakeupMap.width, height: MakeupMap.height, device: context.device,
                    pixelFormat: .rgba16Float, usage: [.shaderRead, .shaderWrite])
            }
        }
        return scratch
    }

    private func histogram() throws -> any MTLBuffer {
        if let bins { return bins }
        let length = 2 * Self.binCount * MemoryLayout<UInt32>.stride
        guard let made = context.device.makeBuffer(length: length, options: .storageModeShared)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: length) }
        memset(made.contents(), 0, length)
        bins = made
        return made
    }

    /// The bare-skin colour of each face of the last finished render, for the tests.
    func debugSkin() -> [SIMD4<Float>] {
        lock.lock()
        defer { lock.unlock() }
        return drawn.map { $0.skin.contents().load(as: SIMD4<Float>.self) }
    }
}

// MARK: - Shader structs
//
// Must match MakeupShaders.metal; `MakeupRenderNodeTests` pins the strides.

struct MakeupParams {
    var toImage0: SIMD4<Float>
    var toImage1: SIMD4<Float>
    var toMap0: SIMD4<Float>
    var toMap1: SIMD4<Float>
    var size: SIMD2<UInt32>
    var origin: SIMD2<UInt32>
    var mapSize: SIMD2<UInt32>
    var taps: UInt32
    var lips: Float
    var blush: Float
    var eyes: Float
    var pad = SIMD2<UInt32>()
}

struct MakeupBlurParams {
    var step: SIMD2<Int32>
    var sigma: Float
    var radius: Int32
}
