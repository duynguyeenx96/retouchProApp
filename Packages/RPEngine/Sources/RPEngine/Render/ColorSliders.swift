import Foundation
import RPCore

/// One of the eight hue bands the "HSL" sub-group works on.
///
/// Each band fades out at its neighbours' centres, so the weights of a hue always add up
/// to 1. The hue is the one before the tone curve, in ProPhoto primaries
/// (docs/ADR-0062), where the bands sit at 0, 30, 55, 95, 160, 230, 275 and 330°.
public enum HueBand: Int, Sendable, CaseIterable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    /// The colour to show for the band, in degrees, HSV convention (red 0°, green 120°,
    /// blue 240°).
    public var centreDegrees: Double {
        switch self {
        case .red: 0
        case .orange: 30
        case .yellow: 60
        case .green: 120
        case .aqua: 180
        case .blue: 240
        case .purple: 280
        case .magenta: 320
        }
    }

    /// Parameter name inside `EditState.SectionKey.color`.
    public var key: String {
        switch self {
        case .red: "hslRed"
        case .orange: "hslOrange"
        case .yellow: "hslYellow"
        case .green: "hslGreen"
        case .aqua: "hslAqua"
        case .blue: "hslBlue"
        case .purple: "hslPurple"
        case .magenta: "hslMagenta"
        }
    }

    /// The same band's hue and luminance sliders (docs/ADR-0032). ``key`` is
    /// its saturation, which came first.
    public var hueKey: String { key.replacingOccurrences(of: "hsl", with: "hslHue") }
    public var luminanceKey: String { key.replacingOccurrences(of: "hsl", with: "hslLum") }
}

/// One zone's tint: a hue in degrees and how much of it, 0…100.
public struct ZoneTint: Sendable, Equatable {
    public var hue: Double
    public var saturation: Double
    public init(hue: Double = 0, saturation: Double = 0) {
        self.hue = hue
        self.saturation = saturation
    }
}

