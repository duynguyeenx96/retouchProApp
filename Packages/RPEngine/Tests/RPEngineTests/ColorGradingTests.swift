import Foundation
import RPCore
import Testing
import simd

@testable import RPEngine

/// What the docs/ADR-0032 controls do to a picture. That the kernel computes
/// the specification is `ColorRenderNodeTests`' business.
@Suite("Grading controls", .serialized)
struct ColorGradingTests {
    private typealias Node = ColorRenderNodeTests

    /// The chart after `sliders`, one RGB per probe.
    private func graded(_ sliders: ColorSliders, _ probes: [(Double, Double, Double)]) throws
        -> [(Double, Double, Double)]
    {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let width = Node.width
        var pixels = [Float](repeating: 1, count: width * Node.height * 4)
        for (i, probe) in probes.enumerated() {
            pixels[i * 4] = Float(probe.0)
            pixels[i * 4 + 1] = Float(probe.1)
            pixels[i * 4 + 2] = Float(probe.2)
        }
        let source = try SpikeTextureIO.makeTexture(
            fromFloatPixels: pixels, width: width, height: Node.height, device: context.device,
            usage: [.shaderRead, .shaderWrite])
        let destination = try SpikeTextureIO.makeTexture(
            width: width, height: Node.height, device: context.device, pixelFormat: .rgba32Float,
            usage: [.shaderRead, .shaderWrite])
        _ = try RenderGraph.standard(context: context).render(
            source: source, destination: destination, request: Node.request(sliders))
        let out = try RenderGraph.readFloat32(destination, queue: context.commandQueue)
        return probes.indices.map {
            (Double(out[$0 * 4]), Double(out[$0 * 4 + 1]), Double(out[$0 * 4 + 2]))
        }
    }

    private let greys = stride(from: 0.0, through: 1, by: 0.05).map { ($0, $0, $0) }

    @Test("Whites move the bright end, Blacks the dark end, and no tones swap places")
    func ends() throws {
        for value in [-100.0, 100] {
            let whites = try graded(ColorSliders(whites: value), greys).map(\.0)
            let blacks = try graded(ColorSliders(blacks: value), greys).map(\.0)
            #expect(abs(whites[2] - 0.1) < 0.002, "whites leave the shadows")
            #expect(abs(blacks[18] - 0.9) < 0.002, "blacks leave the highlights")
            #expect((whites[17] - 0.85) * value > 0 && (blacks[3] - 0.15) * value > 0)
            for tones in [whites, blacks] {
                #expect(zip(tones, tones.dropFirst()).allSatisfy { $0 <= $1 + 1e-4 })
            }
        }
    }

    @Test("HSL hue and luminance move their own colour and leave grey alone")
    func bands() throws {
        let green = ColorReference.hsvToRGB(hue: 120, s: 0.6, v: 0.6)
        let red = ColorReference.hsvToRGB(hue: 0, s: 0.6, v: 0.6)
        let grey = (0.5, 0.5, 0.5)
        var one = [Double](repeating: 0, count: 8)
        one[HueBand.green.rawValue] = 100
        let turned = try graded(ColorSliders(hslHue: one), [green, red, grey])
        #expect(abs(ColorReference.hue(turned[0]) - 150) < 1)
        #expect(abs(ColorReference.luminance(turned[0]) - ColorReference.luminance(green)) < 0.002)
        let lit = try graded(ColorSliders(hslLuminance: one), [green, red, grey])
        #expect(ColorReference.luminance(lit[0]) > ColorReference.luminance(green) + 0.05)
        #expect(abs(ColorReference.hue(lit[0]) - 120) < 1)
        for result in [turned, lit] {
            #expect(abs(result[1].0 - red.0) < 0.001 && abs(result[1].1 - red.1) < 0.001)
            #expect(abs(result[2].0 - 0.5) < 0.001 && abs(result[2].2 - 0.5) < 0.001)
        }
    }

