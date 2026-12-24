import CoreGraphics
import Foundation

/// Picks the picture that covers a stroke of the "Tẩy vết" tool, once, when it is
/// painted (docs/ADR-0053). The answer is stored with the stroke, so the canvas
/// and the export use the same place and the user can move it.
///
/// The rule is the dots' (``BlemishHealRenderNode``): the light round the source
/// should be that round the stroke, and nothing should stand out inside it. What
/// was repaired before is no obstacle, because a stroke is drawn over it.
public enum RetouchSource {
    /// Brush radius the picture is shrunk to for the search, in pixels.
    static let workingRadius = 8.0
    static let directions = 24

    public struct Choice: Hashable, Sendable {
        public var offset: CGVector
        /// See ``RetouchStroke/keepsOutline``.
        public var keepsOutline: Bool

        public init(offset: CGVector, keepsOutline: Bool = false) {
            self.offset = offset
            self.keepsOutline = keepsOutline
        }
    }

    /// - Parameter tried: sources the user turned down.
    /// - Returns: `nil` when the photo has no room for a source or cannot be read.
    public static func choose(
        for points: [CGPoint], radius: Double, in image: CGImage,
        tried: [CGVector] = []
    ) -> Choice? {
        guard !points.isEmpty, radius > 0 else { return nil }
        let longSide = Double(max(image.width, image.height))
        let limits = CGRect(
            x: 0, y: 0, width: Double(image.width) / longSide,
            height: Double(image.height) / longSide)
        let ways = candidates(points: points, radius: radius, limits: limits).filter { way in
            !tried.contains { hypot($0.dx - way.dx, $0.dy - way.dy) < radius }
        }
        guard !ways.isEmpty else { return nil }

        var area = CGRect.null
        let own = RetouchOutline.bounds(of: points, radius: 1.4 * radius)
        area = area.union(own)
        for way in ways { area = area.union(own.offsetBy(dx: way.dx, dy: way.dy)) }
        guard let picture = Picture(image, area: area.intersection(limits), radius: radius)
        else { return nil }

        let outline = RetouchOutline.samples(of: points, radius: radius)
            .filter { limits.contains($0.point) }
        guard !outline.isEmpty else { return nil }
        let target = outline.map { picture.mean(at: $0, radius: radius, moved: .zero) }
        let inside = innerPoints(points, radius: radius)

        let sides = outlineSides(
            target, middle: inside.map(picture.value).reduce(SIMD3(), +) / Double(inside.count))

        var best: (score: Double, way: CGVector)?
        var bestBeside: (score: Double, way: CGVector)?
        for way in ways {
            let ring = outline.map { picture.mean(at: $0, radius: radius, moved: way) }
            var ringError = 0.0
            var besideError = 0.0
            for (index, value) in ring.enumerated() {
                let error = squared(value - target[index])
                ringError += error
                if let sides, sides.isOwn[index] { besideError += error }
            }
            ringError /= Double(ring.count)
            var innerError = 0.0
            for point in inside {
                let e =
                    picture.value(CGPoint(x: point.x + way.dx, y: point.y + way.dy))
                    - carried(ring, from: outline, to: point)
                innerError += squared(e)
            }
            innerError /= Double(inside.count)
            // Of two as good, the nearer.
            let far = 2e-6 * hypot(way.dx, way.dy) / radius
            let score = ringError + innerError + far
            if score < (best?.score ?? .infinity) { best = (score, way) }
            guard let sides else { continue }
            // Over an outline the source has to be of the near side all over.
            let stray = ring.count { squared($0 - sides.other) < squared($0 - sides.own) }
            let beside =
                besideError / Double(max(1, sides.isOwn.count { $0 })) + innerError + far
            if stray == 0, beside < (bestBeside?.score ?? .infinity) { bestBeside = (beside, way) }
        }
        if let bestBeside { return Choice(offset: bestBeside.way, keepsOutline: true) }
        return best.map { Choice(offset: $0.way, keepsOutline: false) }
    }

