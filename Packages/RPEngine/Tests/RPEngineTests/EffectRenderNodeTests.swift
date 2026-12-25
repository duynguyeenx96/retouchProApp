import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// docs/ADR-0036. What the effects do to a picture; there is no `Double`
/// reference for these two nodes.
@Suite("Texture, Clarity, Dehaze, vignette, grain", .serialized)
struct EffectRenderNodeTests {
    typealias Key = EffectSliders.Key
    private let width = 2000
    private let height = 1200

    /// Renders grey levels given per pixel; returns red.
    private func render(
        _ values: [String: Double], look: [String: Double] = [:], lookAmount: Double = 100,
        crop: PhotoCrop = PhotoCrop(), size: (Int, Int)? = nil,
        _ tone: (Int, Int) -> Double
    ) throws -> (Int, Int) -> Double {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let (w, h) = size ?? (width, height)
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = Float(tone(x, y))
                for i in 0..<3 { pixels[(y * w + x) * 4 + i] = v }
            }
        }
        var state = EditState()
        for (key, value) in values {
            state.setSlider(key, in: EditState.SectionKey.color, to: value)
        }
        if !look.isEmpty {
            state.setLook(
                Preset(
                    name: "p", group: "Màu", collection: nil,
                    sections: [
                        EditState.SectionKey.color: EditSection(
                            values: look.mapValues { .number($0) })
                    ]), amount: lookAmount)
        }
        state.crop = crop
        let out = try RenderGraph.standard(context: context).renderPixels(
            pixels, width: w, height: h, request: RenderRequest(editState: state)
        ).pixels
        return { x, y in Double(out[(y * w + x) * 4]) }
    }

    @Test("At 0 neither node runs")
    func inactive() {
        #expect(!EffectSliders(EditState()).changesDetail && !EffectSliders(EditState()).changesFinish)
        var state = EditState()
        state.setSlider(Key.vignetteReach, in: EditState.SectionKey.color, to: 40)
        state.setSlider(Key.grainSize, in: EditState.SectionKey.color, to: 40)
        #expect(!EffectSliders(state).changesFinish, "a place without an amount")
    }

    @Test("A flat grey has no texture or local contrast to change")
    func flat() throws {
        for value in [-100.0, 100] {
            let out = try render([Key.texture: value, Key.clarity: value]) { _, _ in 0.4 }
            for x in stride(from: 0, to: width, by: 37) { #expect(abs(out(x, 600) - 0.4) < 0.001) }
        }
    }

    @Test("Texture works on fine detail, Clarity on broad shapes")
    func scales() throws {
        // Contrast of a wave, by its period in pixels.
        func contrast(_ values: [String: Double], period: Double) throws -> Double {
            let out = try render(values) { x, _ in 0.5 + 0.04 * sin(Double(x) * 2 * .pi / period) }
            let row = (600..<1400).map { out($0, 600) }
            return (row.max()! - row.min()!) / 0.08
        }
        #expect(try contrast([Key.texture: 100], period: 6) > 1.3)
        #expect(try contrast([Key.texture: -100], period: 6) < 0.7)
        #expect(abs(try contrast([Key.texture: 100], period: 200) - 1) < 0.05)
        #expect(try contrast([Key.clarity: 100], period: 60) > 1.3)
        #expect(try contrast([Key.clarity: -100], period: 60) < 0.7)
    }

    @Test("Clarity leaves no bright or dark band along a strong edge")
    func halo() throws {
        let out = try render([Key.clarity: 100]) { x, _ in x < 1000 ? 0.25 : 0.75 }
        let worst = (0..<width).map { abs(out($0, 600) - ($0 < 1000 ? 0.25 : 0.75)) }.max()!
        #expect(worst < 0.05, "\(worst)")
    }

    @Test("Dehaze pulls a veiled picture apart, and less than nothing adds a veil")
    func dehaze() throws {
        let veiled: (Int, Int) -> Double = { x, _ in 0.5 + 0.3 * Double(x) / 2000 }
        let clear = try render([Key.dehaze: 60], veiled)
        #expect(clear(1900, 600) - clear(100, 600) > veiled(1900, 0) - veiled(100, 0) + 0.02)
        #expect(clear(100, 600) < 0.45)
        let misty = try render([Key.dehaze: -60]) { _, _ in 0.1 }
        #expect(misty(1000, 600) > 0.15)
        let white = try render([Key.dehaze: 100]) { _, _ in 1 }
        #expect(white(1000, 600) > 0.99)
    }

    @Test("The vignette sits on what the crop leaves")
    func vignette() throws {
        let whole = try render([Key.vignette: -80]) { _, _ in 0.6 }
        #expect(abs(whole(1000, 600) - 0.6) < 0.003)
        #expect(whole(5, 5) < 0.4)
        let bright = try render([Key.vignette: -30]) { _, _ in 0.95 }
        let grey = try render([Key.vignette: -30]) { _, _ in 0.6 }
        #expect(bright(5, 5) / 0.95 > grey(5, 5) / 0.6 + 0.1, "bright tones give way last")
        #expect(try render([Key.vignette: 50]) { _, _ in 0.4 }(5, 5) > 0.7)
        #expect(abs(whole(5, 5) - whole(1994, 1194)) < 0.002)
        let wide = try render([Key.vignette: -80, Key.vignetteReach: -80]) { _, _ in 0.6 }
        #expect(wide(500, 300) < whole(500, 300) - 0.02)

        var crop = PhotoCrop()
        crop.centre = CGPoint(x: 0.25, y: 0.5)
        crop.size = CGSize(width: 0.5, height: 1)
        let half = try render([Key.vignette: -80], crop: crop) { _, _ in 0.6 }
        #expect(abs(half(500, 600) - 0.6) < 0.003, "the crop's centre")
        #expect(abs(half(995, 5) - whole(1994, 5)) < 0.01, "the crop's corner")
    }

    @Test("Grain keeps the tone, spares black and white, and looks alike at any size")
    func grain() throws {
        func spread(_ out: (Int, Int) -> Double, _ box: Int) -> (mean: Double, deviation: Double) {
            var values: [Double] = []
            for y in stride(from: 100, to: 700, by: box) {
                for x in stride(from: 100, to: 700, by: box) {
                    var sum = 0.0
                    for j in 0..<box { for i in 0..<box { sum += out(x + i, y + j) } }
                    values.append(sum / Double(box * box))
                }
            }
            let mean = values.reduce(0, +) / Double(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
            return (mean, variance.squareRoot())
        }
        let small = spread(try render([Key.grain: 100]) { _, _ in 0.5 }, 1)
        #expect(abs(small.mean - 0.5) < 0.002 && small.deviation > 0.02)
        for tone in [0.0, 1.0] {
            let out = try render([Key.grain: 100]) { _, _ in tone }
            #expect(spread(out, 1).deviation < 0.001)
        }
        // Three times the pixels, seen at the same size.
        let large = spread(
            try render([Key.grain: 100], size: (6000, 900)) { _, _ in 0.5 }, 3)
        #expect(large.deviation / small.deviation > 0.6 && large.deviation / small.deviation < 1.6,
            "\(large.deviation) \(small.deviation)")
    }

    @Test("The preset's effects add to the photo's own, at the preset's strength")
    func layers() throws {
        var state = EditState()
        state.setSlider(Key.clarity, in: EditState.SectionKey.color, to: 10)
        state.setSlider(Key.grainSize, in: EditState.SectionKey.color, to: 70)
        state.setLook(
            Preset(
                name: "p", group: "Màu", collection: nil,
                sections: [
                    EditState.SectionKey.color: EditSection(values: [
                        "clarity": -20, "grain": 40, "grainSize": -50,
                    ])
                ]), amount: 50)
        let sum = EffectSliders(state)
        #expect(sum.clarity == 0 && sum.grain == 20 && sum.grainSize == -50)
        let flat = EffectSliders(state.flattenedForPreset[section: EditState.SectionKey.color])
        #expect(flat == sum, "saving the two as one preset keeps the same effects")
    }

    @Test("24 megapixels in a moment")
    func speed() throws {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let textures = try (0..<2).map { _ in
            try SpikeTextureIO.makeTexture(
                width: 6000, height: 4000, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite, .renderTarget])
        }
        var state = EditState()
        for key in Key.all where key != Key.noise && key != Key.noiseColour {
            state.setSlider(key, in: EditState.SectionKey.color, to: 50)
        }
        let graph = try RenderGraph.standard(context: context)
        let reports = try (0..<3).map { _ in
            try graph.render(
                source: textures[0], destination: textures[1],
                request: RenderRequest(editState: state))
        }
        #expect(reports[0].nodes == ["detail", "finish"])
        let best = reports.map(\.gpuMilliseconds).min()!
        print("EFFECTS 24 MP: \(best) ms")
        #expect(best < 200)
    }
}
