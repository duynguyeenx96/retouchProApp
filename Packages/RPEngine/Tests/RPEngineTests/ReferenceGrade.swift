import Foundation
import RPCore
import simd

@testable import RPEngine

/// The grade of docs/ADR-0062 in `Double`, one linear sRGB colour at a time, written from
/// the document. The measured numbers (``LightroomTables``, through the same functions the
/// node builds its tables with) are shared; how they are combined is not.
struct ReferenceGrade {
    private let s: ColorSliders
    private let stops: Double
    private let primaries: simd_double3x3
    private let shift: simd_double3x3?
    private let tints: ColorResponse.Grade
    private var light: [Double] = []
    private var ends: [Double] = []

    /// `nil` when nothing here is moved.
    init?(
        _ sliders: ColorSliders, source: [Float], width: Int, height: Int, developsExposure: Bool,
        shift: simd_double3x3? = nil
    ) {
        s = sliders
        stops = developsExposure ? sliders.exposure / 100 * 5 : 0
        tints = ColorResponse.grade(sliders)
        primaries = ColorCalibration.matrix(sliders.calibration)
        self.shift = shift
        guard
            stops != 0 || shift != nil || sliders.movesTones || sliders.mixesBands
                || sliders.movesPrimaries || !tints.isIdentity || sliders.vibrance != 0
                || sliders.saturation != 0
                || !sliders.toneCurves.isEmpty
        else { return nil }
        makeToneCurves(Statistics(source: source, width: width, height: height))
    }

    // MARK: - What the picture is like

    struct Statistics {
        var dark = 0.0, spread = 0.0, whiteShort = 0.0, blackShort = 0.0

