import CoreGraphics
import Foundation
import RPCore

/// Where a deleted object is, and how much around it is looked at to fill its place.
struct EraseGeometry {
    /// Past the edge that was found: hair, a soft edge, the glow of a bright shirt. Of the
    /// photo's longer side.
    static let margin = 0.0065
    /// The piece of the photo against the object in it. Wider gives the model less detail,
    /// narrower less to go by.
    static let surroundings = 1.4
    /// A small object is seen with this many pixels of the photo around it.
    static let leastSide: CGFloat = 640

    let object: ErasedObject
    /// The piece that is filled, in the photo's pixels.
    let piece: CGRect
    /// How far past the edge to go, in the photo's pixels.
    private(set) var margin: CGFloat

    init?(_ object: ErasedObject, size: CGSize) {
        guard let box = Self.box(object.outline), size.width >= 16, size.height >= 16 else { return nil }
        margin = max(3, max(size.width, size.height) * Self.margin)
        let whole = CGRect(origin: .zero, size: size)
        let around = CGRect(
            x: box.minX * size.width, y: box.minY * size.height,
            width: box.width * size.width, height: box.height * size.height
        ).insetBy(dx: -margin, dy: -margin).intersection(whole)
        guard !around.isEmpty else { return nil }
        let side = max(Self.leastSide, max(around.width, around.height) * Self.surroundings)
        // Against the edge of the photo the piece moves inwards, so it stays full.
        func start(_ middle: CGFloat, _ length: CGFloat, _ limit: CGFloat) -> CGFloat {
            min(max(0, middle - length / 2), limit - length).rounded()
        }
        let (width, height) = (min(side, size.width).rounded(), min(side, size.height).rounded())
        piece = CGRect(
            x: start(around.midX, width, size.width), y: start(around.midY, height, size.height),
            width: width, height: height)
        self.object = object
    }

    static func box(_ outline: [[CGPoint]]) -> CGRect? {
        let points = outline.joined()
        guard let first = points.first else { return nil }
        let box = points.reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
        return box.width > 0 && box.height > 0 ? box : nil
    }

    /// The object over the whole photo, `side` pixels square.
    static func whole(_ object: ErasedObject, side: Int) -> [UInt8] {
        var geometry = EraseGeometry(whole: object)
        geometry.margin = margin
        return geometry.hole(side: side, size: CGSize(width: 1, height: 1), least: 1)
    }

    private init(whole object: ErasedObject) {
        self.object = object
        piece = CGRect(x: 0, y: 0, width: 1, height: 1)
        margin = 0
    }

    /// 255 in the object and up to `grown` of ``margin`` past its edge, over the piece
    /// drawn `side` pixels square.
    func hole(side: Int, size: CGSize, grown: CGFloat = 1, least: CGFloat = 6) -> [UInt8] {
        let path = CGMutablePath()
        for line in object.outline where line.count > 2 {
            path.addLines(
                between: line.map {
                    CGPoint(
                        x: ($0.x * size.width - piece.minX) / piece.width * CGFloat(side),
                        // Core Graphics counts from the bottom.
                        y: (1 - ($0.y * size.height - piece.minY) / piece.height) * CGFloat(side))
                })
            path.closeSubpath()
        }
        // Not less than the model can tell from an edge of the object.
        let past = max(least, margin / min(piece.width, piece.height) * CGFloat(side)) * grown
        var bytes = [UInt8](repeating: 0, count: side * side)
        bytes.withUnsafeMutableBytes { raw in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(2 * past)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
        }
        return bytes
    }
}

/// Everything that was deleted from a photo, for what must no longer happen there.
public struct ErasedArea: Sendable, Equatable {
    public let outlines: [[[CGPoint]]]
    private let mask: [UInt8]
    static let side = 512

    /// `nil` when nothing was deleted.
    public init?(_ state: EditState) {
        let objects = state.erasedObjects
        guard !objects.isEmpty else { return nil }
        outlines = objects.map(\.outline)
        var all = [UInt8](repeating: 0, count: Self.side * Self.side)
        for object in objects {
            // As far as the fill reaches, or a rim of the object's old mask stays round it.
            let one = EraseGeometry.whole(object, side: Self.side)
            for i in all.indices where one[i] > all[i] { all[i] = one[i] }
        }
        mask = all
    }

    /// 0…1 at a point given 0–1 across and down.
    public func covers(_ point: CGPoint) -> Double {
        let x = min(max(Int(point.x * CGFloat(Self.side)), 0), Self.side - 1)
        let y = min(max(Int(point.y * CGFloat(Self.side)), 0), Self.side - 1)
        return Double(mask[y * Self.side + x]) / 255
    }

    /// How much of `box`, in 0–1 of the photo, was deleted.
    public func share(of box: CGRect) -> Double {
        var sum = 0.0
        for y in 0..<8 {
            for x in 0..<8 {
                sum += covers(
                    CGPoint(
                        x: box.minX + (CGFloat(x) + 0.5) / 8 * box.width,
                        y: box.minY + (CGFloat(y) + 0.5) / 8 * box.height))
            }
        }
        return sum / 64
    }

    /// `region` without what was deleted.
    public func removed(from region: RenderMask, imageSize: CGSize) -> RenderMask {
        var region = region
        let t = region.maskToImage
        for y in 0..<region.height {
            for x in 0..<region.width where region.values[y * region.width + x] > 0 {
                let at = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(t)
                let gone = covers(CGPoint(x: at.x / imageSize.width, y: at.y / imageSize.height))
                if gone > 0 {
                    let i = y * region.width + x
                    region.values[i] = UInt8(Double(region.values[i]) * (1 - gone))
                }
            }
        }
        return region
    }
}
