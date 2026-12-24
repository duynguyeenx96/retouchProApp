import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// docs/ADR-0039: what "Khử đỏ" and "Đều màu da" do to a red patch, and the skin
/// area as the user corrects it. Shares its picture size with
/// `SkinRenderNodeTests`, whose `runNode` it cannot use for its own picture.
@Suite("Skin tone and skin area", .serialized)
struct SkinToneTests {
    static let width = 320
    static let height = 240
    static let skin = SIMD3<Float>(0.80, 0.55, 0.45)
    static let red = SIMD3<Float>(0.72, 0.36, 0.34)
    static let wall = SIMD3<Float>(0.45, 0.80, 0.90)
    static let cuff = SIMD3<Float>(0.92, 0.92, 0.94)

    /// Skin with a red patch in the middle, a blue wall on the left and a white
    /// cuff at the bottom right.
    static func picture() -> [Float] {
        var out: [Float] = []
        for y in 0..<height {
            for x in 0..<width {
                var c = skin
                if hypot(Float(x) - 160, Float(y) - 110) < 14 { c = red }
                if x < 60 { c = wall }
                if x >= 230, y >= 180 { c = cuff }
                out += [c.x, c.y, c.z, 1]
            }
        }
        return out
    }

    static func colour(_ pixels: [Float], _ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = (y * width + x) * 4
        return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
    }