    private struct Sides {
        var own: SIMD3<Double>
        var other: SIMD3<Double>
        var isOwn: [Bool]
    }

    /// The two colours round a stroke painted over an outline: far apart, each in
    /// one piece, neither of them a sliver such as a hair running out of the
    /// stroke. `nil` when it is not over one. The dots' rule and limits.
    private static func outlineSides(
        _ ring: [SIMD3<Double>], middle: SIMD3<Double>
    ) -> Sides? {
        let count = Double(ring.count)
        let mean = ring.reduce(SIMD3(), +) / count
        guard var a = ring.max(by: { squared($0 - mean) < squared($1 - mean) }) else { return nil }
        guard var b = ring.max(by: { squared($0 - a) < squared($1 - a) }) else { return nil }
        var inA: [Bool] = []
        for _ in 0..<3 {
            inA = ring.map { squared($0 - a) < squared($0 - b) }
            let near = zip(ring, inA).filter(\.1).map(\.0)
            let far = zip(ring, inA).filter { !$0.1 }.map(\.0)
            guard !near.isEmpty, !far.isEmpty else { return nil }
            a = near.reduce(SIMD3(), +) / Double(near.count)
            b = far.reduce(SIMD3(), +) / Double(far.count)
        }
        let apart = squared(a - b)
        let within = zip(ring, inA).map { squared($0 - ($1 ? a : b)) }.reduce(0, +) / count
        let turns = inA.indices.count { inA[$0] != inA[($0 + 1) % inA.count] }
        let share = Double(inA.count { $0 }) / count
        guard apart >= 0.04, within <= 0.0625 * apart, turns == 2, 0.2...0.8 ~= share else {
            return nil
        }
        let ownIsA = squared(middle - a) < squared(middle - b)
        return Sides(own: ownIsA ? a : b, other: ownIsA ? b : a, isOwn: inA.map { $0 == ownIsA })
    }

    private static func squared(_ v: SIMD3<Double>) -> Double { (v * v).sum() }

    /// Ways that keep the source on the photo and off the stroke itself.
    private static func candidates(
        points: [CGPoint], radius: Double, limits: CGRect
    ) -> [CGVector] {
        let own = RetouchOutline.bounds(of: points, radius: radius)
        let across = hypot(own.width, own.height)
        let distances =
            [2.3, 3, 4, 5.5, 7.5].map { $0 * radius } + (points.count > 1 ? [across, 1.4 * across] : [])
        var out: [CGVector] = []
        for distance in distances {
            for step in 0..<directions {
                let angle = 2 * Double.pi * Double(step) / Double(directions)
                let way = CGVector(dx: distance * cos(angle), dy: distance * sin(angle))
                guard limits.contains(own.offsetBy(dx: way.dx, dy: way.dy)),
                    separation(points, moved: way) >= 2.2 * radius
                else { continue }
                out.append(way)
            }
        }
        return out
    }

    /// How near the line comes to itself when moved.
    private static func separation(_ points: [CGPoint], moved way: CGVector) -> Double {
        let moved = points.map { CGPoint(x: $0.x + way.dx, y: $0.y + way.dy) }
        var nearest = Double.infinity
        for point in moved { nearest = min(nearest, RetouchOutline.distance(from: point, to: points)) }
        for point in points { nearest = min(nearest, RetouchOutline.distance(from: point, to: moved)) }
        return crosses(points, moved) ? 0 : nearest
    }

    private static func crosses(_ a: [CGPoint], _ b: [CGPoint]) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Double {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        for (p, q) in zip(a, a.dropFirst()) {
            for (r, s) in zip(b, b.dropFirst())
            where side(p, q, r) * side(p, q, s) < 0 && side(r, s, p) * side(r, s, q) < 0 {
                return true
            }
        }
        return false
    }