/// The "Color" slider group (docs/PLAN.md Phase 2): *Exposure, Contrast,
/// Highlights, Shadows, WB, Vibrance, Saturation, Curves, HSL, Auto D&B.*
///
/// Ten names in the plan, **18 keys** here. Two of the ten are sub-groups, in
/// exactly the way the "Mặt" list writes "Mũi (thu nhỏ/sống/đầu)" as one item and
/// ships three sliders:
///
/// * **WB** → ``wbTemperature`` + ``wbTint``. A white balance control without a
///   green/magenta axis is half a control; both axes are one 0–100 slider each.
/// * **HSL** → eight per-hue-band saturation sliders (``hsl``, indexed by
///   ``HueBand``).
///
/// docs/ADR-0032 added what Lightroom presets are made of: ``whites`` and
/// ``blacks``, a hue and a luminance slider per band, a tint per ``GradeZone``,
/// and ``toneCurves``, which are drawn curves and not sliders.
///
/// ## Most sliders are −100…100, a few are 0…100, all default 0
///
/// This is the **only** bidirectional group in the project (docs/ADR-0016).
/// `Slider.range(for:in:)` scopes it: "Da", "Mặt" and "Mắt / Răng" still clamp to
/// 0…100 and are untouched. The reason to widen this one is that a photograph can
/// arrive already over-processed, and then the fix is *less* exposure / contrast /
/// saturation than the file has, which a one-directional slider cannot express.
///
/// Widening does not break the contract every node depends on. What that contract
/// needs is "absent == neutral == the default", because `EditSection.setSlider`
/// **deletes** a key set back to its default (`RPCore/EditState.swift`); 0 is
/// still the default and still the identity, it now simply has values on both
/// sides. A slider *centred at 50* would still be illegal, and there is none.
///
/// Each direction is chosen and documented rather than implied:
///
/// | slider | at +100 | at −100 |
/// |---|---|---|
/// | `exposure` | **brighter**, +5 EV | **darker**, −5 EV (symmetric in stops, not in gain) |
/// | `contrast` | more contrast | flatter |
/// | `highlights` | highlights pushed **up** | highlights pulled **down** (recovery) |
/// | `shadows` | shadows pulled **up** (lift) | shadows pushed **down** |
/// | `wbTemperature` | **warmer** — declares 50000 K light | **cooler** — declares 2000 K light |
/// | `wbTint` | toward **magenta** | toward **green** |
/// | `vibrance` | more saturation in the least saturated colours | less, same weighting |
/// | `saturation` | twice as far from grey, before the tone curve | grayscale |
/// | `hsl…` | more saturation in that hue band | less, down to grey at −100 |
/// | `curves` | more of the fixed film curve | **not available — 0…100** |
/// | `autoDodgeBurn` | more local-luminance evening | **not available — 0…100** |
///
/// Every sign is Lightroom's, and so is what the sliders do that Lightroom has too
/// (docs/ADR-0062); how much of each is measured there and kept in ``LightroomTables``. `highlights` ran the other way round until docs/ADR-0052;
/// values saved before that are turned round as they are read.
///
/// ### Why two sliders stay one-directional
/// * `curves` is the *amount* of one fixed film look (``ColorToneCurve``). The
///   opposite of a look is not a look, and mechanically the extrapolation past 0
///   clips: the curve's lifted toe (0.030) maps to a negative value and crushes
///   the bottom 3 % to black, exactly the clipping this node was designed to
///   avoid. The bidirectional version of "Curves" is a knot editor, which
///   docs/ADR-0012 already defers.
/// * `autoDodgeBurn` is a **correction**: it measures this frame's local
///   luminance error and reduces it. Negated it would *amplify* blotchiness, and
///   no user dragging a slider named "Dodge & Burn tự động" to the left is asking
///   for that. If "more local contrast" is ever wanted it is a different slider
///   with a different name, not this one's negative half.
///
/// Both are listed in `Slider.oneDirectionalParameters` in RPCore (that is where
/// the clamp happens); `ColorRenderNodeTests.rangesAreScopedToTheColorGroup` pins
/// the two lists together, because RPCore cannot import RPEngine's key names.
public struct ColorSliders: Sendable, Equatable {
    /// **Exposure**, −100…100 — ±5 EV. The photo's own is a gain in linear light
    /// (docs/ADR-0023); a preset's is made before the tone curve, with a shoulder.
    public var exposure: Double = 0
    /// **Contrast**, −100…100.
    public var contrast: Double = 0
    /// **Highlights**, −100…100. A gain that follows a colour's lightness, so hues stay;
    /// how far it reaches depends on how dark the picture is.
    public var highlights: Double = 0
    /// **Shadows**, −100…100, the same at the dark end.
    public var shadows: Double = 0
    /// **WB, temperature axis**, −100…100 — warmer above 0, cooler below
    /// (docs/ADR-0023). Brightness stays.
    public var wbTemperature: Double = 0
    /// **WB, tint axis**, −100…100 — toward magenta above 0 (green pulled down),
    /// toward green below.
    public var wbTint: Double = 0
    /// **Vibrance**, −100…100 — strongest on weak colours, held back on skin.
    public var vibrance: Double = 0
    /// **Saturation**, −100…100 — the same for every colour; grey at −100.
    public var saturation: Double = 0
    /// **Curves**, **0…100** — the amount of a fixed per-channel film curve
    /// (lifted toe, rolled shoulder, cool shadows / warm highlights), applied
    /// through a 256-entry LUT texture. Not a knot editor; see ``ColorToneCurve``.
    /// One-directional on purpose — the opposite of a look is not a look, and
    /// extrapolating past 0 clips both ends (see the type's doc comment).
    public var curves: Double = 0
    /// **Auto D&B**, **0…100** — the port of `panelpts/RetouchProUXP`
    /// `dodgeBurnMaps` + `autoDodgeBurn`: evens out local luminance blocks by
    /// dodging what is darker than its surroundings and burning what is brighter.
    /// One-directional on purpose — the negative half would amplify the very
    /// blotchiness it exists to remove (see the type's doc comment).
    public var autoDodgeBurn: Double = 0
    /// **HSL**, −100…100 each — per-hue-band saturation, indexed by
    /// ``HueBand/rawValue``.
    /// Always ``HueBand/allCases``.count long; a shorter or longer array is
    /// padded/truncated by ``init(exposure:contrast:highlights:shadows:wbTemperature:wbTint:vibrance:saturation:curves:autoDodgeBurn:hsl:)``.
    public private(set) var hsl: [Double]
    /// **Whites**, −100…100: moves the bright end itself. Positive is brighter.
    public var whites: Double = 0
    /// **Blacks**, −100…100: moves the dark end itself. Positive is brighter.
    public var blacks: Double = 0
    /// Per-band hue rotation and luminance, −100…100, indexed like ``hsl``.
    public private(set) var hslHue: [Double]
    public private(set) var hslLuminance: [Double]
    /// One tint per ``GradeZone``, in `allCases` order.
    public private(set) var tints: [ZoneTint]
    /// −100…100; positive gives the highlights more of the picture.
    public var gradeBalance: Double = 0
    /// −50…50: how far the zones overlap, 0 being Lightroom's 50. No slider; it comes
    /// with a preset.
    public var gradeBlending: Double = 0
    /// The white balance a preset names, for a RAW photo.
    public var presetWhiteBalance: AsShotWhiteBalance?
    /// Only the curves that are not a straight line.
    public private(set) var toneCurves: [ToneCurve.Channel: ToneCurve]
    /// ``CalibrationAxis`` order, −100…100 (docs/ADR-0035).
    public private(set) var calibration: [Double]

