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
    /// A brush over an outline does not grow past this, in long sides.
    public static let widestGrown = 0.0125

    public struct Choice: Hashable, Sendable {
        public var offset: CGVector
        /// See ``RetouchStroke/keepsOutline``.
        public var keepsOutline: Bool

        /// Wider than painted, to cover all of what sticks out of an outline.
        public var radius: Double?

        public init(offset: CGVector, keepsOutline: Bool = false, radius: Double? = nil) {
            self.offset = offset
            self.keepsOutline = keepsOutline
            self.radius = radius
        }
    }

    /// - Parameters:
    ///   - tried: sources the user turned down.
    ///   - widest: how wide the brush may come out, see ``Choice/radius``.
    /// - Returns: `nil` when the photo has no room for a source or cannot be read.
    public static func choose(
        for points: [CGPoint], radius: Double, in image: CGImage,
        tried: [CGVector] = [], widest: Double = 0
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

        let outline = ring(of: points, radius: radius, limits: limits)
        guard !outline.isEmpty else { return nil }
        let target = outline.map { picture.mean(at: $0, radius: radius, moved: .zero) }
        let inside = innerPoints(points, radius: radius)

        let middle = inside.map(picture.value).reduce(SIMD3(), +) / Double(inside.count)
        let sides = outlineSides(target, middle: middle)
        // Another stretch of the same outline also takes away what sticks out of it. A
        // thin brush that did not cover all of that grows until it does.
        for growth in [1, 1.5, 2, 2.6]
        where growth == 1 || growth * radius <= widest {
            let wide = growth * radius
            let outline = ring(of: points, radius: wide, limits: limits)
            let inside = innerPoints(points, radius: wide)
            let middle = inside.map(picture.value).reduce(SIMD3(), +) / Double(inside.count)
            guard
                let sides = outlineSides(
                    outline.map { picture.mean(at: $0, radius: wide, moved: .zero) },
                    middle: middle, blur: 0.25),
                let way = alongOutline(
                    points, radius: wide, ring: outline, sides: sides, in: image, limits: limits,
                    tried: tried)
            else { continue }
            return Choice(offset: way, radius: wide)
        }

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

    /// The samples on the photo, each beside the ones next to it. A line scrubbed to
    /// and fro does not meet them in that order.
    private static func ring(
        of points: [CGPoint], radius: Double, limits: CGRect
    ) -> [RetouchOutline.Sample] {
        var left = RetouchOutline.samples(of: points, radius: radius)
            .filter { limits.contains($0.point) }
        guard points.count > 2, var at = left.first?.point else { return left }
        var out: [RetouchOutline.Sample] = []
        while let next = left.indices.min(by: {
            hypot(left[$0].point.x - at.x, left[$0].point.y - at.y)
                < hypot(left[$1].point.x - at.x, left[$1].point.y - at.y)
        }) {
            out.append(left.remove(at: next))
            at = out[out.count - 1].point
        }
        return out
    }

    /// Where the same outline runs through the stroke the same way: skin where the
    /// stroke has skin round it, wall where it has wall, to the pixel, and nothing
    /// sticking out in between. `nil` when there is no such place near.
    private static func alongOutline(
        _ points: [CGPoint], radius: Double, ring all: [RetouchOutline.Sample], sides: Sides,
        in image: CGImage, limits: CGRect, tried: [CGVector]
    ) -> CGVector? {
        // The straight way between the two places where the outline leaves the stroke.
        let turns = all.indices.filter { sides.isOwn[$0] != sides.isOwn[($0 + 1) % all.count] }
            .map { index -> CGPoint in
                let (a, b) = (all[index].point, all[(index + 1) % all.count].point)
                return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            }
        guard turns.count == 2 else { return nil }
        let chord = CGVector(dx: turns[1].x - turns[0].x, dy: turns[1].y - turns[0].y)
        let length = hypot(chord.dx, chord.dy)
        guard length > 0.5 * radius else { return nil }
        func beside(_ point: CGPoint) -> Double {
            ((point.x - turns[0].x) * chord.dy - (point.y - turns[0].y) * chord.dx) / length
        }
        let ownSide = zip(all, sides.isOwn).reduce(0) { $0 + ($1.1 ? 1 : -1) * beside($1.0.point) }

        let own = RetouchOutline.bounds(of: points, radius: radius)
        let ring = own.insetBy(dx: -0.4 * radius, dy: -0.4 * radius)
        let reach = max(12 * radius, 2 * hypot(own.width, own.height))
        let area = ring.insetBy(dx: -reach, dy: -reach).intersection(limits)
        guard let picture = Picture(image, area: area, radius: radius) else { return nil }
        let samples = stride(from: 0, to: all.count, by: max(1, all.count / 64)).map { all[$0] }
        let gap = squared(sides.own - sides.other)

        /// 0 behind the outline, 1 before it.
        func share(_ value: SIMD3<Double>) -> Double {
            ((value - sides.other) * (sides.own - sides.other)).sum() / gap
        }

        // Every place in reach, two pixels apart, by the ring alone.
        let target = samples.map { picture.mean(at: $0, radius: radius, moved: .zero) }
        let spots = samples.map { picture.place($0.point) }
        let soft = picture.softened
        let pixels = Int((reach * picture.scale).rounded(.up))
        let most = 0.06 * gap * Double(samples.count)
        var found: [(error: Double, way: CGVector)] = []
        for dy in stride(from: -pixels, through: pixels, by: 2) {
            for dx in stride(from: -pixels, through: pixels, by: 2) {
                let way = CGVector(dx: Double(dx) / picture.scale, dy: Double(dy) / picture.scale)
                guard hypot(way.dx, way.dy) >= 2.2 * radius,
                    limits.contains(own.offsetBy(dx: way.dx, dy: way.dy))
                else { continue }
                var error = 0.0
                for (index, spot) in spots.enumerated() {
                    let x = min(picture.width - 1, max(0, spot.x + dx))
                    let y = min(picture.height - 1, max(0, spot.y + dy))
                    error += squared(soft[y * picture.width + x] - target[index])
                    if error > most { break }
                }
                if error <= most { found.append((error, way)) }
            }
        }

        // The best few to the pixel of the photo itself.
        let inside = innerPoints(points, radius: radius, dense: true)
        var best: (score: Double, way: CGVector)?
        var looked: [CGVector] = []
        for start in found.sorted(by: { $0.error < $1.error }) {
            guard looked.count < 8 else { break }
            let isNew = !(looked + tried).contains {
                hypot($0.dx - start.way.dx, $0.dy - start.way.dy) < radius
            }
            guard isNew, separation(points, moved: start.way) >= 2.2 * radius else { continue }
            looked.append(start.way)
            guard let here = Picture(image, area: ring.intersection(limits), radius: radius, brush: 32),
                let there = Picture(
                    image,
                    area: ring.offsetBy(dx: start.way.dx, dy: start.way.dy)
                        .insetBy(dx: -radius, dy: -radius).intersection(limits),
                    radius: radius, brush: 32)
            else { continue }
            let target = samples.map { here.mean(at: $0, radius: radius, moved: .zero) }
            let was = inside.map { share(here.value($0)) }
            func score(_ way: CGVector) -> Double {
                let seen = samples.map { there.mean(at: $0, radius: radius, moved: way) }
                var error = 0.0
                // One place that is off shows, however good the rest is.
                var worst = 0.0
                for (index, value) in seen.enumerated() {
                    let e = squared(value - target[index])
                    error += e
                    worst = max(worst, e - 0.12 * gap)
                }
                // Between its two colours, on the side of that straight way it should be.
                var stands = 0.0
                var changed = 0
                for (index, point) in inside.enumerated() {
                    let value = there.value(CGPoint(x: point.x + way.dx, y: point.y + way.dy))
                    let t = share(value)
                    let away = beside(point) * (ownSide < 0 ? -1 : 1)
                    var near = min(1, max(0, t))
                    if away > 0.3 * radius { near = max(0.8, near) }
                    if away < -0.3 * radius { near = min(0.2, near) }
                    let e = squared(value - sides.other - near * (sides.own - sides.other))
                    stands += e
                    worst = max(worst, e - 0.05 * gap)
                    if abs(t - was[index]) > 0.5 { changed += 1 }
                }
                // What sticks out is small beside the stroke; more is another shape.
                if changed * 5 > inside.count { return .infinity }
                return worst + error / Double(seen.count) + stands / Double(inside.count)
                    + 2e-6 * hypot(way.dx, way.dy) / radius
            }
            var way = start.way
            var value = score(way)
            var step = 1 / picture.scale
            while step >= 0.5 / there.scale {
                var moved = true
                while moved {
                    moved = false
                    for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] {
                        let next = CGVector(dx: way.dx + x * step, dy: way.dy + y * step)
                        guard hypot(next.dx - start.way.dx, next.dy - start.way.dy) < radius,
                            limits.contains(own.offsetBy(dx: next.dx, dy: next.dy))
                        else { continue }
                        let s = score(next)
                        if s < value { (way, value, moved) = (next, s, true) }
                    }
                }
                step /= 2
            }
            if value < (best?.score ?? .infinity) { best = (value, way) }
        }
        guard let best, best.score <= 0.02 * gap else { return nil }
        return best.way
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
        _ ring: [SIMD3<Double>], middle: SIMD3<Double>, blur: Double = 0.0625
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
        guard apart >= 0.04, within <= blur * apart, turns == 2, 0.2...0.8 ~= share else {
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
    /// `dense` looks up to the edge of it.
    private static func innerPoints(
        _ points: [CGPoint], radius: Double, dense: Bool = false
    ) -> [CGPoint] {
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
        if dense {
            return middle.flatMap { point in
                [point]
                    + (0..<20).map { step in
                        let (away, turns) = step < 8 ? (0.5, 8.0) : (0.88, 12.0)
                        let angle = 2 * Double.pi * Double(step) / turns
                        return CGPoint(
                            x: point.x + away * radius * cos(angle),
                            y: point.y + away * radius * sin(angle))
                    }
            }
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

        init?(_ image: CGImage, area: CGRect, radius: Double, brush: Double = workingRadius) {
            let longSide = Double(max(image.width, image.height))
            let box = CGRect(
                x: area.minX * longSide, y: area.minY * longSide,
                width: area.width * longSide, height: area.height * longSide
            ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard box.width >= 1, box.height >= 1, let part = image.cropping(to: box),
                let space = CGColorSpace(name: CGColorSpace.sRGB)
            else { return nil }
            let shrink = min(1, brush / (radius * longSide))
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

        /// The pixel `point` lies in; it may be off the picture.
        func place(_ point: CGPoint) -> (x: Int, y: Int) {
            (
                Int(((point.x - origin.x) * scale).rounded(.down)),
                Int(((point.y - origin.y) * scale).rounded(.down))
            )
        }

        /// Each pixel averaged with those round it, about what ``mean(at:radius:moved:)``
        /// takes in.
        var softened: [SIMD3<Double>] {
            func pass(_ from: [SIMD3<Double>], _ step: Int, _ at: (Int) -> Bool, _ end: (Int) -> Bool)
                -> [SIMD3<Double>]
            {
                from.indices.map { i in
                    (from[at(i) ? i : i - step] + 2 * from[i] + from[end(i) ? i : i + step]) / 4
                }
            }
            let across = pass(pixels, 1, { $0 % width == 0 }, { $0 % width == width - 1 })
            return pass(across, width, { $0 < width }, { $0 >= width * (height - 1) })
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
