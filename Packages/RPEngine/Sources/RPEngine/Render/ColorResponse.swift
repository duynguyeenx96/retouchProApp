import Foundation
import RPCore
import simd

/// The colours a RAW file was developed to when it was opened, before anyone moved a
/// slider.
public struct AsShotWhiteBalance: Hashable, Sendable {
    public var kelvin: Double
    public var tint: Double
    public init(kelvin: Double, tint: Double) {
        self.kelvin = kelvin
        self.tint = tint
    }
}

/// The arithmetic behind the tone, colour and grading sliders: what Camera Raw does with
/// the same values, as measured (docs/ADR-0062). Everything that is the same for a whole
/// picture is worked out here and handed to `ColorShaders.metal` as tables.
enum ColorResponse {
    static let count = 257
    /// The exposure table reaches this encoded value: saturation can push a channel past 1.
    static let reach = 1.5

    /// The tables of ``build(_:developsExposure:)``, in order. The shader has the same list.
    enum Table: Int, CaseIterable {
        case unbase, develop, highlights, highlightsDark, shadows, shadowsDark, shadowsSpread
        case whitesFull, whitesShort, blacksFull, blacksShort, contrast, drawn
        case zoneShadows, zoneMidtones, zoneHighlights, red, green, blue, base
    }

    // MARK: - Curves