    static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return max(abs(d.x), abs(d.y), abs(d.z))
    }

    /// All of the picture taken for skin, wall and cuff included.
    static var face: FaceRenderInput {
        FaceRenderInput(
            faceWidth: 200,
            masks: [
                .skin: RenderMask(
                    width: width, height: height,
                    values: [UInt8](repeating: 255, count: width * height),
                    maskToImage: .identity)
            ])
    }

    static func render(
        _ sliders: SkinSliders, faces: [FaceRenderInput] = [face],
        region: SkinRegionCoverage? = nil, showsArea: Bool = false, source: [Float]? = nil,
        limit: [ManualMaskStroke] = []
    ) throws -> [Float]? {
        guard let context = SpikeS3Support.context else { return nil }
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
        var state = EditState()
        sliders.write(into: &state)
        var request = RenderRequest(editState: state, faces: faces, quality: .preview)
        request.skinRegion = region
        request.showsSkinArea = showsArea
        if !limit.isEmpty {
            request.gateMasks = [
                try ManualMaskSession.rasterize(
                    limit, width: width, height: height, context: context)
            ]
        }
        return try RenderGraph.standard(context: context).renderPixels(
            source ?? picture(), width: width, height: height, request: request
        ).0
    }

    @Test("A red patch takes the colour of the skin around it, not grey, and nothing else moves")
    func redPatch() throws {
        guard let out = try Self.render(SkinSliders(redness: 100)) else { return }
        let patch = Self.colour(out, 160, 110)
        #expect(Self.distance(patch, Self.skin) < 0.5 * Self.distance(Self.red, Self.skin), "\(patch)")
        // Blood darkens; taking it away does not leave the patch darker.
        #expect(patch.y > Self.red.y && patch.x - patch.y > 0.08, "\(patch)")
        #expect(Self.distance(Self.colour(out, 200, 40), Self.skin) < 0.012)
        #expect(Self.distance(Self.colour(out, 30, 110), Self.wall) < 0.012)
        #expect(Self.distance(Self.colour(out, 290, 215), Self.cuff) < 0.012)
    }

    /// Skin with a nose-sized shadow, as warm as shadows on skin are, a nostril
    /// in it, and a red mark in the light.
    @Test("Skin in shadow keeps its warmth, and a nostril leaves no bright rim")
    func shadow() throws {
        let shade = SIMD3<Float>(0.56, 0.33, 0.24)
        var source: [Float] = []
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let fromShadow = hypot(Float(x) - 90, Float(y) - 120)
                let t = min(max((fromShadow - 24) / 12, 0), 1)
                var c = shade + (Self.skin - shade) * t
                if fromShadow < 8 { c = SIMD3(0.09, 0.03, 0.02) }
                if hypot(Float(x) - 230, Float(y) - 110) < 6 { c = Self.red }
                source += [c.x, c.y, c.z, 1]
            }
        }
        func warmth(_ c: SIMD3<Float>) -> Float { log(c.x / c.y) }
        for sliders in [SkinSliders(redness: 100), SkinSliders(evenTone: 100)] {
            guard let out = try Self.render(sliders, source: source) else { return }
            let kept = Self.colour(out, 90, 102)
            #expect(warmth(kept) > warmth(Self.skin) + 0.06, "\(kept)")
            let mark = Self.colour(out, 230, 110)
            #expect(
                Self.distance(mark, Self.skin) < 0.7 * Self.distance(Self.red, Self.skin),
                "\(sliders.redness) \(mark)")
            for x in 99..<104 {
                let rim = Self.colour(out, x, 120)
                #expect(rim.x < kept.x + 0.06 && rim.z < rim.x - 0.15, "\(x): \(rim), \(kept)")
            }
        }
    }

    @Test("On pale skin a white cuff is still no skin")
    func paleSkin() throws {
        let pale = SIMD3<Float>(0.80, 0.68, 0.60)
        let source = (0..<Self.width * Self.height).flatMap { i -> [Float] in
            let c = i % Self.width < 220 ? pale : Self.cuff
            return [c.x, c.y, c.z, 1]
        }
        guard let out = try Self.render(SkinSliders(evenTone: 100), source: source) else { return }
        for x in [226, 250, 300] {
            #expect(Self.distance(Self.colour(out, x, 120), Self.cuff) < 0.012, "\(x): \(Self.colour(out, x, 120))")
        }
    }

    @Test("Đều màu da leaves a wall and a cuff that were taken for skin alone")
    func evenTone() throws {
        guard let out = try Self.render(SkinSliders(evenTone: 100)) else { return }
        #expect(Self.distance(Self.colour(out, 160, 110), Self.skin) < Self.distance(Self.red, Self.skin))
        #expect(Self.distance(Self.colour(out, 30, 110), Self.wall) < 0.012)
        #expect(Self.distance(Self.colour(out, 290, 215), Self.cuff) < 0.02)
        #expect(Self.distance(Self.colour(out, 200, 40), Self.skin) < 0.02)
    }

    /// A dab at (x, y), as the document stores it.
    static func dab(_ x: Double, _ y: Double, _ mode: ManualMaskStroke.Mode) -> ManualMaskStroke {
        ManualMaskStroke(
            radius: 30.0 / Double(width), hardness: 1, flow: 1, mode: mode,
            points: [.init(x: x / Double(width), y: y / Double(height))], target: .skin)
    }

    static func region(_ strokes: [ManualMaskStroke]) throws -> SkinRegionCoverage? {
        guard let context = SpikeS3Support.context else { return nil }
        let flags = RPEngineTestFlags.enter { RPEngineFeatureFlags.manualMask = true }
        defer { flags.leave { RPEngineFeatureFlags.manualMask = false } }
        return try SkinRegionSession.rasterize(
            strokes, width: width, height: height, context: context)
    }

    @Test("Painted skin is worked on without a face, and nothing outside it")
    func addedWithoutAFace() throws {
        guard let region = try Self.region([Self.dab(160, 110, .add)]),
            let out = try Self.render(SkinSliders(brighten: 100), faces: [], region: region)
        else { return }
        #expect(Self.colour(out, 160, 110).y > Self.red.y + 0.01)
        let source = Self.picture()
        #expect(Self.distance(Self.colour(out, 250, 60), Self.colour(source, 250, 60)) < 5e-4)
    }

    @Test("Painted-out skin is left alone; the later stroke wins")
    func removed() throws {
        let source = Self.picture()
        guard let region = try Self.region([Self.dab(160, 110, .subtract)]),
            let out = try Self.render(SkinSliders(brighten: 100), region: region)
        else { return }
        #expect(Self.distance(Self.colour(out, 160, 110), Self.colour(source, 160, 110)) < 5e-4)
        #expect(Self.colour(out, 250, 60).y > Self.skin.y + 0.01)

        guard let again = try Self.region([Self.dab(160, 110, .subtract), Self.dab(160, 110, .add)]),
            let back = try Self.render(SkinSliders(brighten: 100), region: again)
        else { return }
        #expect(Self.colour(back, 160, 110).y > Self.red.y + 0.01)
    }

    @Test("Hiện vùng da shows the area with every slider at 0")
    func tint() throws {
        guard let region = try Self.region([Self.dab(160, 110, .subtract)]),
            let out = try Self.render(SkinSliders(), region: region, showsArea: true)
        else { return }
        let shown = Self.colour(out, 250, 60)
        #expect(shown.x > Self.skin.x && shown.y < Self.skin.y - 0.1)
        #expect(Self.distance(Self.colour(out, 160, 110), Self.red) < 0.002)
    }

    /// docs/ADR-0052: skin painted in outside a "Cọ mask" once looked like nothing.
    @Test("Skin that Cọ mask keeps the sliders out of is shown, paler")
    func tintOutsideTheLimit() throws {
        let limit = ManualMaskStroke(
            radius: 0.1, hardness: 1, flow: 1, mode: .add,
            points: [.init(x: 160 / Double(Self.width), y: 110 / Double(Self.height))])
        guard let region = try Self.region([Self.dab(250, 60, .add)]),
            let out = try Self.render(
                SkinSliders(), region: region, showsArea: true, limit: [limit]),
            let all = try Self.render(SkinSliders(), region: region, showsArea: true)
        else { return }
        let skin = Self.colour(Self.picture(), 250, 60)
        let paler = Self.distance(Self.colour(out, 250, 60), skin)
        let full = Self.distance(Self.colour(all, 250, 60), skin)
        #expect(abs(paler - full / 2) < 0.02, "\(paler) \(full)")
        #expect(Self.distance(Self.colour(out, 160, 110), Self.colour(all, 160, 110)) < 0.002)
    }

    @Test("An export reads both kinds of strokes, each for its own purpose")
    func export() throws {
        let limit = ManualMaskStroke(
            radius: 0.1, hardness: 1, flow: 1, mode: .add, points: [.init(x: 0.5, y: 0.5)])
        #expect([limit, Self.dab(9, 9, .add)].painting(.limit) == [limit])
        guard let region = try Self.region([Self.dab(160, 110, .add)]) else { return }
        // A brush of 30 px paints a face of about 60.
        #expect(abs(region.faceWidth - 60) < 4)
        let masks = try region.masks(scale: 2)
        #expect(masks.added.values[110 * Self.width + 160] == 255)
        #expect(masks.removed.values[110 * Self.width + 160] == 0)
        #expect(CGPoint(x: 160, y: 110).applying(masks.added.maskToImage) == CGPoint(x: 320, y: 220))
    }
}
