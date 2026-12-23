import CoreGraphics
import Foundation
import Metal
import RPCore

/// What "Cọ da" painted, one coverage per kind of retouching (docs/ADR-0040).
/// Unlike a slider it needs no face and no skin found: it works where it passed.
public struct SkinPaintCoverage: Sendable {
    public var layers: [ManualMaskStroke.Target: ManualMaskCoverage]
    /// Wider round the strokes of the two brushes that need to see the healthy
    /// skin beside them.
    public var around: ManualMaskCoverage?

    public func has(_ target: ManualMaskStroke.Target) -> Bool { layers[target] != nil }
    var needsTone: Bool { has(.redness) || has(.evenTone) }

    /// The shader's bits, in the order of ``ManualMaskStroke/Target/retouching``.
    var bits: UInt32 {
        ManualMaskStroke.Target.retouching.enumerated().reduce(0) {
            has($1.element) ? $0 | (1 << UInt32($1.offset)) : $0
        }
    }

    /// Longest side a coverage is painted at. A brush has soft edges, and at the
    /// full size of a RAW five of them would take more memory than the photo.
    static let maximumSide = 4096

    /// The stored strokes for a render of `width` × `height`.
    public static func rasterize(
        _ strokes: [ManualMaskStroke], width: Int, height: Int, context: MetalContext
    ) throws -> SkinPaintCoverage? {
        let scale = min(1, Double(maximumSide) / Double(max(width, height, 1)))
        let session = SkinPaintSession(
            context: context, width: max(1, Int((Double(width) * scale).rounded())),
            height: max(1, Int((Double(height) * scale).rounded())))
        try session.replaceStrokes(strokes)
        return session.coverage
    }
}

/// Paints a ``SkinPaintCoverage``. Layers are made when first painted.
public final class SkinPaintSession: @unchecked Sendable {
    /// How much wider than the stroke the skin beside it is looked at.
    static let surroundings = 3.0

    private let context: MetalContext
    private let width: Int
    private let height: Int
    private let lock = NSLock()
    private var layers: [ManualMaskStroke.Target: ManualMaskSession] = [:]
    private var around: ManualMaskSession?
    private var stored: [ManualMaskStroke] = []
    private var active: ManualMaskStroke.Target?

    public init(context: MetalContext, width: Int, height: Int) {
        self.context = context
        self.width = width
        self.height = height
    }

    public var pixelSize: CGSize { CGSize(width: width, height: height) }

    /// `nil` while nothing is painted.
    public var coverage: SkinPaintCoverage? {
        lock.lock()
        defer { lock.unlock() }
        let painted = layers.filter { !$0.value.isEmpty }
        guard !painted.isEmpty else { return nil }
        return SkinPaintCoverage(
            layers: painted.mapValues(\.coverage),
            around: around.flatMap { $0.isEmpty ? nil : $0.coverage })
    }

    /// - Parameter stroke: with its first point, in this session's pixels.
    public func beginStroke(_ stroke: BrushStroke, painting target: ManualMaskStroke.Target) throws {
        guard let point = stroke.points.first else { return }
        lock.lock()
        defer { lock.unlock() }
        let layer = try self.layer(target)
        active = target
        layer.beginStroke(
            radius: stroke.radius, hardness: stroke.hardness, flow: stroke.flow, mode: stroke.mode,
            at: point)
        if Self.looksAround(target, stroke.mode) {
            let wide = Self.widened(stroke)
            try aroundLayer().beginStroke(
                radius: wide.radius, hardness: wide.hardness, flow: wide.flow, at: point)
        }
    }

    public func extendStroke(to point: BrushPoint) {
        lock.lock()
        defer { lock.unlock() }
        guard let active else { return }
        layers[active]?.extendStroke(to: point)
        around?.extendStroke(to: point)
    }

    /// The finished stroke, in this session's pixels, and its brush.
    public func endStroke() -> (stroke: BrushStroke, target: ManualMaskStroke.Target)? {
        lock.lock()
        defer { lock.unlock() }
        guard let active else { return nil }
        self.active = nil
        around?.endStroke()
        guard let finished = layers[active]?.endStroke() else { return nil }
        stored.append(finished.normalized(imageSize: pixelSize, target: active))
        return (finished, active)
    }