    static func decode(_ v: Double) -> Double {
        let x = max(v, 0)
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    static func encode(_ v: Double) -> Double {
        let x = max(v, 0)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }

    static func interpolate(_ x: Double, _ xs: [Double], _ ys: [Double]) -> Double {
        guard x > xs[0] else { return ys[0] }
        guard let i = xs.firstIndex(where: { $0 >= x }) else { return ys[ys.count - 1] }
        return ys[i - 1] + (ys[i] - ys[i - 1]) * (x - xs[i - 1]) / (xs[i] - xs[i - 1])
    }

    /// A measured table at `x`, 0…1.
    static func measured(_ table: [Int16], _ x: Double) -> Double {
        let u = min(max(x, 0), 1) * Double(table.count - 1)
        let i = min(Int(u), table.count - 2)
        let a = Double(table[i])
        return (a + (Double(table[i + 1]) - a) * (u - Double(i))) / LightroomTables.scale
    }

    /// Between nothing, the table at 50 and the one at 100.
    static func measured(_ half: [Int16], _ full: [Int16], amount: Double, _ x: Double) -> Double {
        let a = abs(amount)
        let middle = measured(half, x)
        guard a > 0.5 else { return middle * 2 * a }
        return middle + (measured(full, x) - middle) * (2 * a - 1)
    }

    /// The camera profile's tone curve, encoded in and out.
    static func base(_ x: Double) -> Double {
        x >= 1 ? 1 : x + measured(LightroomTables.base, x)
    }

    static func unbase(_ y: Double) -> Double {
        var (low, high) = (0.0, 1.0)
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if base(middle) < y { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    /// Light before the tone curve → the encoded value after it, `stops` brighter.
    static func develop(_ light: Double, stops: Double) -> Double {
        let x = light * exp2(stops)
        let plain = base(encode(x))
        guard stops > 0, x > 0.45 else { return plain }
        let rolled = interpolate(
            x, LightroomTables.shoulderInput, LightroomTables.shoulderOutput)
        return plain + (rolled - plain) * min(stops, 1)
    }

    /// A zone's weight at tone `x`: "Hoà vùng" picks between three, balance moves the tone.
    static func zoneWeight(
        _ tables: [[Double]], at x: Double, blending: Double, balance: Double
    ) -> Double {
        let b = balance / 100
        let inside = min(max(x, 1e-6), 1 - 1e-6)
        let odds = log(inside / (1 - inside)) + 1.2 * b + 0.8 * b * abs(b)
        let moved = 1 / (1 + exp(-odds))
        let t = min(max(blending, 0), 100) / 50
        let i = t < 1 ? 0 : 1
        let low = interpolate(moved, LightroomTables.zoneTone, tables[i])
        let high = interpolate(moved, LightroomTables.zoneTone, tables[i + 1])
        return low + (high - low) * (t - Double(i))
    }

    // MARK: - All of them

    /// ``Table`` after ``Table``, ``count`` entries each.
    static func build(_ s: ColorSliders, developsExposure: Bool) -> [Float] {
        typealias T = LightroomTables
        var out: [Float] = []
        out.reserveCapacity(Table.allCases.count * count)
        let steps = (0..<count).map { Double($0) / Double(count - 1) }
        func add(_ value: (Double) -> Double) { for x in steps { out.append(Float(value(x))) } }
        let stops = developsExposure ? s.exposure / 100 * ColorMatch.exposureStops : 0
        let highlights = s.highlights / 100
        let shadows = s.shadows / 100
        let whites = s.whites / 100
        let blacks = s.blacks / 100
        let contrast = s.contrast / 100

        add(unbase)
        add { develop(decode($0 * reach), stops: stops) }
        let h = highlights < 0 ? T.highlightsDown : T.highlightsUp
        for table in h { add { abs(highlights) * measured(table, $0) } }
        let d = shadows < 0 ? T.shadowsDown : T.shadowsUp
        for table in d { add { abs(shadows) * measured(table, $0) } }
        for end in 0..<2 {
            add {
                whites > 0
                    ? measured(T.whitesUp50[end], T.whitesUp100[end], amount: whites, $0)
                    : measured(T.whitesDown[0], T.whitesDown[1], amount: whites, $0)
            }
        }
        for end in 0..<2 {
            add {
                blacks < 0
                    ? measured(T.blacksDown50[end], T.blacksDown100[end], amount: blacks, $0)
                    : measured(T.blacksUp[0], T.blacksUp[1], amount: blacks, $0)
            }
        }
        let c = contrast < 0 ? T.contrastDown : T.contrastUp
        add { $0 + measured(c[0], c[1], amount: contrast, $0) }
        func drawn(_ channel: ToneCurve.Channel) {
            guard let curve = s.toneCurves[channel] else { return add { $0 } }
            let values = curve.values(at: steps.map { $0 * ToneCurve.maximum })
            for value in values { out.append(Float(value / ToneCurve.maximum)) }
        }
        drawn(.rgb)
        for table in [T.shadowsWeight, T.midtonesWeight, T.highlightsWeight] {
            add {
                zoneWeight(table, at: $0, blending: 50 + s.gradeBlending, balance: s.gradeBalance)
            }
        }
        for channel in [ToneCurve.Channel.red, .green, .blue] { drawn(channel) }
        add(base)
        return out
    }

    // MARK: - Colour

    /// Linear sRGB → linear ProPhoto RGB (D50, Bradford), and back.
    static let toProPhoto = matrix([
        0.5292979, 0.3300824, 0.1406197, 0.0983639, 0.8734614, 0.0281747, 0.0168767, 0.1176665,
        0.8654568,
    ])
    static let fromProPhoto = toProPhoto.inverse

    static func matrix(_ rows: [Double]) -> simd_double3x3 {
        simd_double3x3(rows: [
            SIMD3(rows[0], rows[1], rows[2]), SIMD3(rows[3], rows[4], rows[5]),
            SIMD3(rows[6], rows[7], rows[8]),
        ])
    }

    /// Linear ProPhoto before the tone curve: `from`'s white balance → `to`'s, `amount`
    /// (0…1) of the way.
    static func whiteBalance(
        from: AsShotWhiteBalance, to: AsShotWhiteBalance, amount: Double
    ) -> simd_double3x3 {
        let mired = (WhiteBalance.mired(to.kelvin) - WhiteBalance.mired(from.kelvin)) / 1000
        let tint = (to.tint - from.tint) / 1000
        let log =
            (matrix(LightroomTables.perMired) * mired + matrix(LightroomTables.perTint) * tint)
            * amount
        // exp by squaring: sixteen terms of a matrix this small are exact.
        var result = matrix_identity_double3x3
        var term = matrix_identity_double3x3
        let small = log * (1.0 / 64)
        for n in 1...16 {
            term = term * small * (1 / Double(n))
            result += term
        }
        for _ in 0..<6 { result = result * result }
        return result
    }

    /// The pure hue, 0…1 per channel.
    static func pure(_ hue: Double) -> SIMD3<Double> {
        func ramp(_ offset: Double) -> Double {
            let k = (offset + hue / 60).truncatingRemainder(dividingBy: 6)
            return 1 - min(max(min(k, 4 - k), 0), 1)
        }
        return SIMD3(ramp(5), ramp(3), ramp(1))
    }

    static let luma = SIMD3(0.28804, 0.71187, 0.00009)

    /// What a tint multiplies the odds of each channel by, per unit of zone weight.
    struct Grade {
        var shadows = SIMD3<Double>()
        var midtones = SIMD3<Double>()
        var highlights = SIMD3<Double>()
        var global = SIMD3<Double>()
        var isIdentity: Bool {
            [shadows, midtones, highlights, global].allSatisfy { $0 == .zero }
        }
    }

    static func grade(_ s: ColorSliders) -> Grade {
        func coloured(_ tint: ZoneTint) -> SIMD3<Double> {
            let c = pure(tint.hue)
            return (c - (c * luma).sum()) * (tint.saturation / 100)
        }
        func split(_ tint: ZoneTint) -> SIMD3<Double> {
            (2 * pure(tint.hue) - 1) * (tint.saturation / 100)
        }
        return Grade(
            shadows: 2.1
                * (coloured(s.tints[0]) + coloured(ColorCalibration.shadowTint(s.calibration))),
            midtones: 0.57 * split(s.tints[1]), highlights: 1.93 * coloured(s.tints[2]),
            global: 0.57 * split(s.tints[3]))
    }
}
