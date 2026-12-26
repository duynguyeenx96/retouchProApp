import CoreGraphics
import Foundation
import RPCore

/// Finds what somebody means by a line drawn round it, or by a click on it (docs/ADR-0066).
public enum ObjectPicker {
    /// The line need not be drawn with care: this much of the thing inside it will do.
    static let enough = 0.6
    /// Of the longer side.
    static let gridSide = 1024

    /// - Parameters:
    ///   - lasso: 0–1 across and down.
    ///   - masks: people and things found in the photo.
    /// - Returns: everything the line goes round, or `nil` when it goes round nothing known.
    public static func inside(
        _ lasso: [CGPoint], of masks: [RenderMask], imageSize: CGSize
    ) -> RenderMask? {
        let grid = grid(imageSize)
        guard let area = MaskOutline.filled([lasso], width: grid.width, height: grid.height) else {
            return nil
        }
        let wide = area.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }
        return joined(masks, imageSize) { plane in
            var (inside, all) = (0, 0)
            for i in plane.indices where plane[i] > 127 {
                all += 1
                if area[i] > 127 { inside += 1 }
            }
            // A speck in a large lasso is not what it was drawn for.
            return Double(inside) >= enough * Double(all) && inside * 50 > wide
        }
    }

    /// The smallest thing under `point`.
    public static func at(_ point: CGPoint, of masks: [RenderMask], imageSize: CGSize) -> RenderMask? {
        let grid = grid(imageSize)
        let x = min(max(Int(point.x * CGFloat(grid.width)), 0), grid.width - 1)
        let y = min(max(Int(point.y * CGFloat(grid.height)), 0), grid.height - 1)
        let hit = masks.map { sampled($0, grid, imageSize) }.filter { $0[y * grid.width + x] > 127 }
        let size = { (plane: [UInt8]) in plane.reduce(0) { $0 + ($1 > 127 ? 1 : 0) } }
        return hit.min { size($0) < size($1) }.map { mask($0, grid, imageSize) }
    }

    /// The inside of a line as a mask, for what no model knows.
    public static func area(of lasso: [CGPoint], imageSize: CGSize) -> RenderMask? {
        let grid = grid(imageSize)
        return MaskOutline.filled([lasso], width: grid.width, height: grid.height)
            .map { mask($0, grid, imageSize) }
    }

    /// Both together. They must come from here, for the same photo.
    public static func union(_ a: RenderMask?, _ b: RenderMask?) -> RenderMask? {
        guard var a else { return b }
        guard let b, a.values.count == b.values.count else { return a }
        for i in a.values.indices where b.values[i] > a.values[i] { a.values[i] = b.values[i] }
        return a
    }

    /// `b` without `a`; `nil` when nothing is left.
    public static func without(_ a: RenderMask?, in b: RenderMask?) -> RenderMask? {
        guard var b, let a, a.values.count == b.values.count else { return b }
        for i in b.values.indices where a.values[i] > 127 { b.values[i] = 0 }
        return b.values.contains { $0 > 127 } ? b : nil
    }

    private static func grid(_ size: CGSize) -> (width: Int, height: Int) {
        let scale = min(1, Double(gridSide) / max(size.width, size.height, 1))
        return (max(1, Int(size.width * scale)), max(1, Int(size.height * scale)))
    }

    private static func mask(
        _ values: [UInt8], _ grid: (width: Int, height: Int), _ size: CGSize
    ) -> RenderMask {
        RenderMask(
            width: grid.width, height: grid.height, values: values,
            maskToImage: CGAffineTransform(
                scaleX: size.width / CGFloat(grid.width), y: size.height / CGFloat(grid.height)))
    }

    private static func joined(
        _ masks: [RenderMask], _ size: CGSize, _ takes: ([UInt8]) -> Bool
    ) -> RenderMask? {
        let grid = grid(size)
        return masks.map { sampled($0, grid, size) }.filter(takes)
            .reduce(nil) { union($0, mask($1, grid, size)) }
    }

    private static func sampled(
        _ mask: RenderMask, _ grid: (width: Int, height: Int), _ size: CGSize
    ) -> [UInt8] {
        let t = CGAffineTransform(
            scaleX: size.width / CGFloat(grid.width), y: size.height / CGFloat(grid.height)
        ).concatenating(mask.imageToMask)
        var out = [UInt8](repeating: 0, count: grid.width * grid.height)
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let at = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(t)
                let (u, v) = (Int(at.x), Int(at.y))
                guard at.x >= 0, at.y >= 0, u < mask.width, v < mask.height else { continue }
                out[y * grid.width + x] = mask.values[v * mask.width + u]
            }
        }
        return out
    }
}
