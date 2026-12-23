import Foundation
import RPCore
import simd

/// Lightroom's "Camera Calibration": where pure red, green and blue sit, and a
/// green–magenta tint in the shadows (docs/ADR-0035).
public enum CalibrationAxis: Int, Sendable, CaseIterable {
    case redHue, redSaturation, greenHue, greenSaturation, blueHue, blueSaturation, shadowTint

    /// The parameter name in a colour section.
    public var key: String {
        switch self {
        case .redHue: "calRedHue"
        case .redSaturation: "calRedSat"
        case .greenHue: "calGreenHue"
        case .greenSaturation: "calGreenSat"
        case .blueHue: "calBlueHue"
        case .blueSaturation: "calBlueSat"
        case .shadowTint: "calShadowTint"
        }
    }

    /// The name a Lightroom `.xmp` uses.
    var lightroomName: String {
        switch self {
        case .redHue: "RedHue"
        case .redSaturation: "RedSaturation"
        case .greenHue: "GreenHue"
        case .greenSaturation: "GreenSaturation"
        case .blueHue: "BlueHue"
        case .blueSaturation: "BlueSaturation"
        case .shadowTint: "ShadowTint"
        }
    }
}

enum ColorCalibration {
    /// How much of the neighbouring primary is mixed in at hue ±100, linear light.
    static let hueMax = 0.35
    /// How far a primary moves from grey at saturation ±100.
    static let saturationMax = 0.30
    /// Zone saturation "Sắc độ vùng tối" stands for at ±100.
    static let shadowTintMax = 50.0

    /// Linear RGB → linear RGB. Moves the three primaries, then rescales them so
    /// that they still add up to white: every grey stays exactly where it was.
    /// `values` are −100…100 in ``CalibrationAxis`` order.
    static func matrix(_ values: [Double]) -> simd_double3x3 {
        guard values.prefix(6).contains(where: { $0 != 0 }) else { return matrix_identity_double3x3 }
        var columns = simd_double3x3()
        for primary in 0..<3 {
            let hue = values[primary * 2] / 100
            let saturation = values[primary * 2 + 1] / 100
            var colour = SIMD3<Double>()
            colour[primary] = 1
            colour[(primary + (hue > 0 ? 1 : 2)) % 3] += abs(hue) * hueMax
            let grey = SIMD3(repeating: colour.sum() / 3)
            columns[primary] = grey + (colour - grey) * (1 + saturation * saturationMax)
        }
        let scale = columns.inverse * SIMD3<Double>(repeating: 1)
        return columns * simd_double3x3(diagonal: scale)
    }

    static func shadowTint(_ values: [Double]) -> ZoneTint {
        let value = values[CalibrationAxis.shadowTint.rawValue]
        return ZoneTint(hue: value > 0 ? 300 : 120, saturation: abs(value) / 100 * shadowTintMax)
    }
}

/// Lightroom's parametric curve, turned into a drawn one when a preset is read.
struct ParametricCurve: Sendable, Equatable {
    var shadows = 0.0
    var darks = 0.0
    var lights = 0.0
    var highlights = 0.0
    var shadowSplit = 25.0
    var midtoneSplit = 50.0
    var highlightSplit = 75.0

    var isIdentity: Bool { shadows == 0 && darks == 0 && lights == 0 && highlights == 0 }

    /// Each region is a smooth bump whose height follows its width; black and
    /// white stay, and the result never turns back down.
    func value(at x: Double) -> Double {
        let (s, m, h) = (shadowSplit / 100, midtoneSplit / 100, highlightSplit / 100)
        func bump(_ low: Double, _ peak: Double, _ high: Double) -> Double {
            guard x > low, x < high else { return 0 }
            let t = x < peak ? (x - low) / (peak - low) : (high - x) / (high - peak)
            return 0.4 * min(peak - low, high - peak) * t * t * (3 - 2 * t)
        }
        return x + shadows / 100 * bump(0, 0.75 * s, m) + darks / 100 * bump(0, (s + m) / 2, h)
            + lights / 100 * bump(s, (m + h) / 2, 1)
            + highlights / 100 * bump(m, 1 - 0.75 * (1 - h), 1)
    }

    var toneCurve: ToneCurve {
        var highest = 0.0
        return ToneCurve(
            stride(from: 0.0, through: 255, by: 15).map { x in
                highest = max(highest, min(max(value(at: x / 255), 0), 1))
                return ToneCurve.Point(x, (highest * 255 * 10).rounded() / 10)
            })
    }
}