    @Test("A zone tint colours its own tones, keeps brightness, and spares black and white")
    func zones() throws {
        let blue = [GradeZone.shadows: ZoneTint(hue: 240, saturation: 100)]
        let out = try graded(ColorSliders(tints: blue), greys)
        let casts = out.map { $0.2 - $0.0 }
        #expect(casts[4] > 0.05 && casts[16] < casts[4] / 4)
        #expect(abs(casts[0]) < 0.001 && abs(casts[20]) < 0.001)
        for (before, after) in zip(greys, out) {
            #expect(abs(ColorReference.luminance(after) - before.0) < 0.02)
        }
        // Balance hands tones over to the highlights.
        let leaning = try graded(ColorSliders(tints: blue, gradeBalance: 100), greys)
        #expect(leaning[8].2 - leaning[8].0 < casts[8])
        #expect(ColorSliders(tints: [.shadows: ZoneTint(hue: 90)], gradeBalance: 40).isIdentity)
    }

    @Test("The user's own curve is drawn on all channels, a channel curve on one")
    func curves() throws {
        let lift = ToneCurve([.init(0, 51), .init(255, 255)])
        let all = try graded(ColorSliders(toneCurves: [.rgb: lift]), greys)
        #expect(abs(all[0].0 - 0.2) < 0.001 && abs(all[0].2 - 0.2) < 0.001)
        let red = try graded(ColorSliders(toneCurves: [.red: lift]), greys)
        #expect(abs(red[0].0 - 0.2) < 0.001 && red[0].1 == 0)
    }

    @Test("Calibration turns its own primary, and every grey stays")
    func calibration() throws {
        let blue = ColorReference.hsvToRGB(hue: 220, s: 0.6, v: 0.6)
        let out = try graded(ColorSliders(calibration: [.blueHue: -100]), [blue] + greys)
        #expect(ColorReference.hue(out[0]) < ColorReference.hue(blue) - 5, "towards aqua")
        for (before, after) in zip(greys, out.dropFirst()) {
            #expect(abs(after.0 - before.0) < 0.001 && abs(after.2 - before.0) < 0.001)
        }
        // Magenta in the dark tones, little in the bright ones.
        let tinted = try graded(ColorSliders(calibration: [.shadowTint: 100]), greys)
        #expect(tinted[4].0 - tinted[4].1 > 0.04)
        #expect(tinted[17].0 - tinted[17].1 < (tinted[4].0 - tinted[4].1) / 4)
    }

    @Test("No setting of the calibration sliders turns a primary inside out")
    func calibrationCorners() {
        for corner in 0..<729 {
            var rest = corner
            var values = [Double](repeating: 0, count: 7)
            for axis in 0..<6 {
                values[axis] = Double(rest % 3 - 1) * 100
                rest /= 3
            }
            let m = ColorCalibration.matrix(values)
            #expect((0..<3).allSatisfy { m[$0][$0] > 0.1 } && m.determinant > 0.02, "\(values)")
            let white = m * SIMD3<Double>(repeating: 1)
            #expect(abs(white - 1).max() < 1e-9)
        }
    }

    @Test("Lightroom's four regions make a curve that keeps its ends and never turns down")
    func parametric() {
        #expect(ParametricCurve().toneCurve.isIdentity)
        #expect(ParametricCurve(shadows: 50).value(at: 0.18) > 0.2)
        #expect(ParametricCurve(highlights: -50).value(at: 0.8) < 0.79)
        for corner in 0..<81 {
            var rest = corner
            var v = [Double](repeating: 0, count: 4)
            for region in 0..<4 {
                v[region] = Double(rest % 3 - 1) * 100
                rest /= 3
            }
            let points = ParametricCurve(
                shadows: v[0], darks: v[1], lights: v[2], highlights: v[3], shadowSplit: 10,
                midtoneSplit: 41, highlightSplit: 68
            ).toneCurve.points
            #expect(points.first?.y == 0 && points.last?.y == 255)
            #expect(zip(points, points.dropFirst()).allSatisfy { $0.y <= $1.y }, "\(v)")
        }
    }
}