    /// Places under the brush to look at: along its line and to both sides.
    private static func innerPoints(_ points: [CGPoint], radius: Double) -> [CGPoint] {
        var middle: [CGPoint] = [points[0]]
        for (a, b) in zip(points, points.dropFirst()) {
            let count = max(1, Int((hypot(b.x - a.x, b.y - a.y) / radius).rounded()))
            for step in 1...count {
                let t = Double(step) / Double(count)
                middle.append(CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y)))
            }
        }
        if middle.count > 24 {
            middle = (0..<24).map { middle[$0 * (middle.count - 1) / 23] }
        }
        return middle.flatMap { point in
            [point]
                + (0..<4).map { step in
                    let angle = Double.pi * (0.25 + 0.5 * Double(step))
                    return CGPoint(
                        x: point.x + 0.55 * radius * cos(angle),
                        y: point.y + 0.55 * radius * sin(angle))
                }
        }
    }

    /// The ring's values carried to a place inside, as the shader does it.
    private static func carried(
        _ ring: [SIMD3<Double>], from outline: [RetouchOutline.Sample], to point: CGPoint
    ) -> SIMD3<Double> {
        var sum = SIMD3<Double>()
        var weights = 0.0
        for (value, sample) in zip(ring, outline) {
            let (dx, dy) = (point.x - sample.point.x, point.y - sample.point.y)
            let w = 1 / max(dx * dx + dy * dy, 1e-12)
            sum += w * value
            weights += w
        }
        return sum / weights
    }

    /// The part of the photo the search looks at, shrunk so that the brush is
    /// ``workingRadius`` pixels.
    private struct Picture {
        let width: Int
        let height: Int
        let pixels: [SIMD3<Double>]
        let origin: CGPoint
        /// Pixels per unit.
        let scale: Double

        init?(_ image: CGImage, area: CGRect, radius: Double) {
            let longSide = Double(max(image.width, image.height))
            let box = CGRect(
                x: area.minX * longSide, y: area.minY * longSide,
                width: area.width * longSide, height: area.height * longSide
            ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard box.width >= 1, box.height >= 1, let part = image.cropping(to: box),
                let space = CGColorSpace(name: CGColorSpace.sRGB)
            else { return nil }
            let shrink = min(1, workingRadius / (radius * longSide))
            width = max(1, Int((box.width * shrink).rounded()))
            height = max(1, Int((box.height * shrink).rounded()))
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let (width, height) = (self.width, self.height)
            let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard
                    let context = CGContext(
                        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                context.interpolationQuality = .high
                context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            pixels = (0..<width * height).map { index in
                SIMD3(
                    Double(bytes[4 * index]), Double(bytes[4 * index + 1]),
                    Double(bytes[4 * index + 2])) / 255
            }
            origin = CGPoint(x: box.minX / longSide, y: box.minY / longSide)
            scale = longSide * shrink
        }

        func value(_ point: CGPoint) -> SIMD3<Double> {
            let u = min(Double(width - 1), max(0, (point.x - origin.x) * scale - 0.5))
            let v = min(Double(height - 1), max(0, (point.y - origin.y) * scale - 0.5))
            let (x, y) = (Int(u), Int(v))
            let (fx, fy) = (u - Double(x), v - Double(y))
            let (right, below) = (min(x + 1, width - 1), min(y + 1, height - 1))
            let top = pixels[y * width + x] * (1 - fx) + pixels[y * width + right] * fx
            let bottom = pixels[below * width + x] * (1 - fx) + pixels[below * width + right] * fx
            return top * (1 - fy) + bottom * fy
        }

        func mean(
            at sample: RetouchOutline.Sample, radius: Double, moved way: CGVector
        ) -> SIMD3<Double> {
            var sum = SIMD3<Double>()
            for i in -1...1 {
                for j in -1...1 {
                    let (out, side) = (0.1 * radius * Double(i), 0.075 * radius * Double(j))
                    sum += value(
                        CGPoint(
                            x: sample.point.x + way.dx + out * sample.normal.dx
                                - side * sample.normal.dy,
                            y: sample.point.y + way.dy + out * sample.normal.dy
                                + side * sample.normal.dx))
                }
            }
            return sum / 9
        }
    }
}
