import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// The maths of FlyawayShaders.metal again, in `Double`, from docs/ADR-0060.
enum FlyawayReference {
    typealias RGB = SIMD3<Double>

    struct Map<Value> {
        var width: Int
        var height: Int
        var values: [Value]

        init(_ width: Int, _ height: Int, _ make: (Int, Int) -> Value) {
            (self.width, self.height) = (width, height)
            values = []
            values.reserveCapacity(width * height)
            for y in 0..<height { for x in 0..<width { values.append(make(x, y)) } }
        }
        subscript(_ x: Int, _ y: Int) -> Value {
            values[min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))]
        }
    }

    static func disk(_ radius: Double) -> [(Int, Int)] {
        let n = Int(radius)
        return (-n...n).flatMap { j in (-n...n).map { ($0, j) } }
            .filter { Double($0.0 * $0.0 + $0.1 * $0.1) <= radius * radius }
    }

    static func soft(_ map: Map<RGB>) -> Map<RGB> {
        let k = [0.25, 0.5, 0.25]
        return Map(map.width, map.height) { x, y in
            var sum = RGB()
            for j in 0..<3 { for i in 0..<3 { sum += k[i] * k[j] * map[x + i - 1, y + j - 1] } }
            return sum
        }
    }

    /// The brightest, or darkest, of each colour in a disk.
    static func squeeze(_ map: Map<RGB>, _ disk: [(Int, Int)], brightest: Bool) -> Map<RGB> {
        let (w, h, n) = (map.width, map.height, disk.map(\.0).max()!)
        let (wide, high) = (w + 2 * n, h + 2 * n)
        let steps = disk.map { $0.1 * wide + $0.0 }
        let sign = brightest ? 1.0 : -1.0
        var found = [[Double]]()
        for c in 0..<3 {
            // With its edge pixels repeated all round.
            let padded = Map(wide, high) { sign * map[$0 - n, $1 - n][c] }.values
            var out = [Double](repeating: 0, count: w * h)
            padded.withUnsafeBufferPointer { from in
                steps.withUnsafeBufferPointer { steps in
                    out.withUnsafeMutableBufferPointer { out in
                        for y in 0..<h {
                            for x in 0..<w {
                                let at = (y + n) * wide + x + n
                                var most = from[at]
                                var k = 0
                                while k < steps.count {
                                    let v = from[at + steps[k]]
                                    if v > most { most = v }
                                    k += 1
                                }
                                out[y * w + x] = sign * most
                            }
                        }
                    }
                }
            }
            found.append(out)
        }
        return Map(w, h) { x, y in
            RGB(found[0][y * w + x], found[1][y * w + x], found[2][y * w + x])
        }
    }

    /// Counts what lies in each row of the disk; nothing lies outside the map.
    static func grow(_ map: Map<Bool>, _ radius: Double, shrinks: Bool = false) -> Map<Bool> {
        let (w, h, r) = (map.width, map.height, max(1, radius))
        var counts = [Int](repeating: 0, count: (w + 1) * h)
        for y in 0..<h {
            for x in 0..<w {
                counts[y * (w + 1) + x + 1] =
                    counts[y * (w + 1) + x] + (map.values[y * w + x] != shrinks ? 1 : 0)
            }
        }
        let rows = (-Int(r)...Int(r)).map { j in
            (j: j, reach: Int((r * r - Double(j * j)).squareRoot()))
        }
        return Map(w, h) { x, y in
            for row in rows where y + row.j >= 0 && y + row.j < h {
                let at = (y + row.j) * (w + 1)
                if counts[at + min(w, x + row.reach + 1)] > counts[at + max(0, x - row.reach)] {
                    return !shrinks
                }
            }
            return shrinks
        }
    }

    static func bilinear<V>(_ map: Map<V>, _ x: Double, _ y: Double, _ mix: (V, V, Double) -> V)
        -> V
    {
        let u = min(Double(map.width) - 1, max(0, x - 0.5))
        let v = min(Double(map.height) - 1, max(0, y - 0.5))
        let (i, j) = (Int(u), Int(v))
        return mix(
            mix(map[i, j], map[i + 1, j], u - Double(i)),
            mix(map[i, j + 1], map[i + 1, j + 1], u - Double(i)), v - Double(j))
    }

    static func smooth(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }

    static func render(_ source: [Float], width: Int, height: Int, stroke: RetouchStroke) -> [Float]
    {
        typealias Seed = SIMD4<Double>
        let plan = FlyawayPass.plan(stroke, width: width, height: height)!
        let p = plan.params
        let picture = Map(width, height) { x, y in
            let i = 4 * (y * width + x)
            return RGB(Double(source[i]), Double(source[i + 1]), Double(source[i + 2]))
        }
        func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }
        func mix4(_ a: Seed, _ b: Seed, _ t: Double) -> Seed { a + (b - a) * t }
        let (ox, oy) = (Double(p.origin.x), Double(p.origin.y))
        let (sx, sy) = (Double(p.area.x) / Double(p.small.x), Double(p.area.y) / Double(p.small.y))
        let (w, h) = (Int(p.small.x), Int(p.small.y))
        let taps = Int(p.taps)

        let small = Map(w, h) { x, y in
            var sum = RGB()
            for j in 0..<taps {
                for i in 0..<taps {
                    sum += bilinear(
                        picture, (Double(x) + (Double(i) + 0.5) / Double(taps)) * sx + ox,
                        (Double(y) + (Double(j) + 0.5) / Double(taps)) * sy + oy, mix)
                }
            }
            return sum / Double(taps * taps)
        }
        let soft = soft(small)
        let thin = disk(max(1, 0.2 * plan.radius))
        let opened = squeeze(squeeze(soft, thin, brightest: false), thin, brightest: true)
        let closed = squeeze(squeeze(soft, thin, brightest: true), thin, brightest: false)
        let bright = Map(w, h) { soft[$0, $1] - opened[$0, $1] }
        let dark = Map(w, h) { closed[$0, $1] - soft[$0, $1] }
        let most = Map(w, h) { max(bright[$0, $1].max(), dark[$0, $1].max()) }
        let calmest = 2.2 * most.values.sorted()[most.values.count / 10]
        let marks = Map(w, h) { most[$0, $1] > max(0.025, calmest) }
        let faint = Map(w, h) {
            most[$0, $1] > max(0.025 * min(0.65, max(0.4, soft[$0, $1].max() / 0.4)), calmest)
        }

        let r = plan.radius
        let (close, open) = stroke.takesAll ? (0.16 * r, 0.34 * r) : (0.09 * r, 0.9 * r)
        var body = grow(grow(faint, close), close, shrinks: true)
        body = grow(grow(body, open, shrinks: true), open)
        let lone = grow(Map(w, h) { marks[$0, $1] && !body[$0, $1] }, 0.13 * r)
        let near = grow(marks, 0.13 * r)
        if stroke.takesAll { body = grow(body, 0.15 * r) }
        let calm = Map(w, h) { !near[$0, $1] && !(stroke.takesAll && body[$0, $1]) }

        var levels = [Map(w, h) { Seed(small[$0, $1], 1) * (calm[$0, $1] ? 1 : 0) }]
        while levels.last!.values.count > 1 {
            let fine = levels.last!
            levels.append(
                Map((fine.width + 1) / 2, (fine.height + 1) / 2) { x, y in
                    let a = fine[2 * x, 2 * y] + fine[2 * x + 1, 2 * y]
                    return (a + fine[2 * x, 2 * y + 1] + fine[2 * x + 1, 2 * y + 1]) / 4
                })
        }
        func own(_ s: Seed) -> RGB { RGB(s.x, s.y, s.z) / max(s.w, 1e-5) }
        var fill = Map(1, 1) { _, _ in own(levels.last![0, 0]) }
        for level in levels.dropLast().reversed() {
            let above = fill
            fill = Map(level.width, level.height) { x, y in
                let coarse = bilinear(
                    above, (Double(x) + 0.5) / 2, (Double(y) + 0.5) / 2, mix)
                let s = level[x, y]
                return mix(coarse, own(s), smooth((s.w - 0.1) / 0.5))
            }
        }
        let areas = Self.soft(
            Self.soft(Map(w, h) { RGB(lone[$0, $1] ? 1 : 0, body[$0, $1] ? 1 : 0, 0) }))
        let lifted = squeeze(bright, thin, brightest: true)
        let sunk = squeeze(dark, thin, brightest: true)
        let made = Map(w, h) { x, y in
            if stroke.takesAll { return Seed(fill[x, y], 1) }
            let c = soft[x, y]
            let low = c - 1.25 * lifted[x, y] - 0.01
            let high = c + 1.25 * sunk[x, y] + 0.01
            let kept = pointwiseMin(high, pointwiseMax(low, fill[x, y]))
            return Seed(kept, min(1, 1.3 * areas[x, y].x) * (1 - areas[x, y].y))
        }

        let longSide = Double(max(width, height))
        let line = stroke.points.map { CGPoint(x: $0.x * longSide, y: $0.y * longSide) }
        let radius = stroke.radius * longSide
        let binomial = [1.0, 4, 6, 4, 1]
        var out = source
        for y in 0..<height {
            for x in 0..<width {
                let at = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                let d = RetouchOutline.distance(from: at, to: line)
                guard d < radius else { continue }
                let new = bilinear(made, (at.x - ox) / sx, (at.y - oy) / sy, mix4)
                var grain = RGB()
                for way in plan.ways {
                    let (gx, gy) = (x + Int(way.x), y + Int(way.y))
                    let (ax, ay) = (gx - Int(p.origin.x), gy - Int(p.origin.y))
                    guard ax >= 0, ay >= 0, ax < Int(p.area.x), ay < Int(p.area.y),
                        calm[Int((Double(ax) + 0.5) / sx), Int((Double(ay) + 0.5) / sy)]
                    else { continue }
                    var mean = RGB()
                    for j in 0..<5 {
                        for i in 0..<5 {
                            mean += binomial[i] * binomial[j] / 256 * picture[gx + i - 2, gy + j - 2]
                        }
                    }
                    grain = picture[gx, gy] - mean
                    break
                }
                let edge = max(0.35 * stroke.feather * radius, 0.5)
                let share = stroke.opacity * (1 - smooth((d - (radius - edge)) / edge)) * new.w
                let own = picture[x, y]
                let i = 4 * (y * width + x)
                for c in 0..<3 {
                    out[i + c] = Float(own[c] + (new[c] + grain[c] - own[c]) * share)
                }
            }
        }
        return out
    }
}

