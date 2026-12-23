import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// "Cọ da" (docs/ADR-0040): passes add up, it works where it passed and nowhere
/// else, with no face and no skin found, and pores survive it.
@Suite("Skin paint", .serialized)
struct SkinPaintTests {
    typealias Tone = SkinToneTests
    static let width = SkinToneTests.width
    static let height = SkinToneTests.height
    static let size = CGSize(width: width, height: height)

    static func withFlags(_ body: () throws -> Void) rethrows {
        let flags = RPEngineTestFlags.enter {
            RPEngineFeatureFlags.enableSkinRenderGraph()
            RPEngineFeatureFlags.manualMask = true
        }
        defer {
            flags.leave {
                RPEngineFeatureFlags.manualMask = false
                RPEngineFeatureFlags.disableSkinRenderGraph()
            }
        }
        try body()
    }

    static func stroke(
        _ target: ManualMaskStroke.Target, _ points: [CGPoint], radius: Double = 24,
        hardness: Double = 0.5, flow: Double = 0.3, mode: BrushMode = .add
    ) -> ManualMaskStroke {
        BrushStroke(
            radius: radius, hardness: hardness, flow: flow, mode: mode,
            points: points.map { BrushPoint(location: $0) }
        ).normalized(imageSize: size, target: target)
    }

    static let across = [CGPoint(x: 100, y: 110), CGPoint(x: 220, y: 110)]

    static func render(
        _ paint: SkinPaintCoverage?, source: [Float]? = nil, width: Int = width,
        height: Int = height, shows: ManualMaskStroke.Target? = nil,
        gates: [any RenderGateMask] = []
    ) throws -> [Float]? {
        guard let context = SpikeS3Support.context else { return nil }
        var request = RenderRequest(editState: EditState(), faces: [], quality: .preview)
        request.skinPaint = paint
        request.showsSkinPaint = shows
        request.gateMasks = gates
        return try RenderGraph.standard(context: context).renderPixels(
            source ?? Tone.picture(), width: width, height: height, request: request
        ).0
    }

    static func render(_ strokes: [ManualMaskStroke], source: [Float]? = nil) throws -> [Float]? {
        guard let context = SpikeS3Support.context else { return nil }
        return try render(
            SkinPaintCoverage.rasterize(strokes, width: width, height: height, context: context),
            source: source)
    }

    /// How much "Sáng lên" painted at a point, read back out of the picture.
    static func amount(_ pixels: [Float], _ x: Int, _ y: Int = 110) -> Double {
        let was = Double(Tone.picture()[(y * width + x) * 4 + 1])
        return log(log(Double(pixels[(y * width + x) * 4 + 1])) / log(was)) / log(0.7)
    }

