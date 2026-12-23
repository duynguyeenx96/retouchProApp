import CoreGraphics
import Foundation
import Metal
import RPCore

/// The skin area as the user corrected it with "Thêm vùng da" / "Bớt vùng da"
/// (docs/ADR-0039): what is painted wins over what was found, the later stroke
/// over the earlier one.
public struct SkinRegionCoverage: Sendable {
    /// Skin, whatever was found there.
    public var added: ManualMaskCoverage
    /// Not skin.
    public var removed: ManualMaskCoverage
    /// Stands in for the face width, in pixels of the picture, on a photo in
    /// which nothing was found.
    public var faceWidth: CGFloat
}

/// Paints a ``SkinRegionCoverage``: the strokes once as they are and once with
/// adding and removing swapped.
public final class SkinRegionSession: @unchecked Sendable {
    private let added: ManualMaskSession
    private let removed: ManualMaskSession
    private let lock = NSLock()
    private var width: CGFloat = 0

    public init(context: MetalContext, width: Int, height: Int) throws {
        added = try ManualMaskSession(context: context, width: width, height: height)
        removed = try ManualMaskSession(context: context, width: width, height: height)
    }

    public var pixelSize: CGSize { CGSize(width: added.width, height: added.height) }
    public var isEmpty: Bool { added.isEmpty }
    public var strokes: [BrushStroke] { added.strokes }

    /// `nil` while nothing is painted: the area is the one that was found.
    public var coverage: SkinRegionCoverage? {
        guard !isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return SkinRegionCoverage(
            added: added.coverage, removed: removed.coverage, faceWidth: width)
    }

    public func beginStroke(
        radius: Double, hardness: Double, flow: Double, mode: BrushMode, at point: BrushPoint
    ) {
        added.beginStroke(radius: radius, hardness: hardness, flow: flow, mode: mode, at: point)
        removed.beginStroke(
            radius: radius, hardness: hardness, flow: flow, mode: mode.opposite, at: point)
        if strokes.isEmpty {
            measure([BrushStroke(radius: radius, hardness: hardness, flow: flow, mode: mode, points: [point])])
        }
    }

    public func extendStroke(to point: BrushPoint) {
        added.extendStroke(to: point)
        removed.extendStroke(to: point)
    }

    @discardableResult
    public func endStroke() -> BrushStroke? {
        removed.endStroke()
        let finished = added.endStroke()
        measure(strokes)
        return finished
    }

    public func cancelStroke() {
        added.cancelStroke()
        removed.cancelStroke()
    }

    public func replaceStrokes(_ strokes: [BrushStroke]) throws {
        try added.replaceStrokes(strokes)
        try removed.replaceStrokes(
            strokes.map {
                var stroke = $0
                stroke.mode = $0.mode.opposite
                return stroke
            })
        measure(strokes)
    }

    /// The stored strokes at the size of an export, or of a search.
    public static func rasterize(
        _ strokes: [ManualMaskStroke], width: Int, height: Int, context: MetalContext
    ) throws -> SkinRegionCoverage? {
        let session = try SkinRegionSession(context: context, width: width, height: height)
        let size = CGSize(width: width, height: height)
        try session.replaceStrokes(strokes.map { BrushStroke($0, imageSize: size) })
        return session.coverage
    }

    private func measure(_ strokes: [BrushStroke]) {
        let estimate = Self.faceWidth(of: strokes, in: pixelSize)
        lock.lock()
        width = estimate
        lock.unlock()
    }

    /// Someone who paints skin in by hand paints about one face, or a part of it.
    static func faceWidth(of strokes: [BrushStroke], in size: CGSize) -> CGFloat {
        var area = CGRect.null
        for stroke in strokes where stroke.mode == .add {
            for point in stroke.points {
                area = area.union(
                    CGRect(origin: point.location, size: .zero)
                        .insetBy(dx: -stroke.radius, dy: -stroke.radius))
            }
        }
        area = area.intersection(CGRect(origin: .zero, size: size))
        guard !area.isEmpty else { return max(size.width, size.height) / 4 }
        return max(16, (area.width * area.height).squareRoot())
    }
}

extension BrushMode {
    var opposite: BrushMode { self == .add ? .subtract : .add }
}

extension SkinRegionCoverage {
    /// The two layers on the CPU, for the search for pimples, in the pixels of a
    /// picture `scale` times as large.
    public func masks(scale: CGFloat) throws -> (added: RenderMask, removed: RenderMask) {
        func mask(_ coverage: ManualMaskCoverage) throws -> RenderMask {
            RenderMask(
                width: coverage.width, height: coverage.height, values: try coverage.readValues(),
                maskToImage: CGAffineTransform(scaleX: scale, y: scale))
        }
        return (try mask(added), try mask(removed))
    }
}

/// Must match `SkinRegionParams` in SkinToneShaders.metal.
struct SkinRegionParams {
    var size: SIMD2<UInt32>
    var found: UInt32
}
