import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// Auto white balance, the white picker and "Khớp màu" (docs/ADR-0029).
@Suite("Colour match")
struct ColorMatchTests {
    static let skin = SIMD3(0.42, 0.24, 0.16)

    static func toSRGB(_ v: Double) -> Double {
        let v = min(1, max(0, v))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    /// A picture of flat patches given in linear light, left to right.
    static func image(_ patches: [SIMD3<Double>], width: Int = 400, height: Int = 200) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = patches[x * patches.count / width]
                for i in 0..<3 {
                    bytes[(y * width + x) * 4 + i] = UInt8((toSRGB(c[i]) * 255).rounded())
                }
            }
        }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func faceMask(coveringRightHalfOf image: CGImage) -> FaceRenderInput {
        let mask = RenderMask(
            width: 10, height: 10, values: [UInt8](repeating: 255, count: 100),
            maskToImage: CGAffineTransform(translationX: CGFloat(image.width) / 2, y: 0)
                .scaledBy(x: CGFloat(image.width) / 20, y: CGFloat(image.height) / 10))
        return FaceRenderInput(faceWidth: 100, masks: [.skin: mask])
    }

    @Test("The arithmetic is the render's own", arguments: [
        (40.0, -30.0, 10.0), (-35, 60, -12), (0, 100, 0), (0, 0, 20),
    ])
    func matchesTheRender(temperature: Double, tint: Double, exposure: Double) {
        let source = SIMD3(0.3, 0.2, 0.15)
        let pixel = [
            Float(Self.toSRGB(source.x)), Float(Self.toSRGB(source.y)),
            Float(Self.toSRGB(source.z)), 1,
        ]
        let rendered = ColorReference.renderNode(
            source: pixel, width: 1, height: 1,
            sliders: ColorSliders(
                exposure: exposure, wbTemperature: temperature, wbTint: tint),
            curveTable: ColorToneCurve.table())
        let ours = ColorMatch.apply(
            temperature: temperature, tint: tint, exposure: exposure, to: source)
        for i in 0..<3 { #expect(abs(Double(rendered[i]) - Self.toSRGB(ours[i])) < 1e-4) }
    }

    @Test("A correction lands on its target, brightness included when asked")
    func correctionLands() throws {
        for (t, g, e) in [(30.0, 10.0, 5.0), (-25, 40, -8), (12, -35, 0)] {
            let cast = ColorMatch.apply(temperature: t, tint: g, exposure: e, to: Self.skin)
            let c = try #require(
                ColorMatch.correction(from: cast, to: Self.skin, matchesBrightness: true))
            #expect(!c.isLimited)
            let back = ColorMatch.apply(
                temperature: c.temperature, tint: c.tint, exposure: c.exposure ?? 0, to: cast)
            for i in 0..<3 { #expect(abs(back[i] / Self.skin[i] - 1) < 0.01) }
        }
        #expect(
            ColorMatch.correction(from: Self.skin, to: Self.skin, matchesBrightness: false)
                == LightCorrection(temperature: 0, tint: 0))
    }

    @Test("Out of the sliders' reach is reported and stays in range")
    func limits() throws {
        let c = try #require(ColorMatch.neutralising(SIMD3(0.1, 0.6, 0.1)))
        #expect(c.isLimited)
        #expect(abs(c.temperature) <= 100 && abs(c.tint) <= 100)
        #expect(ColorMatch.neutralising(SIMD3(0.4, 0.3, 0)) == nil)
    }

    @Test("Grey areas give the cast away, whatever the face looks like")
    func measuresNeutral() throws {
        let cast = ColorMatch.apply(temperature: 30, tint: 15, exposure: 0, to: SIMD3(0.4, 0.4, 0.4))
        let picture = Self.image([cast, cast, Self.skin, Self.skin])
        let measured = ColorMeasurement.measure(
            picture, faces: [Self.faceMask(coveringRightHalfOf: picture)])
        #expect(measured.neutralTrust > 0.9)
        let c = try #require(measured.neutral.flatMap(ColorMatch.neutralising))
        let fixed = ColorMatch.apply(temperature: c.temperature, tint: c.tint, exposure: 0, to: cast)
        #expect(fixed.max() / fixed.min() < 1.02)
        let skin = try #require(measured.skin)
        for i in 0..<3 { #expect(abs(skin[i] / Self.skin[i] - 1) < 0.03) }
    }

    @Test("A frame without grey is left close to As Shot, not 'corrected' to grey")
    func distrustsColourfulFrames() throws {
        let picture = Self.image([SIMD3(0.05, 0.4, 0.04), SIMD3(0.5, 0.05, 0.04)])
        let measured = ColorMeasurement.measure(picture)
        #expect(measured.neutralTrust < 0.1)
        let c = try #require(measured.neutral.flatMap(ColorMatch.neutralising))
        #expect(abs(c.temperature) < 10 && abs(c.tint) < 20)
        #expect(measured.skin == nil)
    }

    @Test("The picker reads the spot, in top-left pixel coordinates, and refuses blown ones")
    func picker() throws {
        let picture = Self.image([SIMD3(0.4, 0.3, 0.2), SIMD3(1, 1, 1)])
        let spot = try #require(ColorMeasurement.spot(in: picture, at: CGPoint(x: 100, y: 20)))
        #expect(abs(spot.x - 0.4) < 0.01 && abs(spot.z - 0.2) < 0.01)
        #expect(ColorMeasurement.spot(in: picture, at: CGPoint(x: 300, y: 20)) == nil)
        #expect(ColorMeasurement.spot(in: picture, at: CGPoint(x: -50, y: 20)) == nil)
    }

    @Test("Applying writes only the light sliders")
    func applies() {
        var state = EditState()
        let color = EditState.SectionKey.color
        state.setSlider("exposure", in: color, to: 20)
        state.setSlider("contrast", in: color, to: 15)
        let out = LightCorrection(temperature: -12, tint: 4).applied(to: state)
        #expect(out.slider("wbTemperature", in: color) == -12)
        #expect(out.slider("wbTint", in: color) == 4)
        #expect(out.slider("exposure", in: color) == 20)
        #expect(out.slider("contrast", in: color) == 15)
    }
}