/// "Tóc con" (docs/ADR-0060).
@Suite("Flyaway hairs", .serialized)
struct FlyawayTests {
    static let width = 300
    static let height = 220

    /// Hair below a curved outline, made of many strands, on a soft wall; and three
    /// single hairs standing off it, one lighter than the wall.
    static func picture(hairs: Bool = true, noise: Double = 0.004, scale: Int = 1) -> [Float] {
        var seed: UInt64 = 7
        func dice() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31) - 0.5
        }
        var out = [Float](repeating: 1, count: width * scale * height * scale * 4)
        for y in 0..<height * scale {
            for x in 0..<width * scale {
                let (u, v) = (
                    (Double(x) + 0.5) / Double(scale), (Double(y) + 0.5) / Double(scale)
                )
                var c = SIMD3(0.62, 0.6, 0.55) + 0.12 * u / 300
                func lay(_ colour: SIMD3<Double>, _ share: Double) {
                    c += (colour - c) * min(1, max(0, share))
                }
                if hairs {
                    for (k, colour) in [0.16, 0.2, 0.9].enumerated() {
                        let bend = outline(u) - 16 - 12 * Double(k) + 5 * sin(u / 17 + Double(k))
                        if u > 70, u < 230 {
                            lay(SIMD3(colour, colour * 0.9, colour * 0.8), 1.4 - abs(v - bend))
                        }
                    }
                }
                let strands = 0.17 + 0.09 * sin(1.7 * (v - outline(u)) + u / 9)
                lay(SIMD3(strands, strands * 0.85, strands * 0.75), v - outline(u) + 0.5)
                c += noise * 2 * dice()
                let i = 4 * (y * width * scale + x)
                for k in 0..<3 { out[i + k] = Float(c[k]) }
            }
        }
        return out
    }

    /// Where the hair begins.
    static func outline(_ x: Double) -> Double { 130 + 0.002 * (x - 150) * (x - 150) }

    /// Over the single hairs and the top of the head.
    static func stroke(all: Bool = false) -> RetouchStroke {
        RetouchStroke(
            mode: .hair,
            points: stride(from: 60.0, through: 240, by: 12).map {
                CGPoint(x: $0 / 300, y: (outline($0) - 26) / 300)
            }, radius: 30.0 / 300, offset: .zero, takesAll: all)
    }

    @Test("The shader structs have the layout FlyawayShaders.metal declares")
    func layout() {
        #expect(MemoryLayout<FlyawayParams>.stride == 80)
        #expect(MemoryLayout<FlyawayDisk>.stride == 8)
    }

    @Test("GPU against the Double reference", arguments: [(false, 1), (true, 1), (false, 2)])
    func golden(all: Bool, scale: Int) throws {
        let (width, height) = (Self.width * scale, Self.height * scale)
        let source = Self.picture(scale: scale)
        var stroke = Self.stroke(all: all)
        stroke.opacity = 0.9
        // The large one has to be shrunk; its corner is enough of it.
        if scale > 1 { stroke.points = [CGPoint(x: 0.92, y: 0.42), CGPoint(x: 1, y: 0.46)] }
        guard let out = try RetouchRenderNodeTests.run(source, [stroke], width: width, height: height)
        else { return }
        let reference = FlyawayReference.render(
            source, width: width, height: height, stroke: stroke)
        var sum = 0.0
        for (a, b) in zip(out, reference) { sum += pow(Double(a) - Double(b), 2) }
        let psnr = -10 * log10(max(sum / Double(out.count), 1e-20))
        print("hair all=\(all) x\(scale): \(psnr) dB")
        #expect(psnr >= 45)
    }

    @Test("Single hairs go, the wall comes back, the hair below stays", arguments: [0.004, 0.03])
    func strands(noise: Double) throws {
        let source = Self.picture(noise: noise)
        let clean = Self.picture(hairs: false, noise: noise)
        guard let out = try RetouchRenderNodeTests.run(
            source, [Self.stroke()], width: Self.width, height: Self.height)
        else { return }
        func apart(_ a: [Float], _ b: [Float], from: Double, to: Double) -> Double {
            var (sum, n) = (0.0, 0.0)
            for y in 0..<Self.height {
                for x in 80..<220 {
                    let below = Double(y) + 0.5 - Self.outline(Double(x) + 0.5)
                    guard below >= from, below < to else { continue }
                    for c in 0..<3 {
                        let i = 4 * (y * Self.width + x) + c
                        sum += Double(abs(a[i] - b[i]))
                        n += 1
                    }
                }
            }
            return sum / n
        }
        let before = apart(source, clean, from: -48, to: -6)
        let after = apart(out, clean, from: -48, to: -6)
        let hair = apart(out, clean, from: 3, to: 20)
        print("hair noise \(noise): \(before) -> \(after), the head \(hair)")
        #expect(after < 0.2 * before + 0.6 * noise)
        #expect(hair < 0.01)
    }

    /// `make` at every pixel of a strip as wide as the canvas' picture.
    static func strip(_ height: Int, _ make: (Double, Double) -> SIMD3<Double>) -> [Float] {
        var out = [Float](repeating: 1, count: 2048 * height * 4)
        for y in 0..<height {
            for x in 0..<2048 {
                let c = make(Double(x) + 0.5, Double(y) + 0.5)
                for k in 0..<3 { out[4 * (y * 2048 + x) + k] = Float(c[k]) }
            }
        }
        return out
    }

    @Test("On the canvas a small, soft brush takes all of a hair, also where two cross")
    func canvas() throws {
        // A hair the camera left three pixels wide, against the light, and a second over it.
        func ground(_ u: Double) -> SIMD3<Double> { SIMD3(0.2, 0.3, 0.14) + 0.06 * u / 2048 }
        func hair(_ u: Double, _ v: Double) -> Double {
            let first = v - 60 - 8 * sin(u / 60)
            let second = (v - 60 - 0.5 * (u - 900)) / 1.12
            return max(exp(-first * first / 3), exp(-second * second / 3))
        }
        let source = Self.strip(120) { u, v in
            ground(u) + (SIMD3(0.72, 0.6, 0.25) - ground(u)) * hair(u, v)
        }
        let stroke = RetouchStroke(
            mode: .hair,
            points: stride(from: 780.0, through: 1020, by: 10).map {
                CGPoint(x: $0 / 2048, y: (62 + 8 * sin($0 / 60)) / 2048)
            }, radius: 0.00525, offset: .zero, feather: 1)
        guard let out = try RetouchRenderNodeTests.run(source, [stroke], width: 2048, height: 120)
        else { return }
        var (worst, crossing) = (0.0, 0.0)
        for x in 790..<1010 {
            let y = Int(60 + 8 * sin(Double(x) / 60))
            for row in y - 3...y + 3 {
                let left = Double(out[4 * (row * 2048 + x)]) - ground(Double(x)).x
                if (880..<935).contains(x) {
                    crossing = max(crossing, abs(left))
                } else {
                    worst = max(worst, abs(left))
                }
            }
        }
        print("hair on the canvas: \(worst) of 0.5 left, \(crossing) where two cross")
        #expect(worst < 0.03)
        #expect(crossing < 0.2)
    }

    @Test("Sleek dark hair under the brush is not taken for calm ground")
    func sleek() throws {
        func below(_ u: Double, _ v: Double) -> Double { v - 70 + 6 * sin(u / 90) }
        let source = Self.strip(200) { u, v in
            let depth = below(u, v)
            // Strands a few levels apart, some of them light.
            let strand = 0.012 * sin(0.9 * depth) + (sin(0.21 * depth) > 0.93 ? 0.03 : 0)
            let head = SIMD3(0.1, 0.09, 0.1) + strand
            let wall = SIMD3(0.7, 0.62, 0.45)
            return wall + (head - wall) * min(1, max(0, depth + 0.5))
        }
        let stroke = RetouchStroke(
            mode: .hair,
            points: [
                CGPoint(x: 700.0 / 2048, y: 80.0 / 2048), CGPoint(x: 1300.0 / 2048, y: 80.0 / 2048),
            ], radius: 0.0095, offset: .zero)
        guard let out = try RetouchRenderNodeTests.run(source, [stroke], width: 2048, height: 200)
        else { return }
        var worst: Float = 0
        for y in 0..<200 {
            for x in 700..<1300 where below(Double(x), Double(y)) > 3 {
                worst = max(worst, abs(out[4 * (y * 2048 + x)] - source[4 * (y * 2048 + x)]))
            }
        }
        print("sleek hair: \(worst) moved")
        #expect(worst < 0.01)
    }

    @Test("The whole tuft goes when asked to")
    func tuft() throws {
        let source = Self.picture()
        // A brush that reaches into the hair.
        let stroke = RetouchStroke(
            mode: .hair, points: [CGPoint(x: 0.5, y: 126.0 / 300)], radius: 30.0 / 300,
            offset: .zero, takesAll: true)
        guard let out = try RetouchRenderNodeTests.run(
            source, [stroke], width: Self.width, height: Self.height)
        else { return }
        // 10 pixels inside the hair is wall now; beyond the brush nothing has moved.
        let (inside, beyond) = (4 * (140 * Self.width + 150), 4 * (170 * Self.width + 150))
        #expect(source[inside] < 0.3)
        #expect(out[inside] > 0.55)
        #expect(abs(out[beyond] - source[beyond]) < 0.001)
    }

    @Test("The canvas and a picture three times as large agree")
    func sizes() throws {
        guard
            let small = try RetouchRenderNodeTests.run(
                Self.picture(noise: 0), [Self.stroke()], width: Self.width, height: Self.height),
            let large = try RetouchRenderNodeTests.run(
                Self.picture(noise: 0, scale: 3), [Self.stroke()], width: 3 * Self.width,
                height: 3 * Self.height)
        else { return }
        var (sum, n) = (0.0, 0.0)
        for y in 60..<125 {
            for x in 80..<220 {
                let there = large[4 * ((3 * y + 1) * 3 * Self.width + 3 * x + 1)]
                sum += Double(abs(small[4 * (y * Self.width + x)] - there))
                n += 1
            }
        }
        print("hair sizes: \(sum / n) apart")
        #expect(sum / n < 0.015)
    }

    @Test("At the photo's corner and with a brush as small or as large as it gets, all is sound")
    func edges() throws {
        for radius in [0.001, 0.1] {
            for all in [false, true] {
                let stroke = RetouchStroke(
                    mode: .hair, points: [.zero, CGPoint(x: 1, y: 0.7)], radius: radius,
                    offset: .zero, takesAll: all)
                guard let out = try RetouchRenderNodeTests.run(
                    Self.picture(), [stroke], width: Self.width, height: Self.height)
                else { return }
                #expect(out.allSatisfy { $0.isFinite && $0 > -0.1 && $0 < 1.2 })
            }
        }
    }

    @Test("The stroke keeps its kind with the photo")
    func storage() {
        var state = EditState()
        RetouchStrokes.write([Self.stroke(), Self.stroke(all: true)], into: &state)
        #expect(RetouchStrokes.read(state).map(\.mode) == [.hair, .hair])
        #expect(RetouchStrokes.read(state).map(\.takesAll) == [false, true])
    }
}
