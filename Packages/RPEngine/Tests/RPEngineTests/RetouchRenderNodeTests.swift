import CoreGraphics
import Foundation
import Metal
import RPCore
import Testing

@testable import RPEngine

/// The maths of RetouchShaders.metal again, in `Double`, from docs/ADR-0053.
enum RetouchReference {
    typealias RGB = SIMD3<Double>

    /// The two colours round a stroke over an outline, and which samples count.
    static func sides(of seen: [RGB], from: [RGB]) -> (own: RGB, other: RGB, counts: [Bool]) {
        func d(_ a: RGB, _ b: RGB) -> Double { ((a - b) * (a - b)).sum() }
        func mean(_ v: [RGB]) -> RGB { v.reduce(RGB(), +) / Double(v.count) }
        let all = mean(seen)
        var a = seen.max { d($0, all) < d($1, all) }!
        var b = seen.max { d($0, a) < d($1, a) }!
        for _ in 0..<3 {
            let near = seen.filter { d($0, a) < d($0, b) }
            let far = seen.filter { d($0, a) >= d($0, b) }
            (a, b) = (mean(near), mean(far))
        }
        let source = mean(from)
        let (own, other) = d(source, a) < d(source, b) ? (a, b) : (b, a)
        return (own, other, seen.map { d($0, own) <= 0.0625 * d(own, other) })
    }

    static func render(
        _ source: [Float], width: Int, height: Int, strokes: [RetouchStroke]
    ) -> [Float] {
        var picture = source.map(Double.init)
        let longSide = Double(max(width, height))
        for stroke in strokes {
            let before = picture
            func texel(_ x: Int, _ y: Int) -> RGB {
                let i = 4 * (min(height - 1, max(0, y)) * width + min(width - 1, max(0, x)))
                return RGB(before[i], before[i + 1], before[i + 2])
            }
            func value(_ x: Double, _ y: Double) -> RGB {
                let (u, v) = (x - 0.5, y - 0.5)
                let (x0, y0) = (Int(u.rounded(.down)), Int(v.rounded(.down)))
                let (fx, fy) = (u - Double(x0), v - Double(y0))
                let top = texel(x0, y0) * (1 - fx) + texel(x0 + 1, y0) * fx
                let bottom = texel(x0, y0 + 1) * (1 - fx) + texel(x0 + 1, y0 + 1) * fx
                return top * (1 - fy) + bottom * fy
            }
            let r = stroke.radius * longSide
            let line = stroke.points.map { CGPoint(x: $0.x * longSide, y: $0.y * longSide) }
            let dx = (stroke.offset.dx * longSide).rounded()
            let dy = (stroke.offset.dy * longSide).rounded()
            let outline = RetouchOutline.samples(of: line, radius: r)
            func mean(_ s: RetouchOutline.Sample, _ ox: Double, _ oy: Double) -> RGB {
                var sum = RGB()
                for i in -1...1 {
                    for j in -1...1 {
                        let (a, b) = (0.1 * r * Double(i), 0.075 * r * Double(j))
                        sum += value(
                            s.point.x + ox + a * s.normal.dx - b * s.normal.dy,
                            s.point.y + oy + a * s.normal.dy + b * s.normal.dx)
                    }
                }
                return sum / 9
            }
            let seen = outline.map { mean($0, 0, 0) }
            let from = outline.map { mean($0, dx, dy) }
            let ring = zip(seen, from).map { $0 - $1 }
            let keeps = stroke.mode == .remove && stroke.keepsOutline
            let sides = keeps ? sides(of: seen, from: from) : nil
            for y in 0..<height {
                for x in 0..<width {
                    let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                    let d = RetouchOutline.distance(from: p, to: line)
                    guard d < r else { continue }
                    var made = texel(x + Int(dx), y + Int(dy))
                    if stroke.mode.blends {
                        var (sum, weights) = (RGB(), 0.0)
                        for (k, s) in outline.enumerated()
                        where sides?.counts[k] ?? true && s.point.x >= 0 && s.point.y >= 0 && s.point.x <= Double(width)
                            && s.point.y <= Double(height)
                        {
                            let w = 1 / (pow(p.x - s.point.x, 2) + pow(p.y - s.point.y, 2))
                            sum += w * ring[k]
                            weights += w
                        }
                        made += sum / weights
                    }
                    let edge = max(stroke.feather * r, 0.5)
                    let t = min(1, max(0, (d - (r - edge)) / edge))
                    var w = stroke.opacity * (1 - t * t * (3 - 2 * t))
                    let i = 4 * (y * width + x)
                    let own = texel(x, y)
                    if let sides {
                        func length(_ v: RGB) -> Double { (v * v).sum().squareRoot() }
                        let share = min(
                            1, max(0, (length(own - sides.other) / length(sides.own - sides.other)
                                - 0.08) / 0.84))
                        made = sides.other + (made - sides.other) * share
                        let u = min(1, share / 0.25)
                        w *= u * u * (3 - 2 * u)
                    }
                    for c in 0..<3 { picture[i + c] = own[c] + (made[c] - own[c]) * w }
                }
            }
        }
        return picture.map(Float.init)
    }
}

