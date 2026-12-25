import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// The maths of HairShaders.metal again, in `Double`, from docs/ADR-0061.
enum HairReference {
    typealias RGB = SIMD3<Double>

    static func light(_ c: RGB) -> Double { (c * RGB(0.2126, 0.7152, 0.0722)).sum() }

    static func pixel(_ own: RGB, around: RGB, mask: Double, _ sliders: HairSliders) -> RGB {
        let t = min(1, max(0, (mask - 0.35) / 0.5))
        let m = t * t * (3 - 2 * t)
        guard m > 0 else { return own }
        let gloss = sliders.gloss / 100
        var c = own
        let shine = min(1, max(0, light(c - around) / 0.06))
        c += (c - around) * (0.4 * gloss)
        c += (RGB(repeating: 1) - c) * (0.12 * gloss * shine)
        let exponent = pow(0.72, sliders.lighten / 100) * pow(1.35, sliders.darken / 100)
        c *= min(pow(max(light(c), light(around), 1e-4), exponent - 1), 2.5)
        c = pointwiseMin(pointwiseMax(c, RGB()), pointwiseMax(own, RGB(repeating: 1)))
        return own + (c - own) * m
    }
}

/// "Tóc" (docs/ADR-0061).
@Suite("Hair", .serialized)
struct HairRenderNodeTests {
    static let width = 128
    static let height = 96

    /// Hair above row 48, skin below it.
    static let picture: [Float] = {
        var out = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let band = 1 + 0.35 * sin(Double(x) * 0.5 + Double(y) * 0.15)
                let c =
                    y < 48
                    ? SIMD3(0.3, 0.22, 0.16) * band : SIMD3(0.8, 0.62, 0.52)
                for k in 0..<3 { out[4 * (y * width + x) + k] = Float(c[k]) }
            }
        }
        return out
    }()

    static let mask = RenderMask(
        width: 32, height: 24, values: (0..<32 * 24).map { $0 / 32 < 12 ? 255 : 0 },
        maskToImage: CGAffineTransform(scaleX: 4, y: 4))

    static func node() throws -> HairRenderNode? {
        guard let context = SpikeS3Support.context else { return nil }
        return try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.enableHairRenderGraph()
            defer {
                RPEngineFeatureFlags.hairSliders = false
                RPEngineFeatureFlags.guidedFilter = false
            }
            return try HairRenderNode(context: context)
        }
    }

    static func run(_ node: HairRenderNode, _ sliders: HairSliders, mask: RenderMask? = mask)
        throws -> [Float]
    {
        var request = RenderRequest()
        sliders.write(into: &request.editState)
        request.hairMask = mask
        return try RenderGraph(context: SpikeS3Support.context!, nodes: [node]).renderPixels(
            picture, width: width, height: height, request: request
        ).pixels
    }

    static func light(_ pixels: [Float], rows: Range<Int>) -> Double {
        var sum = 0.0
        for y in rows {
            for x in 0..<width {
                let i = 4 * (y * width + x)
                sum += HairReference.light(
                    SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])))
            }
        }
        return sum / Double(rows.count * width)
    }

    @Test("The sliders live in the document, and the struct matches the shader")
    func document() {
        var state = EditState()
        HairSliders(gloss: 20, lighten: 30, darken: 140).write(into: &state)
        #expect(HairSliders(state) == HairSliders(gloss: 20, lighten: 30, darken: 100))
        HairSliders().write(into: &state)
        #expect(state == EditState())
        #expect(MemoryLayout<HairParams>.stride == 16)
    }

    @Test(
        "GPU against the Double reference",
        arguments: [
            HairSliders(gloss: 80), HairSliders(lighten: 100), HairSliders(gloss: 40, darken: 70),
        ])
    func golden(sliders: HairSliders) throws {
        guard let node = try Self.node() else { return }
        let out = try Self.run(node, sliders)
        let layers = node.debugLayers()
        let queue = SpikeS3Support.context!.commandQueue
        let hair = try SkinRenderNodeTests.readR8(try #require(layers.hair), queue: queue)
        let low = try SpikeTextureIO.floatPixels(of: try #require(layers.low), queue: queue)
        var sum = 0.0
        for i in 0..<Self.width * Self.height {
            func rgb(_ from: [Float]) -> SIMD3<Double> {
                SIMD3(Double(from[4 * i]), Double(from[4 * i + 1]), Double(from[4 * i + 2]))
            }
            let made = HairReference.pixel(
                rgb(Self.picture), around: rgb(low), mask: hair[i], sliders)
            let off = made - rgb(out)
            sum += (off * off).sum() / 3
        }
        let psnr = -10 * log10(max(sum / Double(Self.width * Self.height), 1e-20))
        print("hair sliders \(sliders): \(psnr) dB")
        #expect(psnr >= 45)
    }

    @Test("Each does what it says to the hair and nothing to the skin")
    func does() throws {
        guard let node = try Self.node() else { return }
        let before = Self.light(Self.picture, rows: 0..<40)
        let lighter = try Self.run(node, HairSliders(lighten: 60))
        let darker = try Self.run(node, HairSliders(darken: 60))
        let glossy = try Self.run(node, HairSliders(gloss: 100))
        #expect(Self.light(lighter, rows: 0..<40) > before * 1.15)
        #expect(Self.light(darker, rows: 0..<40) < before * 0.85)
        func spread(_ pixels: [Float]) -> Float {
            let row = (32..<96).map { pixels[4 * (20 * Self.width + $0) + 1] }
            return row.max()! - row.min()!
        }
        #expect(spread(glossy) > 1.2 * spread(Self.picture))
        // Brown stays brown.
        let i = 4 * (20 * Self.width + 50)
        #expect(
            abs(lighter[i] / lighter[i + 1] - Self.picture[i] / Self.picture[i + 1]) < 0.01)
        for made in [lighter, darker, glossy] {
            for i in (4 * 56 * Self.width)..<made.count {
                #expect(abs(made[i] - Self.picture[i]) < 0.001)
            }
        }
    }

    @Test("Without hair, or at 0, there is nothing to do")
    func idle() throws {
        guard let node = try Self.node() else { return }
        var request = RenderRequest()
        request.hairMask = Self.mask
        #expect(!node.isActive(for: request))
        HairSliders(gloss: 50).write(into: &request.editState)
        #expect(node.isActive(for: request))
        request.hairMask = nil
        #expect(!node.isActive(for: request))
        var bald = Self.mask
        bald = RenderMask(
            width: 32, height: 24, values: [UInt8](repeating: 0, count: 32 * 24),
            maskToImage: bald.maskToImage)
        #expect(HairRenderNode.usable(bald) == nil && HairRenderNode.usable(nil) == nil)
        #expect(HairRenderNode.usable(Self.mask) == Self.mask)
    }

    @Test("Without its flag it does not exist")
    func flag() throws {
        guard let context = SpikeS3Support.context else { return }
        RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.hairSliders = false
            #expect(throws: RPEngineFeatureDisabled.self) { try HairRenderNode(context: context) }
        }
    }
}
