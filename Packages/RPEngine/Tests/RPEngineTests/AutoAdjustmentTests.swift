import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// "Tự động" (docs/ADR-0051). What is painted is known here; how the amounts look
/// on real faces is in the ADR.
@Suite("Tự động")
struct AutoAdjustmentTests {
    static let size = 280
    /// Fills the picture; `x` and `y` of a pattern are thousandths of the face's width.
    static let face = FaceRenderInput(
        landmarks: [], faceWidth: 200,
        masks: [
            .skin: RenderMask(
                width: size, height: size, values: [UInt8](repeating: 255, count: size * size),
                maskToImage: .identity)
        ])

    /// Skin whose colour is multiplied by `pattern(x, y)`, on `face`.
    static func measure(
        light: SIMD3<Double> = SIMD3(1, 1, 1), _ pattern: (Double, Double) -> SIMD3<Double>
    ) throws -> SkinMeasurement {
        try #require(
            SkinMeasurement.measure(
                try image(light: light, pattern), faces: [face]))
    }

    static func image(
        light: SIMD3<Double> = SIMD3(1, 1, 1), _ pattern: (Double, Double) -> SIMD3<Double>
    ) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let c = SIMD3(190.0, 145, 120) * light * pattern(Double(x) * 5, Double(y) * 5)
                let i = (y * size + x) * 4
                bytes[i] = UInt8(min(255, max(0, c.x)))
                bytes[i + 1] = UInt8(min(255, max(0, c.y)))
                bytes[i + 2] = UInt8(min(255, max(0, c.z)))
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(
            CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    static func wave(_ x: Double, _ y: Double, period: Double) -> Double {
        sin(2 * .pi * x / period) * sin(2 * .pi * y / period)
    }

    static func bumps(_ depth: Double) -> (Double, Double) -> SIMD3<Double> {
        { x, y in SIMD3(repeating: 1 + depth * wave(x, y, period: 50)) }
    }

    @Test("Clean skin is left alone")
    func clean() throws {
        let sliders = AutoAdjustment.skin(try Self.measure { _, _ in SIMD3(1, 1, 1) })
        #expect(sliders == SkinSliders())
    }

    @Test("The rougher the skin, the more smoothing, up to a limit that keeps pores")
    func roughness() throws {
        let amounts = try [0.03, 0.05, 0.07, 0.4].map {
            AutoAdjustment.skin(try Self.measure(Self.bumps($0))).smooth
        }
        #expect(amounts[1] > amounts[0] && amounts[2] > amounts[1], "\(amounts)")
        #expect(amounts[3] <= 32)
    }

    @Test("Red patches call for evening, not smoothing; a dimmer photo gets the same")
    func patches() throws {
        // Small and many, so not blush.
        let red: (Double, Double) -> SIMD3<Double> = { x, y in
            let k = max(0, Self.wave(x, y, period: 80))
            return SIMD3(1 + 0.03 * k, 1 - 0.08 * k, 1 - 0.06 * k)
        }
        #expect(try Self.measure(red).blush < 0.15)
        let bright = AutoAdjustment.skin(try Self.measure(red))
        #expect(bright.evenTone > 10 && bright.redness > 0, "\(bright)")
        #expect(bright.evenTone > bright.smooth)
        let dim = AutoAdjustment.skin(try Self.measure(light: SIMD3(0.7, 0.7, 0.7), red))
        #expect(abs(dim.evenTone - bright.evenTone) <= 5, "\(dim) \(bright)")
    }

    @Test("Blush is makeup: redness stays off, evening mostly")
    func blush() throws {
        var measured = SkinMeasurement(blotchiness: 0.032, redShare: 0.1)
        let bare = AutoAdjustment.skin(measured)
        measured.blush = 0.3
        let madeUp = AutoAdjustment.skin(measured)
        #expect(bare.redness == 30 && madeUp.redness == 0)
        #expect(madeUp.evenTone < bare.evenTone / 2)

        // And blush is told from the skin round it.
        let face = try Self.measure { x, y in
            let k = exp(-(pow(x - 700, 2) + pow(y - 700, 2)) / (2 * 130 * 130))
            return SIMD3(1 + 0.05 * k, 1 - 0.25 * k, 1 - 0.15 * k)
        }
        #expect(face.blush > 0.2, "\(face)")
    }

    @Test("Grain is not roughness")
    func grain() {
        #expect(AutoAdjustment.skin(SkinMeasurement(roughness: 0.03, grain: 0.005)).smooth == 32)
        #expect(AutoAdjustment.skin(SkinMeasurement(roughness: 0.03, grain: 0.09)).smooth == 0)
    }

    @Test("No answer for a face too small to judge, or no face")
    func noFace() throws {
        let image = try Self.image(Self.bumps(0.05))
        let small = FaceRenderInput(landmarks: [], faceWidth: 40, masks: Self.face.masks)
        #expect(SkinMeasurement.measure(image, faces: []) == nil)
        #expect(SkinMeasurement.measure(image, faces: [small]) == nil)
        #expect(AutoAdjustment.values(for: image, faces: []).skin == nil)
    }

    // MARK: - Light

    static let skin = SIMD3(0.52, 0.29, 0.20)

    @Test("A colour cast is balanced")
    func cast() throws {
        let light = SIMD3(1.12, 1, 0.8)
        let answer = AutoAdjustment.light(
            ColorMeasurement(neutral: SIMD3(0.4, 0.4, 0.4) * light, skin: Self.skin * light))
        let grey = ColorMatch.apply(
            temperature: answer.temperature, tint: answer.tint, exposure: 0,
            to: SIMD3(0.4, 0.4, 0.4) * light)
        #expect(grey.max() / grey.min() < 1.05, "\(answer)")
    }

    @Test("A pink scene does not turn the face green")
    func pinkScene() throws {
        let answer = AutoAdjustment.light(
            ColorMeasurement(neutral: SIMD3(0.6, 0.35, 0.42), skin: Self.skin))
        let shown = ColorMatch.apply(
            temperature: answer.temperature, tint: answer.tint, exposure: 0, to: Self.skin)
        #expect(log(shown.x / shown.y) > 0.5, "\(answer)")
    }

    /// Measured on a face before a light blue wall, taken in neutral light.
    @Test("A blue wall does not turn the face orange")
    func blueWall() throws {
        let wall = SIMD3(0.475, 1.127, 1.288)
        let measured = ColorMeasurement(neutral: wall, skin: SIMD3(0.796, 0.439, 0.295))
        let full = try #require(ColorMatch.neutralising(wall))
        #expect(full.temperature > 50 && full.tint == 100)
        let answer = try #require(AutoAdjustment.whiteBalance(measured))
        #expect(abs(answer.temperature) < 1 && abs(answer.tint) < 1, "\(answer)")
        let goal = try #require(AutoAdjustment.balancedNeutral(measured))
        #expect(goal.isHeldBack)
        #expect(abs(goal.color.x / goal.color.z - wall.x / wall.z) < 0.01)
    }

    @Test("Bluish light on skin and grey alike is balanced in full")
    func blueLight() throws {
        let light = SIMD3(0.8, 1, 1.25)
        let measured = ColorMeasurement(neutral: light * 0.4, skin: Self.skin * light)
        let goal = try #require(AutoAdjustment.balancedNeutral(measured))
        #expect(!goal.isHeldBack && goal.color == SIMD3(1, 1, 1))
        // Pale skin does not hold the button back.
        let pale = ColorMeasurement(neutral: SIMD3(0.42, 0.4, 0.39), skin: SIMD3(0.5, 0.31, 0.26))
        #expect(try #require(AutoAdjustment.balancedNeutral(pale)).isHeldBack == false)
    }

    @Test("Without skin to check against, balance stays small")
    func noSkin() throws {
        let answer = AutoAdjustment.light(ColorMeasurement(neutral: SIMD3(0.6, 0.35, 0.2)))
        #expect(abs(answer.temperature) <= 15.1 && abs(answer.tint) <= 30.1)
        #expect(answer.exposure == nil)
    }

    @Test("A dark face is lifted part of the way, a well lit one is left")
    func exposure() throws {
        #expect(AutoAdjustment.stops(for: 0.4) == 0)
        #expect(abs(AutoAdjustment.stops(for: 0.15) - 0.6) < 1e-9)
        #expect(AutoAdjustment.stops(for: 0.01) == AutoAdjustment.mostStops)
        #expect(AutoAdjustment.stops(for: 0.9) < 0)
        let dark = AutoAdjustment.light(ColorMeasurement(skin: Self.skin / 2))
        #expect(try #require(dark.exposure) > 5)
        #expect(try #require(dark.exposure) <= AutoAdjustment.mostStops * 20 + 0.1)
    }

    // MARK: - Writing

    @Test("Writes only what it worked out")
    func applied() throws {
        let color = EditState.SectionKey.color
        let section = EditState.SectionKey.skin
        var state = EditState()
        state.setSlider(ColorSliders.Key.contrast, in: color, to: 20)
        state.setSlider(SkinSliders.Key.smooth, in: section, to: 80)
        state.setSlider(SkinSliders.Key.brighten, in: section, to: 15)
        let light = LightCorrection(temperature: 4, tint: 2, exposure: 6)

        let faceless = AutoAdjustment.Values(light: light, highlights: -10).applied(to: state)
        #expect(faceless.slider(ColorSliders.Key.contrast, in: color) == 20)
        #expect(faceless.slider(ColorSliders.Key.exposure, in: color) == 6)
        #expect(faceless.slider(SkinSliders.Key.smooth, in: section) == 80)
        #expect(!LensSettings(faceless).usesProfile)
        #expect(faceless[section: EditState.SectionKey.lens].isEmpty)

        let values = AutoAdjustment.Values(
            light: light, skin: SkinSliders(smooth: 12, redness: 5), hasLensProfile: true,
            defringe: LensFringes(purple: 40, green: 0))
        let full = values.applied(to: state)
        #expect(full.slider(SkinSliders.Key.smooth, in: section) == 12)
        #expect(full.slider(SkinSliders.Key.brighten, in: section) == 15)
        #expect(LensSettings(full).usesProfile)
        #expect(LensSettings(full).defringePurple == 40 && LensSettings(full).defringeGreen == 0)
        #expect(values.applied(to: full) == full)
    }
}