    public init(
        exposure: Double = 0, contrast: Double = 0, highlights: Double = 0, shadows: Double = 0,
        wbTemperature: Double = 0, wbTint: Double = 0, vibrance: Double = 0,
        saturation: Double = 0, curves: Double = 0, autoDodgeBurn: Double = 0,
        hsl: [Double] = [], whites: Double = 0, blacks: Double = 0, hslHue: [Double] = [],
        hslLuminance: [Double] = [], tints: [GradeZone: ZoneTint] = [:], gradeBalance: Double = 0,
        gradeBlending: Double = 0, toneCurves: [ToneCurve.Channel: ToneCurve] = [:],
        calibration: [CalibrationAxis: Double] = [:]
    ) {
        self.exposure = Self.clamp(exposure, Key.exposure)
        self.contrast = Self.clamp(contrast, Key.contrast)
        self.highlights = Self.clamp(highlights, Key.highlights)
        self.shadows = Self.clamp(shadows, Key.shadows)
        self.wbTemperature = Self.clamp(wbTemperature, Key.wbTemperature)
        self.wbTint = Self.clamp(wbTint, Key.wbTint)
        self.vibrance = Self.clamp(vibrance, Key.vibrance)
        self.saturation = Self.clamp(saturation, Key.saturation)
        self.curves = Self.clamp(curves, Key.curves)
        self.autoDodgeBurn = Self.clamp(autoDodgeBurn, Key.autoDodgeBurn)
        self.hsl = HueBand.allCases.map { band in
            band.rawValue < hsl.count ? Self.clamp(hsl[band.rawValue], band.key) : 0
        }
        self.whites = Self.clamp(whites, Key.whites)
        self.blacks = Self.clamp(blacks, Key.blacks)
        self.hslHue = HueBand.allCases.map { band in
            band.rawValue < hslHue.count ? Self.clamp(hslHue[band.rawValue], band.hueKey) : 0
        }
        self.hslLuminance = HueBand.allCases.map { band in
            band.rawValue < hslLuminance.count
                ? Self.clamp(hslLuminance[band.rawValue], band.luminanceKey) : 0
        }
        self.tints = GradeZone.allCases.map { zone in
            let tint = tints[zone] ?? ZoneTint()
            return ZoneTint(
                hue: Self.clamp(tint.hue, zone.hueKey),
                saturation: Self.clamp(tint.saturation, zone.saturationKey))
        }
        self.gradeBalance = Self.clamp(gradeBalance, GradeZone.balanceKey)
        self.gradeBlending = Self.clamp(gradeBlending, GradeZone.blendingKey)
        self.toneCurves = toneCurves.filter { !$0.value.isIdentity }
        self.calibration = CalibrationAxis.allCases.map {
            Self.clamp(calibration[$0] ?? 0, $0.key)
        }
    }

