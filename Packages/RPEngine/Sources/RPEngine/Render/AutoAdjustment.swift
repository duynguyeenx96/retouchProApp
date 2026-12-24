import CoreGraphics
import Foundation
import RPCore

/// "Tự động" (docs/ADR-0051): slider values worked out from what a photo measures.
/// Ordinary values of ordinary sliders, so the user goes on from them.
public enum AutoAdjustment {

    // MARK: - Skin

    /// Each slider takes out what lies above the evenness of skin nobody would
    /// retouch, so clean skin gets nothing and none is ever flattened.
    public static func skin(_ measured: SkinMeasurement) -> SkinSliders {
        /// 0 at `from`, `most` at `to`.
        func amount(_ value: Double, from: Double, to: Double, most: Double) -> Double {
            (min(1, max(0, (value - from) / (to - from))) * most).rounded()
        }
        // Smoothing one part of a grainy picture shows as a clean patch in it.
        let clean = 1 - min(1, max(0, (measured.grain - 0.03) / 0.05))
        // Red marks and blush are the same colour; where there is blush, it stays.
        let bare = 1 - min(1, max(0, (measured.blush - 0.15) / 0.09))
        return SkinSliders(
            smooth: (amount(measured.roughness, from: 0.009, to: 0.030, most: 32) * clean).rounded(),
            evenTone: (amount(measured.blotchiness, from: 0.012, to: 0.032, most: 55)
                * (0.35 + 0.65 * bare)).rounded(),
            redness: (amount(measured.redShare, from: 0.02, to: 0.10, most: 30) * bare).rounded(),
            shine: amount(measured.shineShare, from: 0.01, to: 0.10, most: 12),
            darkCircle: amount(measured.underEyes, from: 0.10, to: 0.40, most: 20))
    }

    // MARK: - Light

    /// Lightness (linear) of lit skin below which a face is too dark, above which
    /// it is too bright.
    static let skinRange = 0.30...0.50
    /// Share of the way there: a dark face may be meant so, or be dark skin.
    static let lightShare = 0.6
    static let mostStops = 0.8

    /// White balance and exposure. `response` is how a RAW file answers to the
    /// sliders; without one they are taken to act as on a JPEG.
    public static func light(
        _ measured: ColorMeasurement, response: RAWColorResponse? = nil
    ) -> LightCorrection {
        var answer = whiteBalance(measured) ?? LightCorrection(temperature: 0, tint: 0)
        if let response, let neutral = measured.neutral, answer.temperature != 0 || answer.tint != 0 {
            let goal = ColorMatch.apply(
                temperature: answer.temperature, tint: answer.tint, exposure: 0, to: neutral)
            answer =
                (try? response.refined(answer, from: neutral, to: goal, matchesBrightness: false))
                ?? answer
        }
        guard let skin = measured.skin else { return answer }
        // Brightness on its own: a brighter development is a paler one, and one
        // answer for both would make up for that with colour.
        func luminance(_ stops: Double) -> Double {
            let exposure = stops / ColorMatch.exposureStops
            let settings = RAWDevelopment(
                exposure: exposure, temperature: answer.temperature / 100, tint: answer.tint / 100)
            let shown =
                (try? response?.color(skin, under: settings, anyBrightness: false))
                ?? ColorMatch.apply(
                    temperature: answer.temperature, tint: answer.tint, exposure: exposure * 100,
                    to: skin)
            return ColorMatch.luminance(shown)
        }
        let now = luminance(0)
        let wanted = stops(for: now)
        var given = wanted
        if wanted != 0 {
            for _ in 0..<3 {
                given += wanted - log2(max(luminance(given), 1e-4) / max(now, 1e-4))
                given = min(mostStops, max(-mostStops, given))
            }
        }
        answer.exposure = (given / ColorMatch.exposureStops * 1000).rounded() / 10
        return answer
    }

    static func stops(for luminance: Double) -> Double {
        guard luminance > 0 else { return 0 }
        let nearest = min(skinRange.upperBound, max(skinRange.lowerBound, luminance))
        return min(mostStops, max(-mostStops, lightShare * log2(nearest / luminance)))
    }