    @Test("A pass adds its share of what is left, over the last one or within one stroke")
    func buildsUp() throws {
        try Self.withFlags {
            guard let once = try Self.render([Self.stroke(.lighten, Self.across)]) else { return }
            #expect(abs(Self.amount(once, 130) - 0.3) < 0.03, "\(Self.amount(once, 130))")
            let twice = try #require(
                try Self.render(Array(repeating: Self.stroke(.lighten, Self.across), count: 2)))
            #expect(abs(Self.amount(twice, 130) - 0.51) < 0.04, "\(Self.amount(twice, 130))")
            let backAndForth = try #require(
                try Self.render([
                    Self.stroke(
                        .lighten, [Self.across[0], Self.across[1], Self.across[0], Self.across[1]])
                ]))
            #expect(abs(Self.amount(backAndForth, 130) - 0.657) < 0.05)
            // A click is one pass too.
            let click = try #require(
                try Self.render([Self.stroke(.lighten, [CGPoint(x: 130, y: 110)])]))
            #expect(abs(Self.amount(click, 130) - 0.3) < 0.03, "\(Self.amount(click, 130))")
            // Never past what the brush can do, however often it passes.
            let often = try #require(
                try Self.render(Array(repeating: Self.stroke(.lighten, Self.across), count: 40)))
            #expect(Self.amount(often, 130) > 0.98 && Self.amount(often, 130) < 1.01)
            // "Tẩy bớt" takes the same share off.
            let rubbed = try #require(
                try Self.render([
                    Self.stroke(.lighten, Self.across), Self.stroke(.lighten, Self.across),
                    Self.stroke(.lighten, Self.across, mode: .subtract),
                ]))
            #expect(abs(Self.amount(rubbed, 130) - 0.51 * 0.7) < 0.04)
        }
    }

    @Test("Painting live, reopening the project and exporting give the same picture")
    func replay() throws {
        try Self.withFlags {
            guard let context = SpikeS3Support.context else { return }
            let live = SkinPaintSession(context: context, width: Self.width, height: Self.height)
            #expect(live.coverage == nil)
            for (target, points) in [
                (ManualMaskStroke.Target.redness, Self.across), (.lighten, [Self.across[0]]),
            ] {
                try live.beginStroke(
                    BrushStroke(
                        radius: 24, hardness: 0.5, flow: 0.3, mode: .add,
                        points: [BrushPoint(location: points[0])]), painting: target)
                for step in 1...10 where points.count > 1 {
                    let t = Double(step) / 10
                    live.extendStroke(
                        to: BrushPoint(
                            location: CGPoint(x: points[0].x + t * (points[1].x - points[0].x), y: 110)))
                }
                let ended = try #require(live.endStroke())
                #expect(ended.target == target)
            }
            let shown = try #require(try Self.render(live.coverage))
            let reopened = try #require(
                try Self.render([
                    Self.stroke(
                        .redness, (0...10).map { CGPoint(x: 100 + 12 * Double($0), y: 110) }),
                    Self.stroke(.lighten, [Self.across[0]]),
                ]))
            let worst = zip(shown, reopened).map { abs($0 - $1) }.max() ?? 1
            #expect(worst < 0.004, "\(worst)")

            // Undo to nothing leaves nothing.
            try live.replaceStrokes([])
            #expect(live.coverage == nil)
        }
    }

    @Test("It works only where it passed, with no face, and no gate holds it back")
    func onlyWherePainted() throws {
        try Self.withFlags {
            let source = Tone.picture()
            for target in ManualMaskStroke.Target.retouching {
                guard let out = try Self.render([Self.stroke(target, Self.across, flow: 0.9)]) else {
                    return
                }
                var outside: Float = 0
                for y in 0..<Self.height {
                    for x in 0..<Self.width where abs(y - 110) > 26 || x < 73 || x > 247 {
                        outside = max(
                            outside,
                            Tone.distance(Tone.colour(out, x, y), Tone.colour(source, x, y)))
                    }
                }
                #expect(outside < 0.002, "\(target): \(outside)")
            }
            // "Khử đỏ" finds the healthy colour from the skin beside the stroke.
            let calmed = try #require(
                try Self.render(Array(repeating: Self.stroke(.redness, Self.across, flow: 0.9), count: 2)))
            let patch = Tone.colour(calmed, 160, 110)
            // Red over green: 1.45 for the skin, 2 for the patch.
            #expect(abs(patch.x / patch.y - Tone.skin.x / Tone.skin.y) < 0.06, "\(patch)")
            #expect(patch.y > Tone.red.y + 0.05, "\(patch)")
            #expect(Tone.distance(Tone.colour(calmed, 120, 110), Tone.skin) < 0.015)
        }
    }

    @Test("Lighten and darken undo each other")
    func dodgeAndBurn() throws {
        try Self.withFlags {
            guard
                let out = try Self.render([
                    Self.stroke(.lighten, Self.across), Self.stroke(.darken, Self.across),
                ])
            else { return }
            let source = Tone.picture()
            #expect((zip(out, source).map { abs($0 - $1) }.max() ?? 1) < 0.004)
            let burnt = try #require(try Self.render([Self.stroke(.darken, Self.across)]))
            #expect(Tone.colour(burnt, 130, 110).y < Tone.skin.y - 0.03)
        }
    }

    /// Pores: a one-pixel pattern. Unevenness: waves of 12 pixels.
    @Test("However often it passes, smoothing takes the blotches and leaves the pores")
    func pores() throws {
        try Self.withFlags {
            var source: [Float] = []
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let pore: Float = (x + y) % 2 == 0 ? 0.03 : -0.03
                    let blotch = 0.03 * sin(Float(x) * 2 * .pi / 12) * sin(Float(y) * 2 * .pi / 12)
                    let c = Tone.skin + pore + blotch
                    source += [c.x, c.y, c.z, 1]
                }
            }
            let many = Array(repeating: Self.stroke(.smooth, Self.across, flow: 0.6), count: 6)
            let red = Array(repeating: Self.stroke(.redness, Self.across, flow: 0.6), count: 6)
            guard let out = try Self.render(many), out.count == source.count,
                let smoothed = try Self.render(many, source: source),
                let calmed = try Self.render(red, source: source)
            else { return }
            /// Standard deviation of the fine pattern and of the rest, along the stroke.
            func measure(_ pixels: [Float]) -> (pores: Float, blotches: Float) {
                var fine: Float = 0
                var coarse: Float = 0
                var n: Float = 0
                for y in 104...115 {
                    for x in 124..<196 {
                        func g(_ dx: Int, _ dy: Int) -> Float { Tone.colour(pixels, x + dx, y + dy).y }
                        // The mean of a 2x2 block has none of the pattern.
                        let mean = (g(0, 0) + g(1, 0) + g(0, 1) + g(1, 1)) / 4
                        fine += (g(0, 0) - mean) * (g(0, 0) - mean)
                        coarse += (mean - Tone.skin.y) * (mean - Tone.skin.y)
                        n += 1
                    }
                }
                return ((fine / n).squareRoot(), (coarse / n).squareRoot())
            }
            let was = measure(source)
            let now = measure(smoothed)
            #expect(now.pores > 0.93 * was.pores, "\(now.pores / was.pores)")
            #expect(now.blotches < 0.6 * was.blotches, "\(now.blotches / was.blotches)")
            #expect(measure(calmed).pores > 0.95 * was.pores)
        }
    }

    @Test("“Lông tơ” takes fine hairs off, light or dark, and leaves pores and shadow edges")
    func fuzz() throws {
        try Self.withFlags {
            /// Hairs across the stroke, light then dark; a row of pores; an edge.
            func offset(_ x: Int, _ y: Int) -> Float {
                if (118...150).contains(x) {
                    // Slanted lines 9 pixels apart, as wide as a lens draws a hair.
                    let along = (Float(x) + Float(y) / 2).truncatingRemainder(dividingBy: 9) - 4.5
                    let across = along * 0.894
                    return (x < 135 ? 0.12 : -0.12) * exp(-across * across / (2 * 0.6 * 0.6))
                }
                if (160...180).contains(x), x % 6 < 2, y % 6 < 2 { return -0.08 }
                return x >= 200 ? -0.15 : 0
            }
            var source: [Float] = []
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let c = Tone.skin + offset(x, y)
                    source += [c.x, c.y, c.z, 1]
                }
            }
            guard
                let out = try Self.render(
                    Array(repeating: Self.stroke(.fuzz, Self.across, flow: 0.6), count: 6),
                    source: source)
            else { return }
            /// How far from plain skin, before and after.
            func contrast(_ pixels: [Float], _ columns: ClosedRange<Int>, _ plain: Float = 0) -> Float {
                var sum: Float = 0
                for y in 104...115 {
                    for x in columns {
                        let d = Tone.colour(pixels, x, y).y - Tone.skin.y - plain
                        sum += d * d
                    }
                }
                return sum.squareRoot()
            }
            for hairs in [120...132, 137...148] {
                let left = contrast(out, hairs) / contrast(source, hairs)
                #expect(left < 0.4, "\(hairs): \(left)")
            }
            let pores = contrast(out, 160...180) / contrast(source, 160...180)
            #expect(pores > 0.85, "\(pores)")
            for x in 194...206 {
                let moved = abs(Tone.colour(out, x, 110).y - Tone.colour(source, x, 110).y)
                #expect(moved < 0.01, "\(x): \(moved)")
            }
        }
    }

    @Test("“Hiện chỗ đã tô” shows that brush's strokes and only those")
    func tint() throws {
        try Self.withFlags {
            guard let context = SpikeS3Support.context else { return }
            let paint = try SkinPaintCoverage.rasterize(
                [Self.stroke(.smooth, Self.across, flow: 0.9)], width: Self.width,
                height: Self.height, context: context)
            let out = try #require(try Self.render(paint, shows: .smooth))
            #expect(Tone.colour(out, 130, 110).y < Tone.skin.y - 0.1)
            #expect(Tone.distance(Tone.colour(out, 130, 30), Tone.skin) < 0.002)
        }
    }

    @Test("An export at twice the size paints the same places as strongly")
    func resolution() throws {
        try Self.withFlags {
            guard let context = SpikeS3Support.context else { return }
            let strokes = [Self.stroke(.lighten, Self.across), Self.stroke(.darken, [CGPoint(x: 260, y: 60)])]
            let small = try #require(try Self.render(strokes))
            let source = Tone.picture()
            var big: [Float] = []
            for y in 0..<Self.height * 2 {
                for x in 0..<Self.width * 2 {
                    let i = ((y / 2) * Self.width + x / 2) * 4
                    big += source[i..<i + 4]
                }
            }
            let out = try #require(
                try Self.render(
                    SkinPaintCoverage.rasterize(
                        strokes, width: Self.width * 2, height: Self.height * 2, context: context),
                    source: big, width: Self.width * 2, height: Self.height * 2))
            for (x, y) in [(130, 110), (130, 126), (200, 110), (260, 60), (260, 74), (260, 120)] {
                let a = small[(y * Self.width + x) * 4 + 1]
                let b = out[(y * 2 * Self.width * 2 + x * 2) * 4 + 1]
                #expect(abs(a - b) < 0.01, "\(x),\(y): \(a) \(b)")
            }
        }
    }
}