    /// Clamps one value to the range RPCore gives this key **in the color
    /// section** — −100…100 for the sixteen bidirectional sliders, 0…100 for
    /// `curves` and `autoDodgeBurn`. The table lives in `RPCore.Slider` because
    /// that is where `EditSection.setSlider` clamps; this just asks it, so the
    /// in-memory value and the value that survives a save can never disagree.
    static func clamp(_ value: Double, _ key: String) -> Double {
        Slider.clamp(value, for: key, in: EditState.SectionKey.color)
    }

    /// One hue band's saturation slider.
    public subscript(band: HueBand) -> Double {
        get { hsl[band.rawValue] }
        set { hsl[band.rawValue] = Self.clamp(newValue, band.key) }
    }

    /// Parameter names inside `EditState.SectionKey.color`.
    public enum Key {
        public static let exposure = "exposure"
        public static let contrast = "contrast"
        public static let highlights = "highlights"
        public static let shadows = "shadows"
        public static let wbTemperature = "wbTemperature"
        public static let wbTint = "wbTint"
        public static let vibrance = "vibrance"
        public static let saturation = "saturation"
        public static let curves = "curves"
        public static let autoDodgeBurn = "autoDodgeBurn"
        public static let whites = "whites"
        public static let blacks = "blacks"

        /// Every **slider** this group owns. The tone curves are not sliders;
        /// their keys are ``RPCore/ToneCurve/Channel``.
        public static let all: [String] =
            [
                exposure, contrast, highlights, shadows, wbTemperature, wbTint, vibrance,
                saturation, curves, autoDodgeBurn,
            ] + HueBand.allCases.map(\.key) + [whites, blacks] + HueBand.allCases.map(\.hueKey)
            + HueBand.allCases.map(\.luminanceKey)
            + GradeZone.allCases.flatMap { [$0.hueKey, $0.saturationKey] } + [GradeZone.balanceKey]
            + CalibrationAxis.allCases.map(\.key)
    }

    public init(_ state: EditState) {
        self.init(state[section: EditState.SectionKey.color])
    }

    public init(_ section: EditSection) {
        self.init(
            exposure: section.slider(Key.exposure),
            contrast: section.slider(Key.contrast),
            highlights: section.slider(Key.highlights),
            shadows: section.slider(Key.shadows),
            wbTemperature: section.slider(Key.wbTemperature),
            wbTint: section.slider(Key.wbTint),
            vibrance: section.slider(Key.vibrance),
            saturation: section.slider(Key.saturation),
            curves: section.slider(Key.curves),
            autoDodgeBurn: section.slider(Key.autoDodgeBurn),
            hsl: HueBand.allCases.map { section.slider($0.key) },
            whites: section.slider(Key.whites),
            blacks: section.slider(Key.blacks),
            hslHue: HueBand.allCases.map { section.slider($0.hueKey) },
            hslLuminance: HueBand.allCases.map { section.slider($0.luminanceKey) },
            tints: Dictionary(
                uniqueKeysWithValues: GradeZone.allCases.map {
                    (
                        $0,
                        ZoneTint(
                            hue: section.slider($0.hueKey),
                            saturation: section.slider($0.saturationKey))
                    )
                }),
            gradeBalance: section.slider(GradeZone.balanceKey),
            gradeBlending: section.slider(GradeZone.blendingKey),
            toneCurves: ToneCurve.Channel.allCases.reduce(into: [:]) {
                $0[$1] = section.toneCurve($1)
            },
            calibration: CalibrationAxis.allCases.reduce(into: [:]) {
                $0[$1] = section.slider($1.key)
            })
        let kelvin = section.slider(EditState.PresetWhiteBalance.kelvin)
        if kelvin > 0 {
            presetWhiteBalance = AsShotWhiteBalance(
                kelvin: kelvin, tint: section.slider(EditState.PresetWhiteBalance.tint))
        }
    }