    /// The balance of the scene as far as the skin allows it. Pink blossom or a
    /// wall of one colour looks like coloured light; balancing it turns the face
    /// green. So the skin may not lose more redness than leaves it skin.
    public static func whiteBalance(_ measured: ColorMeasurement) -> LightCorrection? {
        guard let neutral = measured.neutral,
            let full = ColorMatch.neutralising(neutral)
        else { return nil }
        guard let skin = measured.skin else {
            // Nothing to check it against: only what a camera is usually off by.
            let size = max(abs(full.temperature) / 15, abs(full.tint) / 30)
            return size > 1 ? scaled(full, 1 / size) : full
        }
        func redness(_ share: Double) -> Double {
            let c = ColorMatch.apply(
                temperature: full.temperature * share, tint: full.tint * share, exposure: 0,
                to: skin)
            return log(c.x / max(c.y, 1e-6))
        }
        let asShot = redness(0)
        let limits = min(asShot, 0.55)...max(asShot, 0.95)
        var share = 1.0
        while share > 0, !limits.contains(redness(share)) { share -= 0.05 }
        return scaled(full, max(0, share))
    }

    private static func scaled(_ c: LightCorrection, _ share: Double) -> LightCorrection {
        LightCorrection(
            temperature: (c.temperature * share * 10).rounded() / 10,
            tint: (c.tint * share * 10).rounded() / 10)
    }

    /// "Vùng sáng" and "Vùng tối" for a frame that `stops` will be added to. Positive
    /// "Vùng sáng" pulls highlights down here, the other way round from Lightroom.
    public static func tones(of image: CGImage, stops: Double) -> (highlights: Double, shadows: Double) {
        guard let luminances = ColorMeasurement.luminances(of: image), !luminances.isEmpty else {
            return (0, 0)
        }
        let gain = exp2(stops)
        let count = Double(luminances.count)
        let bright = Double(luminances.filter { $0 * gain > 0.8 }.count) / count
        let dark = Double(luminances.filter { $0 * gain < 0.012 }.count) / count
        return (
            (min(1, max(0, (bright - 0.01) / 0.20)) * 45).rounded(),
            (min(1, max(0, (dark - 0.05) / 0.35)) * 20).rounded()
        )
    }

    // MARK: - All of it

    public struct Values: Sendable, Equatable {
        public var light: LightCorrection
        public var highlights: Double
        public var shadows: Double
        /// `nil` when no face could be judged; the skin sliders are then left alone.
        public var skin: SkinSliders?
        /// The photo carries the profile of its lens.
        public var hasLensProfile: Bool

        public init(
            light: LightCorrection, highlights: Double = 0, shadows: Double = 0,
            skin: SkinSliders? = nil, hasLensProfile: Bool = false
        ) {
            self.light = light
            self.highlights = highlights
            self.shadows = shadows
            self.skin = skin
            self.hasLensProfile = hasLensProfile
        }

        /// Writes only the sliders that were worked out. The look, the shape of the
        /// face and everything else stay as the user has them.
        public func applied(to state: EditState) -> EditState {
            var state = light.applied(to: state)
            let color = EditState.SectionKey.color
            state.setSlider(ColorSliders.Key.highlights, in: color, to: highlights)
            state.setSlider(ColorSliders.Key.shadows, in: color, to: shadows)
            if let skin {
                let section = EditState.SectionKey.skin
                state.setSlider(SkinSliders.Key.smooth, in: section, to: skin.smooth)
                state.setSlider(SkinSliders.Key.evenTone, in: section, to: skin.evenTone)
                state.setSlider(SkinSliders.Key.redness, in: section, to: skin.redness)
                state.setSlider(SkinSliders.Key.shine, in: section, to: skin.shine)
                state.setSlider(SkinSliders.Key.darkCircle, in: section, to: skin.darkCircle)
            }
            if hasLensProfile {
                state[section: EditState.SectionKey.lens][LensSettings.Key.profile] = .bool(true)
            }
            return state
        }
    }

    public static let maskKinds = ColorMeasurement.maskKinds.union(SkinMeasurement.maskKinds)

    /// - Parameters:
    ///   - image: the untouched photo at canvas size, `faces` in its pixels.
    ///   - response: for a photo whose light is corrected in the RAW development.
    public static func values(
        for image: CGImage, faces: [FaceRenderInput], response: RAWColorResponse? = nil,
        hasLensProfile: Bool = false
    ) -> Values {
        let light = light(ColorMeasurement.measure(image, faces: faces), response: response)
        let stops = (light.exposure ?? 0) / 100 * ColorMatch.exposureStops
        let tones = tones(of: image, stops: stops)
        return Values(
            light: light, highlights: tones.highlights, shadows: tones.shadows,
            skin: SkinMeasurement.measure(image, faces: faces).map(skin),
            hasLensProfile: hasLensProfile)
    }
}