        init(source: [Float], width: Int, height: Int) {
            let grid = ColorRenderNode.analysisSize(width: width, height: height)
            var tones: [[Double]] = [[], [], []]
            for gy in 0..<grid.height {
                for gx in 0..<grid.width {
                    let x0 = gx * width / grid.width
                    let y0 = gy * height / grid.height
                    let x1 = min(width, max(x0 + 1, (gx + 1) * width / grid.width))
                    let y1 = min(height, max(y0 + 1, (gy + 1) * height / grid.height))
                    var sum = SIMD3<Double>()
                    var n = 0.0
                    for y in stride(from: y0, to: y1, by: max(1, (y1 - y0 + 7) / 8)) {
                        for x in stride(from: x0, to: x1, by: max(1, (x1 - x0 + 7) / 8)) {
                            let o = (y * width + x) * 4
                            for i in 0..<3 {
                                sum[i] += ColorReference.clamp01(Double(source[o + i]))
                            }
                            n += 1
                        }
                    }
                    sum /= n
                    let c = ReferenceGrade.clamped(
                        ColorResponse.toProPhoto
                            * SIMD3(
                                ColorReference.toLinear(sum.x), ColorReference.toLinear(sum.y),
                                ColorReference.toLinear(sum.z)))
                    tones[0].append(ColorReference.toSRGB((c * ColorResponse.luma).sum()))
                    tones[1].append(ColorReference.toSRGB(c.max()))
                    tones[2].append(ColorReference.toSRGB(c.min()))
                }
            }
            func percentile(_ values: [Double], _ share: Double) -> Double {
                let sorted = values.sorted()
                return sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))]
            }
            let median = percentile(tones[0], 0.5)
            dark = ColorReference.clamp01((0.5 - median) / 0.15)
            spread = percentile(tones[0], 0.9) - median
            whiteShort = ColorReference.clamp01((0.98 - percentile(tones[1], 0.99)) / 0.115)
            blackShort = ColorReference.clamp01((percentile(tones[2], 0.01) - 0.07) / 0.12)
        }
    }

    // MARK: - Tone curves

    private static let steps = 1024

    private static func read(_ curve: [Double], _ x: Double) -> Double {
        let u = ColorReference.clamp01(x) * Double(curve.count - 1)
        let i = min(Int(u), curve.count - 2)
        return curve[i] + (curve[i + 1] - curve[i]) * (u - Double(i))
    }

    private mutating func makeToneCurves(_ picture: Statistics) {
        typealias T = LightroomTables
        func rising(_ added: (Double) -> Double) -> [Double] {
            var highest = 0.0
            return (0...Self.steps).map {
                let x = Double($0) / Double(Self.steps)
                highest = max(highest, ColorReference.clamp01(x + added(x)))
                return highest
            }
        }
        let h = s.highlights < 0 ? T.highlightsDown : T.highlightsUp
        let d = s.shadows < 0 ? T.shadowsDown : T.shadowsUp
        let read = ColorResponse.measured(_:_:)
        let highlights = rising {
            abs(s.highlights) / 100 * (read(h[0], $0) + read(h[1], $0) * picture.dark)
        }
        let shadows = rising {
            abs(s.shadows) / 100
                * (read(d[0], $0) + read(d[1], $0) * picture.dark + read(d[2], $0) * picture.spread)
        }
        light = highlights.map { Self.read(shadows, $0) }
        func end(_ amount: Double, _ half: [[Int16]], _ full: [[Int16]], _ short: Double, _ x: Double)
            -> Double
        {
            let at = half.indices.map {
                ColorResponse.measured(half[$0], full[$0], amount: amount / 100, x)
            }
            return at.count == 1 ? at[0] : at[0] + (at[1] - at[0]) * short
        }
        let whites = rising {
            s.whites > 0
                ? end(s.whites, T.whitesUp50, T.whitesUp100, picture.whiteShort, $0)
                : end(s.whites, [T.whitesDown[0]], [T.whitesDown[1]], 0, $0)
        }
        let blacks = rising {
            s.blacks < 0
                ? end(s.blacks, T.blacksDown50, T.blacksDown100, picture.blackShort, $0)
                : end(s.blacks, [T.blacksUp[0]], [T.blacksUp[1]], 0, $0)
        }
        let contrast = s.contrast < 0 ? T.contrastDown : T.contrastUp
        ends = whites.map {
            let x = Self.read(blacks, $0)
            let y = x + ColorResponse.measured(
                contrast[0], contrast[1], amount: s.contrast / 100, x)
            return (s.toneCurves[.rgb]?.value(at: y * 255)).map { $0 / 255 } ?? y
        }
    }

    // MARK: - One colour

    static func clamped(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(ColorReference.clamp01(c.x), ColorReference.clamp01(c.y), ColorReference.clamp01(c.z))
    }

    /// The largest and the smallest channel through `curve`, the third in proportion.
    private static func keepingHue(
        _ c: SIMD3<Double>, _ curve: (Double) -> Double
    ) -> SIMD3<Double> {
        let (hi, lo) = (c.max(), c.min())
        let (top, bottom) = (curve(hi), curve(lo))
        guard hi - lo > 1e-9 else { return SIMD3(repeating: bottom) }
        return bottom + (c - lo) / (hi - lo) * (top - bottom)
    }

    func apply(_ linearSRGB: SIMD3<Double>) -> SIMD3<Double> {
        let encode = ColorReference.toSRGB
        let decode = ColorReference.toLinear
        var c = Self.clamped(ColorResponse.toProPhoto * linearSRGB)

        if s.movesPrimaries || shift != nil || s.mixesBands
            || s.saturation != 0 || stops != 0
        {
            var u = Self.keepingHue(c) { decode(ColorResponse.unbase(encode($0))) }
            if let shift {
                // Less and less near white, and not at all where the sensor was full.
                let whiteness = ColorReference.clamp01((encode(c.min()) - 0.75) / 0.25)
                u = simd_max(shift * u * (1 - pow(whiteness, 3.5)) + u * pow(whiteness, 3.5), .zero)
            }
            u = simd_max(primaries * u, .zero)
            if s.mixesBands { u = bands(u) }
            let y = (u * ColorResponse.luma).sum()
            u = simd_max(y + (u - y) * (1 + s.saturation / 100), .zero)
            c = Self.keepingHue(u) { decode(ColorResponse.develop($0, stops: stops)) }
        }
        if s.vibrance != 0 { c = vibrance(c) }
        if s.highlights != 0 || s.shadows != 0 {
            let y = (c * ColorResponse.luma).sum()
            let gain = y > 0 ? decode(Self.read(light, encode(y))) / y : 1
            c = Self.clamped(c * gain)
        }
        if s.whites != 0 || s.blacks != 0 || s.contrast != 0 || s.toneCurves[.rgb] != nil {
            c = Self.keepingHue(c) { decode(Self.read(ends, encode($0))) }
        }
        for (i, channel) in [ToneCurve.Channel.red, .green, .blue].enumerated() {
            guard let curve = s.toneCurves[channel] else { continue }
            c[i] = decode(curve.value(at: encode(c[i]) * 255) / 255)
        }
        if !tints.isIdentity { c = tinted(c) }
        return simd_max(ColorResponse.fromProPhoto * c, .zero)
    }

    private func bands(_ u: SIMD3<Double>) -> SIMD3<Double> {
        let (hi, lo) = (u.max(), u.min())
        guard hi - lo > 1e-6 else { return u }
        let hue = ColorReference.hue((u.x, u.y, u.z))
        let centres = [0.0, 30, 55, 95, 160, 230, 275, 330, 360]
        let up = [30.0, 30, 36, 58.5, 63, 40.5, 49.5, 30]
        let down = [30.0, 30, 30, 36, 58.5, 63, 40.5, 49.5]
        let from = centres.lastIndex { $0 <= hue }!.clamped(to: 0...7)
        let share = (hue - centres[from]) / (centres[from + 1] - centres[from])
        var (turn, more, lum) = (0.0, 0.0, 0.0)
        for (band, w) in [(from, 1 - share), ((from + 1) % 8, share)] {
            let h = s.hslHue[band] / 100
            turn += w * h * (h > 0 ? up[band] : down[band])
            more += w * s.hsl[band] / 100
            lum += w * s.hslLuminance[band] / 100
        }
        let strength = (hi - lo) / hi
        var chroma = 1 - pow(1 - strength, 1 / 2.2)
        if more < 0 {
            chroma *= 1 + more
        } else {
            let room = max(2 * (1 - chroma / 0.62), 0.02)
            let cap = max(3.2 * pow(max(1 - pow(min(hi, 1), 1 / 2.2), 0), 1.1), 0.05)
            chroma *= 1 + 1.15 * more * 0.35 / (1 - 0.65 * more)
                * pow(pow(room, -3) + pow(cap, -3), -1.0 / 3)
        }
        let after = 1 - pow(max(1 - chroma, 0), 2.2)
        let shown = ColorResponse.base(ColorReference.toSRGB(min(hi, 1)))
        var stops = min(5.4 * pow(shown, 1.45), 3.9) * strength * lum
        if stops > 0 { stops *= 1 - min(0.28 * stops, 0.45) }
        let made = ColorReference.hsvToRGB(
            hue: hue + turn, s: after, v: hi * pow(2, stops + min(more, 0) * 0.83 * strength))
        return SIMD3(made.0, made.1, made.2)
    }

    private func vibrance(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let hi = c.max()
        guard hi > 0, hi - c.min() > 1e-9 else { return c }
        let strength = 1 - c.min() / hi
        let room = ColorReference.clamp01(1 - (ColorReference.toSRGB(hi) - 0.55) / 0.45)
        let t = abs(s.vibrance) / 100
        let (colour, light): (Double, Double)
        if s.vibrance < 0 {
            colour = 1 - (0.96 - 0.58 * pow(strength, 1.35)) * pow(t, 0.86)
            light = 1 - 0.48 * (1 - pow((strength - 0.6) / 0.65, 2)) * min(1, strength / 0.1)
                * room * pow(t, 1.32)
        } else {
            let skin = ColorResponse.interpolate(
                ColorReference.hue((c.x, c.y, c.z)), [0, 20, 40, 55, 325, 340, 360],
                [0.25, 0.25, 0.75, 1, 1, 0.5, 0.25])
            colour = 1 + 1.5 / (1 + pow(strength / 0.5, 4)) * skin * pow(t, 1.8)
            light = 1 + 0.13 * min(1, strength / 0.5)
                * (1 - 0.6 * ColorReference.clamp01((strength - 0.8) / 0.2)) * room * t
        }
        let after = min(strength * colour, 1)
        return min(hi * light, 1) * (1 - after / strength * (1 - c / hi))
    }

    private func tinted(_ colour: SIMD3<Double>) -> SIMD3<Double> {
        let c = simd_clamp(colour, SIMD3(repeating: 1e-6), SIMD3(repeating: 1 - 1e-6))
        let tone = ColorReference.toSRGB((c * ColorResponse.luma).sum())
        func weight(_ table: [[Double]]) -> Double {
            ColorResponse.zoneWeight(
                table, at: tone, blending: 50 + s.gradeBlending, balance: s.gradeBalance)
        }
        let (low, middle, high) = (
            weight(LightroomTables.shadowsWeight), weight(LightroomTables.midtonesWeight),
            weight(LightroomTables.highlightsWeight)
        )
        var out = SIMD3<Double>()
        for i in 0..<3 {
            var odds = c[i] / (1 - c[i])
            odds *= max(1 + low * tints.shadows[i], 0.15)
            odds /= max(1 - high * tints.highlights[i], 0.27)
            odds *= exp(middle * tints.midtones[i] + tints.global[i])
            out[i] = odds / (1 + odds)
        }
        return out
    }
}

extension Int {
    fileprivate func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}