    /// Writes these values back into an `EditState`'s `color` section.
    public func write(into state: inout EditState) {
        let section = EditState.SectionKey.color
        state.setSlider(Key.exposure, in: section, to: exposure)
        state.setSlider(Key.contrast, in: section, to: contrast)
        state.setSlider(Key.highlights, in: section, to: highlights)
        state.setSlider(Key.shadows, in: section, to: shadows)
        state.setSlider(Key.wbTemperature, in: section, to: wbTemperature)
        state.setSlider(Key.wbTint, in: section, to: wbTint)
        state.setSlider(Key.vibrance, in: section, to: vibrance)
        state.setSlider(Key.saturation, in: section, to: saturation)
        state.setSlider(Key.curves, in: section, to: curves)
        state.setSlider(Key.autoDodgeBurn, in: section, to: autoDodgeBurn)
        for band in HueBand.allCases {
            state.setSlider(band.key, in: section, to: self[band])
            state.setSlider(band.hueKey, in: section, to: hslHue[band.rawValue])
            state.setSlider(band.luminanceKey, in: section, to: hslLuminance[band.rawValue])
        }
        state.setSlider(Key.whites, in: section, to: whites)
        state.setSlider(Key.blacks, in: section, to: blacks)
        for (zone, tint) in zip(GradeZone.allCases, tints) {
            state.setSlider(zone.hueKey, in: section, to: tint.hue)
            state.setSlider(zone.saturationKey, in: section, to: tint.saturation)
        }
        state.setSlider(GradeZone.balanceKey, in: section, to: gradeBalance)
        state.setSlider(GradeZone.blendingKey, in: section, to: gradeBlending)
        for axis in CalibrationAxis.allCases {
            state.setSlider(axis.key, in: section, to: calibration[axis.rawValue])
        }
        var values = state[section: section]
        for channel in ToneCurve.Channel.allCases {
            values.setToneCurve(toneCurves[channel], channel)
        }
        state[section: section] = values
    }

    /// `true` when this group cannot change a single pixel. What
    /// ``RenderGraph`` uses to skip the node entirely.
    public var isIdentity: Bool {
        exposure == 0 && contrast == 0 && highlights == 0 && shadows == 0
            && wbTemperature == 0 && wbTint == 0 && vibrance == 0 && saturation == 0
            && curves == 0 && autoDodgeBurn == 0 && whites == 0 && blacks == 0
            && (hsl + hslHue + hslLuminance).allSatisfy { $0 == 0 }
            // A hue or a balance with no saturation tints nothing.
            && tints.allSatisfy { $0.saturation == 0 } && toneCurves.isEmpty
            && calibration.allSatisfy { $0 == 0 }
    }

    /// Does the composite need the two-scale luminance analysis?
    ///
    /// Only "Auto D&B" does, and it is one of the two one-directional sliders, so
    /// this stays a `> 0` test. Worth a branch: four extra dispatches and the only
    /// allocation in the whole node besides the 4 kB curve LUT.
    public var needsDodgeBurnAnalysis: Bool { autoDodgeBurn > 0 }

    var movesPrimaries: Bool { calibration.prefix(6).contains { $0 != 0 } }

    var mixesBands: Bool { (hsl + hslHue + hslLuminance).contains { $0 != 0 } }

    /// The tone sliders whose effect follows how the picture is lit.
    var needsStatistics: Bool { highlights != 0 || shadows != 0 || whites > 0 || blacks < 0 }

    var movesTones: Bool {
        needsStatistics || whites != 0 || blacks != 0 || contrast != 0 || toneCurves[.rgb] != nil
    }
}
