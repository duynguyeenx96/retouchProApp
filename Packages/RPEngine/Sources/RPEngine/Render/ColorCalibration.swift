import Foundation
import RPCore
import simd

/// Lightroom's "Camera Calibration": where pure red, green and blue sit, and a
/// green–magenta tint in the shadows (docs/ADR-0035, docs/ADR-0062).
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
    /// Zone saturation "Sắc độ vùng tối" stands for at ±100.
    static let shadowTintMax = 50.0

    /// Linear ProPhoto RGB before the tone curve. Every grey stays exactly where it was.
    /// `values` are −100…100 in ``CalibrationAxis`` order.
    static func matrix(_ values: [Double]) -> simd_double3x3 {
        zip(values, LightroomTables.calibration).reduce(matrix_identity_double3x3) {
            $0 + ColorResponse.matrix($1.1) * ($1.0 / 100)
        }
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

    /// Each region as Camera Raw was measured to bend it, placed by the splits. Black and
    /// white stay.
    func value(at x: Double) -> Double {
        typealias T = LightroomTables
        let (s, m, h) = (shadowSplit / 100, midtoneSplit / 100, highlightSplit / 100)
        /// - Parameters:
        ///   - places: where the standard places 0, ¼ (or ½), ½ (or ¾) and 1 are now.
        ///   - isDark: the region sits below the middle.
        func region(
            _ amount: Double, _ up: [[Int16]], _ down: [[Int16]], places: [Double],
            width: Double, isDark: Bool
        ) -> Double {
            guard amount != 0 else { return 0 }
            let at = ColorResponse.interpolate(
                x, places, isDark ? [0, 0.25, 0.5, 1] : [0, 0.5, 0.75, 1])
            let table = amount > 0 ? up : down
            let t = min(max(((isDark ? at : 1 - at) - 0.3) / 0.2, 0), 1)
            let near = 1 - 0.5 * t * t * (3 - 2 * t)
            return ColorResponse.measured(table[0], table[1], amount: amount / 100, at)
                * (1 + (width - 1) * near)
        }
        return x
            + region(
                shadows, T.parametricShadowsUp, T.parametricShadowsDown,
                places: [0, s, m, 1], width: s / 0.25, isDark: true)
            + region(
                darks, T.parametricDarksUp, T.parametricDarksDown,
                places: [0, m / 2, m, 1], width: m / 0.5, isDark: true)
            + region(
                lights, T.parametricLightsUp, T.parametricLightsDown,
                places: [0, m, (1 + m) / 2, 1], width: (1 - m) / 0.5, isDark: false)
            + region(
                highlights, T.parametricHighlightsUp, T.parametricHighlightsDown,
                places: [0, m, h, 1], width: (1 - h) / 0.25, isDark: false)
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
