import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// docs/ADR-0037.
@Suite("Noise reduction", .serialized)
struct NoiseRenderNodeTests {
    typealias Key = EffectSliders.Key

    private func render(
        _ values: [String: Double], size: (Int, Int),
        _ colour: (Int, Int) -> SIMD3<Float>
    ) throws -> (Int, Int) -> SIMD3<Double> {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let (w, h) = size
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = colour(x, y)
                for i in 0..<3 { pixels[(y * w + x) * 4 + i] = c[i] }
            }
        }
        var state = EditState()
        for (key, value) in values {
            state.setSlider(key, in: EditState.SectionKey.color, to: value)
        }
        let out = try RenderGraph.standard(context: context).renderPixels(
            pixels, width: w, height: h, request: RenderRequest(editState: state)
        ).pixels
        return { x, y in
            SIMD3((0..<3).map { Double(out[(y * w + x) * 4 + $0]) })
        }
    }

    /// Repeatable noise, about normal, sigma 1.
    private func noise(_ x: Int, _ y: Int, _ channel: Int) -> Float {
        var seed = UInt64(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663 ^ channel &* 83_492_791)
        var sum: Float = 0
        for _ in 0..<12 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            sum += Float(seed >> 40) / Float(1 << 24)
        }
        return sum - 6
    }

    private func spread(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
    }

    private static func luma(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    @Test("Noise goes, an edge and the brightness stay")
    func cleans() throws {
        // Grey noise on both sides of an edge at x = 200.
        let out = try render([Key.noise: 100], size: (400, 300)) { x, y in
            SIMD3(repeating: (x < 200 ? 0.3 : 0.6) + 0.03 * noise(x, y, 0))
        }
        let left = (20..<180).flatMap { x in (20..<280).map { out(x, $0).y } }
        #expect(spread(left) < 0.03 * 0.3, "\(spread(left))")
        #expect(abs(left.reduce(0, +) / Double(left.count) - 0.3) < 0.003)
        let near = (20..<280).map { out(197, $0).y }, far = (20..<280).map { out(202, $0).y }
        #expect(near.reduce(0, +) / 260 < 0.33)
        #expect(far.reduce(0, +) / 260 > 0.57)
    }

    @Test("Each slider takes its own kind of noise")
    func kinds() throws {
        func sigma(_ values: [String: Double]) throws -> (luma: Double, colour: Double) {
            let out = try render(values, size: (300, 300)) { x, y in
                let grey = 0.4 + 0.02 * noise(x, y, 0)
                return SIMD3(grey + 0.02 * noise(x, y, 1), grey, grey + 0.02 * noise(x, y, 2))
            }
            let all = (20..<280).flatMap { x in (20..<280).map { out(x, $0) } }
            return (spread(all.map(Self.luma)), spread(all.map { $0.z - Self.luma($0) }))
        }
        let plain = try sigma([Key.texture: 0])
        let luma = try sigma([Key.noise: 100])
        let colour = try sigma([Key.noiseColour: 100])
        #expect(luma.luma < plain.luma * 0.35 && luma.colour > plain.colour * 0.9)
        #expect(colour.colour < plain.colour * 0.5 && colour.luma > plain.luma * 0.9)
    }

    @Test("Fine strands stay, and a clean picture is left alone")
    func strands() throws {
        // Lines 7 pixels apart on the right half, flat grey on the left.
        func strand(_ x: Int) -> Float { x < 200 ? 0 : 0.05 * sin(Float(x) * 2 * .pi / 7) }
        func kept(noise sigma: Float) throws -> Double {
            let out = try render([Key.noise: 100], size: (400, 300)) { x, y in
                SIMD3(repeating: 0.4 + strand(x) + sigma * noise(x, y, 0))
            }
            var with = 0.0, own = 0.0
            for x in 220..<380 {
                let mean = (20..<280).map { out(x, $0).y }.reduce(0, +) / 260 - 0.4
                with += mean * Double(strand(x))
                own += Double(strand(x) * strand(x))
            }
            return with / own
        }
        #expect(try kept(noise: 0.02) > 0.8)
        #expect(try kept(noise: 0) > 0.98)
    }

    @Test("The canvas never shows one photo's cleaned picture for another")
    func keptPicture() throws {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        var state = EditState()
        state.setSlider(Key.noise, in: EditState.SectionKey.color, to: 70)
        let first = LivePreviewFixture.sRGBImage(width: 160, height: 120, seed: 1)
        let second = LivePreviewFixture.sRGBImage(width: 160, height: 120, seed: 2)
        func pixels(_ renderer: LivePreviewRenderer, _ image: CGImage) throws -> [Float] {
            try renderer.setSource(image)
            _ = try renderer.render(RenderRequest(editState: state))
            _ = try renderer.render(RenderRequest(editState: state))
            return try renderer.readOutputPixels()
        }
        let used = try LivePreviewRenderer(context: context)
        _ = try pixels(used, first)
        #expect(try pixels(used, second) == pixels(LivePreviewRenderer(context: context), second))
    }

    @Test("At 0 the node does not run")
    func inactive() {
        #expect(!EffectSliders(EditState()).changesNoise)
    }

    @Test("24 megapixels")
    func speed() throws {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let node = try NoiseRenderNode(context: context)
        let textures = try (0..<2).map { _ in
            try SpikeTextureIO.makeTexture(
                width: 6000, height: 4000, device: context.device, pixelFormat: .rgba16Float,
                usage: [.shaderRead, .shaderWrite, .renderTarget])
        }
        var state = EditState()
        state.setSlider(Key.noise, in: EditState.SectionKey.color, to: 50)
        var best = Double.infinity
        for _ in 0..<3 {
            let commands = try #require(context.commandQueue.makeCommandBuffer())
            try node.encode(
                into: commands, source: textures[0], destination: textures[1],
                request: RenderRequest(editState: state))
            commands.commit()
            commands.waitUntilCompleted()
            best = min(best, (commands.gpuEndTime - commands.gpuStartTime) * 1000)
        }
        print("NOISE 24 MP: \(best) ms")
        #expect(best < 1500)
    }

    @Test("Only a DNG whose main picture is lossy is looked at twice")
    func lossyTag() throws {
        func file(compression: UInt16, subfile: UInt32) throws -> URL {
            var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0, 2, 0])
            func put<T: FixedWidthInteger>(_ value: T) {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            put(UInt16(254)); put(UInt16(4)); put(UInt32(1)); put(subfile)
            put(UInt16(259)); put(UInt16(3)); put(UInt32(1)); put(compression); put(UInt16(0))
            put(UInt32(0))
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).dng")
            try data.write(to: url)
            return url
        }
        for (compression, subfile, expected) in [
            (UInt16(34892), UInt32(0), true), (34892, 1, false), (7, 0, false),
        ] {
            let url = try file(compression: compression, subfile: subfile)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(UnreadableDNG.isLossy(url) == expected)
            #expect(!UnreadableDNG.contains(url), "nothing to show instead")
        }
    }
}