/// The strokes of the "Tẩy vết" tool (docs/ADR-0053).
@Suite("Retouch strokes", .serialized)
struct RetouchRenderNodeTests {
    static let width = 240
    static let height = 160

    /// Skin-like: a slope of light with fine grain, and a dark scratch across it.
    static func picture(width: Int = width, height: Int = height, scratch: Bool = true) -> [Float] {
        let scale = Double(width) / Double(Self.width)
        var out = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (u, v) = ((Double(x) + 0.5) / scale, (Double(y) + 0.5) / scale)
                let light = 0.45 + 0.3 * u / 240 + 0.1 * v / 160
                let grain = 0.012 * sin(u * 1.9) * cos(v * 2.3)
                var value = light + grain
                if scratch, abs(v - 80 - 6 * sin(u / 25)) < 2.5, u > 60, u < 180 { value -= 0.25 }
                let i = 4 * (y * width + x)
                out[i] = Float(value)
                out[i + 1] = Float(value * 0.8)
                out[i + 2] = Float(value * 0.7)
            }
        }
        return out
    }

    /// Along the scratch of ``picture(width:height:scratch:)``.
    static let path: [CGPoint] = stride(from: 54.0, through: 186.0, by: 6).map {
        CGPoint(x: $0 / 240, y: (80 + 6 * sin($0 / 25)) / 240)
    }

    static func stroke(_ mode: RetouchMode, dy: Double = 24, points: [CGPoint] = path)
        -> RetouchStroke
    {
        RetouchStroke(
            mode: mode, points: points, radius: 7.0 / 240, offset: CGVector(dx: 0, dy: dy / 240))
    }

    static func run(
        _ source: [Float], _ strokes: [RetouchStroke], width: Int = width, height: Int = height
    ) throws -> [Float]? {
        guard let context = SpikeS3Support.context else { return nil }
        // Only the node's birth reads the flag.
        let graph = try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            return RenderGraph(context: context, nodes: [try RetouchRenderNode(context: context)])
        }
        var state = EditState()
        RetouchStrokes.write(strokes, into: &state)
        return try graph.renderPixels(
            source, width: width, height: height, request: RenderRequest(editState: state)
        ).pixels
    }

    static func green(_ pixels: [Float], _ x: Int, _ y: Int, width: Int = width) -> Float {
        pixels[4 * (y * width + x) + 1]
    }

    static func worst(_ a: [Float], _ b: [Float], where counts: (Int, Int) -> Bool) -> Float {
        var worst: Float = 0
        for y in 0..<height {
            for x in 0..<width where counts(x, y) {
                for c in 0..<3 {
                    let i = 4 * (y * width + x) + c
                    worst = max(worst, abs(a[i] - b[i]))
                }
            }
        }
        return worst
    }

    // MARK: - The document

    @Test("The shader structs have the layout RetouchShaders.metal declares")
    func layout() {
        #expect(MemoryLayout<RetouchSampleGPU>.stride == 16)
        #expect(MemoryLayout<RetouchParams>.stride == 80)
    }

    @Test("Strokes round-trip with the photo, stay out of presets, and a broken one is skipped")
    func storage() throws {
        var clone = Self.stroke(.clone)
        clone.feather = 0
        clone.opacity = 0.5
        let strokes = [Self.stroke(.remove), clone]
        var state = EditState()
        RetouchStrokes.write(strokes, into: &state)
        let decoded = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(state))
        #expect(RetouchStrokes.read(decoded) == strokes)
        let preset = try JSONEncoder().encode(Preset(name: "p", from: state))
        #expect(!String(decoding: preset, as: UTF8.self).contains(RetouchStrokes.key))

        guard case .array(var entries)? = state.perImage[RetouchStrokes.key] else {
            Issue.record("not an array")
            return
        }
        entries.insert(.object(["mode": .string("paint")]), at: 0)
        entries.insert(.string("?"), at: 1)
        state.perImage[RetouchStrokes.key] = .array(entries)
        #expect(RetouchStrokes.read(state) == strokes)

        RetouchStrokes.write([], into: &state)
        #expect(state.isDefault)
    }

    @Test("A drag keeps its shape with few points; a shaky click is a dab")
    func simplified() {
        let line = (0...200).map { CGPoint(x: 0.1 + 0.002 * Double($0), y: 0.3) }
        #expect(RetouchStroke.simplified(line, radius: 0.01).count == 2)
        let bend = line + (1...100).map { CGPoint(x: 0.5, y: 0.3 + 0.002 * Double($0)) }
        let kept = RetouchStroke.simplified(bend, radius: 0.01)
        #expect(kept.count == 3)
        for point in bend { #expect(RetouchOutline.distance(from: point, to: kept) < 0.0006) }
        let shaky = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5002, y: 0.5001)]
        #expect(RetouchStroke.simplified(shaky, radius: 0.01).count == 1)
        let wild = (0..<4000).map {
            CGPoint(x: Double($0) / 4000, y: $0.isMultiple(of: 2) ? 0.1 : 0.4)
        }
        let most = RetouchStroke.simplified(wild, radius: 0.01)
        #expect(most.count == RetouchStroke.maximumPoints && most.last == wild.last)
    }

    @Test("The outline runs round the outside only, evenly, whatever the shape")
    func outline() {
        #expect(RetouchOutline.samples(of: [CGPoint(x: 0.5, y: 0.5)], radius: 0.02).count == 32)
        let loop = (0...40).map { step in
            let angle = Double(step) / 40 * 2 * .pi
            return CGPoint(x: 0.5 + 0.1 * cos(angle), y: 0.5 + 0.1 * sin(2 * angle))
        }
        for shape in [Self.path, loop] {
            let samples = RetouchOutline.samples(of: shape, radius: 0.02)
            #expect(samples.count > 60 && samples.count < 2 * RetouchOutline.maximumSamples)
            for sample in samples {
                let away = RetouchOutline.distance(from: sample.point, to: shape)
                #expect(abs(away - 0.023) < 0.00003)
            }
        }
    }

    @Test("A stroke and its source are found under the pointer, the newest first")
    func hits() {
        let strokes = [Self.stroke(.heal), Self.stroke(.clone, points: [Self.path[4]])]
        #expect(RetouchStrokes.index(at: Self.path[4], in: strokes) == 1)
        #expect(RetouchStrokes.index(at: Self.path[12], in: strokes) == 0)
        #expect(RetouchStrokes.index(at: CGPoint(x: 0.5, y: 0.1), in: strokes) == nil)
        let source = CGPoint(x: Self.path[12].x, y: Self.path[12].y + 24 / 240)
        #expect(strokes[0].sourceContains(source))
        #expect(!strokes[0].contains(source))
    }

    // MARK: - The picture

    @Test("GPU against the Double reference", arguments: RetouchMode.allCases.filter(\.needsSource))
    func golden(mode: RetouchMode) throws {
        let source = Self.picture()
        var second = Self.stroke(mode, dy: -20, points: [CGPoint(x: 0.03, y: 0.2)])
        second.opacity = 0.7
        second.feather = 0
        let strokes = [Self.stroke(mode), second]
        guard let out = try Self.run(source, strokes) else { return }
        let reference = RetouchReference.render(
            source, width: Self.width, height: Self.height, strokes: strokes)
        var sum = 0.0
        for (a, b) in zip(out, reference) { sum += pow(Double(a) - Double(b), 2) }
        let psnr = -10 * log10(max(sum / Double(out.count), 1e-20))
        print("retouch \(mode.rawValue): \(psnr) dB")
        #expect(psnr >= 45)
    }

    @Test("Vá takes the scratch out and keeps the light and the grain")
    func heals() throws {
        let source = Self.picture()
        let clean = Self.picture(scratch: false)
        guard let out = try Self.run(source, [Self.stroke(.remove)]) else { return }
        let before = Self.worst(source, clean) { _, _ in true }
        let after = Self.worst(out, clean) { _, _ in true }
        print("retouch scratch: worst \(before) -> \(after)")
        #expect(before > 0.2)
        // Twice the grain at most: the source's own, out of step with the place's.
        #expect(after < 0.03)
    }

    @Test("Sao chép is the source as it is; nothing outside the stroke moves")
    func clones() throws {
        let source = Self.picture()
        guard let out = try Self.run(source, [Self.stroke(.clone)]) else { return }
        for x in stride(from: 70, to: 170, by: 10) {
            let y = Int(80 + 6 * sin(Double(x) / 25))
            #expect(abs(Self.green(out, x, y) - Self.green(source, x, y + 24)) < 0.001)
        }
        let line = Self.path.map { CGPoint(x: $0.x * 240, y: $0.y * 240) }
        let moved = Self.worst(out, try #require(try Self.run(source, []))) { x, y in
            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            return RetouchOutline.distance(from: p, to: line) >= 7
        }
        #expect(moved == 0)
    }

    @Test("A stroke can take its picture from what an earlier one repaired")
    func inOrder() throws {
        let source = Self.picture()
        let dab = Self.stroke(.clone, dy: 40, points: [CGPoint(x: 0.5, y: 40.0 / 240)])
        guard let alone = try Self.run(source, [dab]),
            let after = try Self.run(source, [Self.stroke(.remove), dab])
        else { return }
        // The scratch runs through the middle of this dab's source.
        let clean = Self.picture(scratch: false)
        let expected = Self.green(clean, 120, 75)
        #expect(Self.green(alone, 120, 35) < expected - 0.1)
        #expect(abs(Self.green(after, 120, 35) - expected) < 0.03)
    }

    @Test("The canvas and a picture three times as large agree")
    func sizes() throws {
        let strokes = [Self.stroke(.heal)]
        guard let small = try Self.run(Self.picture(), strokes),
            let large = try Self.run(
                Self.picture(width: 720, height: 480), strokes, width: 720, height: 480)
        else { return }
        for x in stride(from: 50, to: 190, by: 7) {
            for y in stride(from: 66, to: 96, by: 3) {
                let there = Self.green(large, 3 * x + 1, 3 * y + 1, width: 720)
                #expect(abs(Self.green(small, x, y) - there) < 0.025)
            }
        }
    }

    @Test("At the photo's edge, and with the source half off it, the numbers stay sound")
    func edges() throws {
        let strokes = [
            RetouchStroke(
                mode: .heal, points: [CGPoint(x: 0, y: 0), CGPoint(x: 0.2, y: 0)], radius: 0.05,
                offset: CGVector(dx: -0.1, dy: 0.02)),
            RetouchStroke(
                mode: .heal, points: [CGPoint(x: 2, y: 2)], radius: 0.05,
                offset: CGVector(dx: 0.1, dy: 0), keepsOutline: true),
        ]
        guard let out = try Self.run(Self.picture(), strokes) else { return }
        #expect(out.allSatisfy { $0.isFinite && $0 > 0 && $0 < 1.2 })
    }

    // MARK: - Where the source comes from

    static func image(_ pixels: [Float], width: Int = width, height: Int = height) throws -> CGImage {
        var bytes = pixels.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) }
        let context = try #require(
            CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test("Xoá finds a clean place on the photo, and another when that one is turned down")
    func chooses() throws {
        let image = try Self.image(Self.picture())
        let clean = Self.picture(scratch: false)
        var tried: [CGVector] = []
        for _ in 0..<4 {
            let start = CFAbsoluteTimeGetCurrent()
            let way = try #require(
                RetouchSource.choose(for: Self.path, radius: 7.0 / 240, in: image, tried: tried))
            print("retouch source: \(way.offset.dx * 240), \(way.offset.dy * 240) in "
                + "\((CFAbsoluteTimeGetCurrent() - start) * 1000) ms")
            #expect(!tried.contains { hypot($0.dx - way.offset.dx, $0.dy - way.offset.dy) < 7.0 / 240 })
            tried.append(way.offset)
            var stroke = Self.stroke(.remove)
            stroke.offset = way.offset
            #expect(!way.keepsOutline)
            guard let out = try Self.run(Self.picture(), [stroke]) else { return }
            #expect(Self.worst(out, clean) { _, _ in true } < 0.05)
        }
    }

    @Test("Xoá stays on the photo and says when there is no room")
    func choosesWithin() throws {
        let image = try Self.image(Self.picture(scratch: false))
        let corner = [CGPoint(x: 0.04, y: 0.04)]
        let way = try #require(RetouchSource.choose(for: corner, radius: 0.03, in: image)).offset
        #expect(0.04 + way.dx >= 0.03 && 0.04 + way.dy >= 0.03)
        #expect(RetouchSource.choose(for: [CGPoint(x: 0.5, y: 0.3)], radius: 0.4, in: image) == nil)
    }

    // MARK: - Over an outline

    /// ``picture(width:height:scratch:)`` with a blue wall behind it below a slanted
    /// line, and a red mark on the skin right at that line.
    static func wall(mark: Bool) -> [Float] {
        var out = picture(scratch: false)
        for y in 0..<height {
            for x in 0..<width {
                let i = 4 * (y * width + x)
                let below = Double(y) + 0.5 - (70 + 0.15 * Double(x))
                let skin = Float(min(1, max(0, 0.5 - below / 2)))
                if mark, below > -9, below < 0, x > 90, x < 150 {
                    out[i + 1] -= 0.15
                    out[i + 2] -= 0.15
                }
                for (c, wall) in [Float(0.5), 0.8, 0.9].enumerated() {
                    out[i + c] = wall + (out[i + c] - wall) * skin
                }
            }
        }
        return out
    }

    @Test("Xoá along an outline takes the mark off and leaves the outline where it was")
    func alongAnOutline() throws {
        let (marked, clean) = (Self.wall(mark: true), Self.wall(mark: false))
        let line = [CGPoint(x: 88.0 / 240, y: 79.0 / 240), CGPoint(x: 152.0 / 240, y: 88.6 / 240)]
        let choice = try #require(
            RetouchSource.choose(for: line, radius: 8.0 / 240, in: try Self.image(marked)))
        #expect(choice.keepsOutline)
        // Up, into the skin.
        #expect(choice.offset.dy < 0)
        let stroke = RetouchStroke(
            mode: .remove, points: line, radius: 8.0 / 240, offset: choice.offset,
            keepsOutline: true)
        guard let out = try Self.run(marked, [stroke]) else { return }
        // The pixels the outline itself runs through mix mark and wall.
        func isClear(_ x: Int, _ y: Int) -> Bool {
            x > 95 && x < 145 && abs(Double(y) + 0.5 - (70 + 0.15 * Double(x))) > 2
        }
        let before = Self.worst(marked, clean, where: isClear)
        let after = Self.worst(out, clean, where: isClear)
        let wall = Self.worst(out, clean) { x, y in
            Double(y) + 0.5 > 72 + 0.15 * Double(x)
        }
        print("retouch outline: worst \(before) -> \(after), behind it \(wall)")
        #expect(before > 0.12 && after < 0.03 && wall < 0.005)

        let reference = RetouchReference.render(
            marked, width: Self.width, height: Self.height, strokes: [stroke])
        #expect(Self.worst(out, reference) { _, _ in true } < 0.002)
        // The user's own source is blended as it is.
        var own = stroke
        own.mode = .heal
        guard let blended = try Self.run(marked, [own]) else { return }
        own.keepsOutline = false
        #expect(try Self.run(marked, [own]) == blended)
    }

    /// ``wall(mark:)`` without its mark but with a lump of skin sticking out of it.
    static func lump() -> [Float] {
        var out = wall(mark: false)
        let skin = picture(scratch: false)
        for y in 0..<height {
            for x in 0..<width where hypot(Double(x) - 120, Double(y) - 88) < 6 {
                for c in 0..<3 { out[4 * (y * width + x) + c] = skin[4 * (y * width + x) + c] }
            }
        }
        return out
    }

    @Test(
        "Xoá takes away what sticks out of an outline, also when the brush was too thin or scrubbed",
        arguments: [
            (8.0, [(120.0, 90.0)]), (5.0, [(112.0, 91.0), (128.0, 93.0)]),
            (5.0, [(112.0, 91.0), (128.0, 93.0), (114.0, 90.0), (127.0, 94.0)]),
        ])
    func lumpAtAnOutline(radius: Double, places: [(Double, Double)]) throws {
        let (marked, clean) = (Self.lump(), Self.wall(mark: false))
        let points = places.map { CGPoint(x: $0.0 / 240, y: $0.1 / 240) }
        let image = try Self.image(marked)
        let choice = try #require(
            RetouchSource.choose(for: points, radius: radius / 240, in: image, widest: 0.06))
        #expect(!choice.keepsOutline)
        #expect((choice.radius ?? 0) >= radius / 240)
        let stroke = RetouchStroke(
            mode: .remove, points: points, radius: choice.radius ?? radius / 240,
            offset: choice.offset)
        guard let out = try Self.run(marked, [stroke]) else { return }
        let before = Self.worst(marked, clean) { _, _ in true }
        let after = Self.worst(out, clean) { _, _ in true }
        print("retouch lump: worst \(before) -> \(after)")
        #expect(before > 0.3 && after < 0.15)
        // Only Xoá may take more than was painted.
        let plain = RetouchSource.choose(for: points, radius: radius / 240, in: image)
        #expect(plain?.radius == nil || plain?.radius == radius / 240)
    }

    @Test("A hair that runs out of the stroke is not an outline")
    func hairIsNoOutline() throws {
        let short = Array(Self.path[6..<14])
        let choice = try #require(
            RetouchSource.choose(for: short, radius: 7.0 / 240, in: try Self.image(Self.picture())))
        #expect(!choice.keepsOutline)
    }
}
