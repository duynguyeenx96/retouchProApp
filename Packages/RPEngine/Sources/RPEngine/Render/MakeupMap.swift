import CoreGraphics
import Foundation

/// Where makeup can be on one face, drawn once from the face mesh and cut back to what
/// the parsing masks agree is face: hair, a hand or glasses in front of it are left out
/// (docs/ADR-0059).
///
/// The map stands upright on the line between the eyes and always holds the face
/// ``faceWidth`` pixels wide, so a preview and an export find the same.
struct MakeupMap: Sendable {
    static let width = 448
    static let height = 512
    /// Pixels of the map per face width.
    static let faceWidth = 320.0

    /// Map pixels to picture pixels.
    let toImage: CGAffineTransform
    /// r bare skin the makeup is compared with, g lips, b where blush is looked for,
    /// a how much of what is found there counts.
    let first: [UInt8]
    /// r eyelids, g lashes and liner, b the eye itself, a brows.
    let second: [UInt8]

    /// `nil` for a face without a whole mesh.
    init?(_ face: FaceRenderInput) {
        let points = face.landmarks
        guard points.count >= 468, face.faceWidth > 0, face.faceWidth.isFinite else { return nil }
        let (left, right) = (points[33], points[263])
        let angle = atan2(right.y - left.y, right.x - left.x)
        let turn = CGAffineTransform(rotationAngle: -angle)
        let oval = Self.bounds(Mesh.oval.map { points[$0].applying(turn) })
        guard !oval.isNull, oval.width.isFinite, oval.height.isFinite else { return nil }
        let scale = Self.faceWidth / face.faceWidth
        let toMap = turn
            .concatenating(CGAffineTransform(translationX: -oval.midX, y: -oval.midY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(
                CGAffineTransform(
                    translationX: Double(Self.width) / 2, y: Double(Self.height) / 2))
        toImage = toMap.inverted()

        let drawing = Drawing(points: points.map { $0.applying(toMap) })
        let lips = [Shape(Mesh.lips)]
        let eyes = Mesh.eyes.map { Shape($0) }
        let brows = Mesh.brows.map { Shape($0, isHull: true) }
        let lids = Mesh.lids.map { Shape($0) }
        let ovalShape = [Shape(Mesh.oval)]
        let nose = [Shape(Mesh.nose, isHull: true)]

        let toImage = self.toImage
        func coverage(_ kinds: [RenderMaskKind]) -> [Float]? {
            let masks = kinds.compactMap { face.masks[$0] }
            return masks.isEmpty ? nil : Self.sample(masks, from: toImage)
        }
        let skin = coverage([.skin])
        let front = skin == nil ? nil : coverage([.skin, .eyes, .brows])
        let mouth = coverage([.lips])

        let bare = drawing.fill(
            [(ovalShape, 0)], minus: [(lips + eyes + brows + lids, 0.03)])
        let lip = Self.blurred(drawing.fill([(lips, 0.012)]), 0.006)
        let cheeks = Self.times(
            drawing.fill([(ovalShape, -0.03)], minus: [(lips + eyes + brows + nose, 0.012)]), skin)
        var blush = Self.blurred(cheeks, 0.025)
        let eyeTop = min(drawing.points[159].y, drawing.points[386].y)
        let mouthLine = (drawing.points[61].y + drawing.points[291].y) / 2
        let unit = Self.faceWidth
        for y in 0..<Self.height {
            let at = Double(y) + 0.5
            let band =
                Self.step(eyeTop - 0.02 * unit, eyeTop + 0.08 * unit, at)
                * (1 - Self.step(mouthLine - 0.05 * unit, mouthLine + 0.12 * unit, at))
            for x in 0..<Self.width { blush[y * Self.width + x] *= Float(band) }
        }
        let eye = Self.blurred(drawing.fill([(eyes, 0)]), 0.004)
        let browEdge = Self.blurred(drawing.fill([(brows, 0)]), 0.01)
        var lid = Self.blurred(drawing.fill([(lids, 0)], minus: [(eyes, 0.004), (brows, 0)]), 0.012)
        var lash = Self.blurred(drawing.fill([(lids + eyes, 0.015)]), 0.015)
        for i in lid.indices {
            lid[i] *= 1 - eye[i]
            lash[i] *= 1 - browEdge[i]
        }
        let brow = Self.blurred(drawing.fill([(brows, 0)]), 0.012)
        first = Self.packed(Self.times(bare, skin), Self.times(lip, mouth), cheeks, blush)
        second = Self.packed(
            Self.times(lid, front), Self.times(lash, front), eye, Self.times(brow, front))
    }

    // MARK: - Drawing

    private enum Mesh {
        static let oval = [
            10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377,
            152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109,
        ]
        static let lips = [
            61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40, 185,
        ]
        static let eyes = [
            [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246],
            [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466],
        ]
        static let brows = [
            [70, 63, 105, 66, 107, 55, 65, 52, 53, 46],
            [300, 293, 334, 296, 336, 285, 295, 282, 283, 276],
        ]
        /// From under the brow to the lashes below the eye.
        static let lids = [
            [46, 53, 52, 65, 55, 193, 133, 155, 154, 153, 145, 144, 163, 7, 33, 130, 226, 113],
            [276, 283, 282, 295, 285, 417, 362, 382, 381, 380, 374, 373, 390, 249, 263, 359, 446, 342],
        ]
        static let nose = [
            168, 193, 245, 188, 174, 217, 209, 198, 131, 115, 220, 45, 4, 275, 440, 344, 360, 420, 429,
            437, 399, 412, 465, 417, 2, 97, 326, 98, 327,
        ]
    }

    private struct Shape {
        var indices: [Int]
        var isHull: Bool
        init(_ indices: [Int], isHull: Bool = false) {
            self.indices = indices
            self.isHull = isHull
        }
    }

    /// Shapes with how far they are grown, or shrunk below 0, in face widths.
    private typealias Layer = (shapes: [Shape], grown: Double)

    private struct Drawing {
        let points: [CGPoint]

        func fill(_ layers: [Layer], minus holes: [Layer] = []) -> [Float] {
            let (width, height) = (MakeupMap.width, MakeupMap.height)
            var bytes = [UInt8](repeating: 0, count: width * height)
            bytes.withUnsafeMutableBytes { raw in
                guard
                    let context = CGContext(
                        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return }
                // Rows from the top, as the points are.
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                context.setLineJoin(.round)
                for (layers, white) in [(layers, true), (holes, false)] {
                    for layer in layers {
                        for shape in layer.shapes {
                            let isAdding = layer.grown >= 0 ? white : !white
                            let path = outline(shape)
                            context.setFillColor(gray: white ? 1 : 0, alpha: 1)
                            context.addPath(path)
                            context.fillPath()
                            guard layer.grown != 0 else { continue }
                            context.setStrokeColor(gray: isAdding ? 1 : 0, alpha: 1)
                            context.setLineWidth(2 * abs(layer.grown) * MakeupMap.faceWidth)
                            context.addPath(path)
                            context.strokePath()
                        }
                    }
                }
            }
            return bytes.map { Float($0) / 255 }
        }

        private func outline(_ shape: Shape) -> CGPath {
            var corners = shape.indices.map { points[$0] }
            if shape.isHull { corners = MakeupMap.hull(corners) }
            let path = CGMutablePath()
            path.addLines(between: corners)
            path.closeSubpath()
            return path
        }
    }

    static func hull(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ points: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in points {
                while out.count > 1 {
                    let (a, b) = (out[out.count - 2], out[out.count - 1])
                    guard (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) <= 0 else { break }
                    out.removeLast()
                }
                out.append(p)
            }
            return Array(out.dropLast())
        }
        return half(sorted) + half(sorted.reversed())
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// The sum of the masks under each pixel of the map, at most 1.
    private static func sample(_ masks: [RenderMask], from toImage: CGAffineTransform) -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        for mask in masks {
            let t = toImage.concatenating(mask.imageToMask)
            mask.values.withUnsafeBufferPointer { values in
                for y in 0..<height {
                    for x in 0..<width {
                        let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(t)
                        let (u, v) = (p.x - 0.5, p.y - 0.5)
                        guard u > -1, v > -1, u < Double(mask.width), v < Double(mask.height)
                        else { continue }
                        let (x0, y0) = (u.rounded(.down), v.rounded(.down))
                        let (fx, fy) = (Float(u - x0), Float(v - y0))
                        func at(_ dx: Int, _ dy: Int) -> Float {
                            let (i, j) = (Int(x0) + dx, Int(y0) + dy)
                            guard i >= 0, j >= 0, i < mask.width, j < mask.height else { return 0 }
                            return Float(values[j * mask.width + i]) / 255
                        }
                        out[y * width + x] +=
                            (at(0, 0) * (1 - fx) + at(1, 0) * fx) * (1 - fy)
                            + (at(0, 1) * (1 - fx) + at(1, 1) * fx) * fy
                    }
                }
            }
        }
        return out.map { min(1, $0) }
    }

    private static func times(_ a: [Float], _ b: [Float]?) -> [Float] {
        guard let b else { return a }
        return zip(a, b).map { $0 * $1 }
    }

    private static func step(_ from: Double, _ to: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// About a Gaussian of `sigma` face widths: three box averages.
    static func blurred(_ values: [Float], _ sigma: Double) -> [Float] {
        let s = max(0.6, sigma * faceWidth)
        let radius = max(1, Int(((12 * s * s / 3 + 1).squareRoot() / 2 - 0.5).rounded()))
        var out = values
        for _ in 0..<3 {
            out = box(out, radius, count: height, length: width, stride: 1, step: width)
            out = box(out, radius, count: width, length: height, stride: width, step: 1)
        }
        return out
    }

    private static func box(
        _ values: [Float], _ radius: Int, count: Int, length: Int, stride: Int, step: Int
    ) -> [Float] {
        var out = values
        let share = 1 / Float(2 * radius + 1)
        values.withUnsafeBufferPointer { from in
            out.withUnsafeMutableBufferPointer { to in
                for line in 0..<count {
                    let base = line * step
                    // Nothing outside the map.
                    var sum: Float = 0
                    for i in 0..<min(radius, length) { sum += from[base + i * stride] }
                    for i in 0..<length {
                        if i + radius < length { sum += from[base + (i + radius) * stride] }
                        if i - radius - 1 >= 0 { sum -= from[base + (i - radius - 1) * stride] }
                        to[base + i * stride] = max(0, sum * share)
                    }
                }
            }
        }
        return out
    }

    private static func packed(
        _ r: [Float], _ g: [Float], _ b: [Float], _ a: [Float]
    ) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 4 * r.count)
        for (channel, values) in [r, g, b, a].enumerated() {
            for (i, value) in values.enumerated() {
                out[4 * i + channel] = UInt8(min(255, max(0, value * 255 + 0.5)))
            }
        }
        return out
    }
}