    /// Undo, redo, another photo. Only the layers that changed are painted again.
    public func replaceStrokes(_ strokes: [ManualMaskStroke]) throws {
        let strokes = strokes.filter(\.target.retouches)
        lock.lock()
        defer { lock.unlock() }
        guard strokes != stored else { return }
        let old = stored
        stored = strokes
        active = nil
        for target in ManualMaskStroke.Target.retouching {
            let mine = strokes.painting(target)
            guard mine != old.painting(target) else { continue }
            guard !mine.isEmpty else {
                layers[target] = nil
                continue
            }
            try layer(target).replaceStrokes(mine.map { BrushStroke($0, imageSize: pixelSize) })
        }
        let looking = strokes.map { BrushStroke($0, imageSize: pixelSize) }.enumerated()
            .filter { Self.looksAround(strokes[$0.offset].target, $0.element.mode) }
            .map { Self.widened($0.element) }
        if looking.isEmpty {
            around = nil
        } else if looking != around?.strokes {
            try aroundLayer().replaceStrokes(looking)
        }
    }

    private func layer(_ target: ManualMaskStroke.Target) throws -> ManualMaskSession {
        if let layer = layers[target] { return layer }
        let made = try ManualMaskSession(
            context: context, width: width, height: height, buildsUp: true)
        layers[target] = made
        return made
    }

    private func aroundLayer() throws -> ManualMaskSession {
        if let around { return around }
        let made = try ManualMaskSession(context: context, width: width, height: height)
        around = made
        return made
    }

    private static func looksAround(
        _ target: ManualMaskStroke.Target, _ mode: BrushMode
    ) -> Bool {
        (target == .redness || target == .evenTone) && mode == .add
    }

    private static func widened(_ stroke: BrushStroke) -> BrushStroke {
        BrushStroke(
            radius: stroke.radius * surroundings, hardness: 0.5, flow: 1, points: stroke.points)
    }
}

/// The part of the skin's detail that is coarser than pores: what "Cọ da · Mịn
/// da" takes out, so that pores stay however often it passes.
///
/// It is smooth, so it is worked out on a grid on which its blur is two pixels
/// wide, whatever the photo's size.
final class SkinBandLayer: @unchecked Sendable {
    /// Coarser than this share of the face's width counts as unevenness.
    static let poreSize: CGFloat = 0.004

    private let context: MetalContext
    private let lock = NSLock()
    private var textures: [any MTLTexture] = []

    init(context: MetalContext) { self.context = context }

    static func prewarm(context: MetalContext) throws {
        _ = try context.computePipeline("rp_skin_band_down")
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

    func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture, base: any MTLTexture,
        faceWidth: CGFloat
    ) throws -> any MTLTexture {
        // Never finer than a pixel: on a small face the pixels are the pores.
        let sigma = max(1, Self.poreSize * faceWidth)
        let scale = min(1, 2 / sigma)
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        let (band, scratch) = try pair(width: width, height: height)
        var params = SkinToneParams(
            size: SIMD2(UInt32(width), UInt32(height)),
            fullSize: SIMD2(UInt32(source.width), UInt32(source.height)))
        params.sigma = Float(sigma * scale)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw MetalContext.Failure.noCommandQueue
        }
        defer { encoder.endEncoding() }
        func run(_ function: String, _ textures: [any MTLTexture]) throws {
            let pipeline = try context.computePipeline(function)
            encoder.setComputePipelineState(pipeline)
            for (index, texture) in textures.enumerated() {
                encoder.setTexture(texture, index: index)
            }
            encoder.setBytes(&params, length: MemoryLayout<SkinToneParams>.stride, index: 0)
            let size = MetalContext.threadgroups(forWidth: width, height: height, pipeline: pipeline)
            encoder.dispatchThreadgroups(
                size.threadgroups, threadsPerThreadgroup: size.threadsPerThreadgroup)
        }
        try run("rp_skin_band_down", [source, base, band])
        params.direction = SIMD2(1, 0)
        try run("rp_tone_blur", [band, scratch])
        params.direction = SIMD2(0, 1)
        try run("rp_tone_blur", [scratch, band])
        return band
    }

    private func pair(width: Int, height: Int) throws -> (any MTLTexture, any MTLTexture) {
        lock.lock()
        defer { lock.unlock() }
        if textures.first?.width != width || textures.first?.height != height {
            textures = []
            textures = try (0..<2).map { _ in
                try SpikeTextureIO.makeTexture(
                    width: width, height: height, device: context.device,
                    pixelFormat: .rgba16Float, usage: [.shaderRead, .shaderWrite])
            }
        }
        return (textures[0], textures[1])
    }
}
