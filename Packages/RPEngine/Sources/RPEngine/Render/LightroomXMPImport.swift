import Foundation
import RPCore

/// The subset of a Lightroom / Camera Raw `.xmp` sidecar's `crs:` develop
/// settings this app knows how to read.
///
/// Only fields that have a real counterpart in ``ColorSliders`` are parsed:
/// the tone sliders, white balance, Vibrance/Saturation, the three HSL sliders
/// of each band, colour grading and the point curves (docs/ADR-0032).
/// Camera calibration and the parametric curve too (docs/ADR-0035), and what the values
/// do is measured on Camera Raw (docs/ADR-0062).
/// Everything else a Lightroom sidecar can carry — vignette, sharpening,
/// noise reduction, crop, lens corrections, masks — has nothing to land on
/// here, so it is left unparsed rather than approximated onto something it
/// does not mean.
public struct LightroomXMPSettings: Sendable, Equatable {
    public var exposure2012: Double?
    public var contrast2012: Double?
    public var highlights2012: Double?
    public var shadows2012: Double?
    /// Absolute Kelvin, the form a raw sidecar carries. `nil` when the file
    /// only has ``incrementalTemperature`` instead (a non-raw source).
    public var temperatureKelvin: Double?
    /// The non-raw, already-relative form of the same axis, roughly −100…100.
    public var incrementalTemperature: Double?
    /// Raw sidecar's green/magenta axis, roughly −150…150.
    public var tint: Double?
    /// The non-raw, already-relative form, roughly −100…100.
    public var incrementalTint: Double?
    public var vibrance: Double?
    public var saturation: Double?
    /// Keyed by the lowercase `HueBand` case name (`"red"`, `"orange"`, …).
    public var saturationAdjustment: [String: Double] = [:]
    public var hueAdjustment: [String: Double] = [:]
    public var luminanceAdjustment: [String: Double] = [:]
    public var whites2012: Double?
    public var blacks2012: Double?
    /// Hue in degrees and saturation 0…100. Lightroom still writes shadows and
    /// highlights under their old "SplitToning" names.
    public var tintHue: [GradeZone: Double] = [:]
    public var tintSaturation: [GradeZone: Double] = [:]
    public var gradeBalance: Double?
    public var gradeBlending: Double?
    /// "As Shot", "Custom", "Daylight"…
    public var whiteBalance: String?
    /// `ToneCurvePV2012` and its Red / Green / Blue.
    public var toneCurves: [ToneCurve.Channel: ToneCurve] = [:]
    public var calibration: [CalibrationAxis: Double] = [:]
    /// Runs before ``toneCurves``.
    var parametric = ParametricCurve()
    /// ``EffectSliders/Key`` → value (docs/ADR-0036).
    var effects: [String: Double] = [:]
    struct Vignette: Sendable, Equatable {
        var amount = 0.0
        var midpoint = 50.0
    }
    /// The lens-correction one and the post-crop one.
    var vignettes = [Vignette(), Vignette()]

    public init(
        exposure2012: Double? = nil, contrast2012: Double? = nil, highlights2012: Double? = nil,
        shadows2012: Double? = nil, temperatureKelvin: Double? = nil,
        incrementalTemperature: Double? = nil, tint: Double? = nil, incrementalTint: Double? = nil,
        vibrance: Double? = nil, saturation: Double? = nil,
        saturationAdjustment: [String: Double] = [:]
    ) {
        self.exposure2012 = exposure2012
        self.contrast2012 = contrast2012
        self.highlights2012 = highlights2012
        self.shadows2012 = shadows2012
        self.temperatureKelvin = temperatureKelvin
        self.incrementalTemperature = incrementalTemperature
        self.tint = tint
        self.incrementalTint = incrementalTint
        self.vibrance = vibrance
        self.saturation = saturation
        self.saturationAdjustment = saturationAdjustment
    }

    public var isEmpty: Bool {
        exposure2012 == nil && contrast2012 == nil && highlights2012 == nil && shadows2012 == nil
            && temperatureKelvin == nil && incrementalTemperature == nil && tint == nil
            && incrementalTint == nil && vibrance == nil && saturation == nil
            && saturationAdjustment.isEmpty && hueAdjustment.isEmpty
            && luminanceAdjustment.isEmpty && whites2012 == nil && blacks2012 == nil
            && tintSaturation.isEmpty && toneCurves.isEmpty
            && calibration.isEmpty && parametric.isIdentity && effects.isEmpty
            && vignettes.allSatisfy { $0.amount == 0 }
    }
}

public enum LightroomXMPError: Error, Equatable {
    /// `XMLParser` itself failed — not XML at all, or truncated.
    case invalidXML
    /// Parsed fine but carried none of the fields above — not a Lightroom
    /// develop-settings sidecar, or one with nothing this app can use.
    case noDevelopSettings
}

extension LightroomXMPSettings {
    /// Parses a Lightroom / Camera Raw `.xmp` sidecar's `rdf:Description`.
    ///
    /// Handles both forms real exporters write: fields as attributes on
    /// `rdf:Description` (the common case) and fields as their own child
    /// elements with the value as text content (some tools' output, and how a
    /// hand-edited sidecar might look). Attribute values win if a field
    /// somehow appears both ways.
    public static func parse(_ data: Data) throws -> LightroomXMPSettings {
        let xmlParser = XMLParser(data: data)
        let delegate = ParserDelegate()
        xmlParser.delegate = delegate
        guard xmlParser.parse() else { throw LightroomXMPError.invalidXML }
        guard !delegate.settings.isEmpty else { throw LightroomXMPError.noDevelopSettings }
        return delegate.settings
    }

    /// `Data(contentsOf: url)` + ``parse(_:)``, for a caller that only has the
    /// file's location.
    ///
    /// Brackets the read in `startAccessingSecurityScopedResource()` — the
    /// same rule `RPImport.ShotIngestor` follows for every URL a `.fileImporter`
    /// hands back. Without it, a `.xmp` outside the sandbox container reads as
    /// a permission failure that looked, from the outside, exactly like a bad
    /// file: a user reported a preset that opens fine in Lightroom itself
    /// rejected here as "not a valid .xmp" (2026-09-22), and the sidecar
    /// parsed perfectly once read directly — the read never got that far in
    /// the app because nothing had asked for access to it yet.
    public static func parse(contentsOf url: URL) throws -> LightroomXMPSettings {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try parse(try Data(contentsOf: url))
    }

    fileprivate final class ParserDelegate: NSObject, XMLParserDelegate {
        private(set) var settings = LightroomXMPSettings()
        private var currentText = ""
        /// Open elements whose contents are about something else: the profile
        /// inside `crs:Look`, and masks.
        private var skipped = 0
        private var curve: (channel: ToneCurve.Channel, points: [ToneCurve.Point])?

        private static func isSkipped(_ name: String) -> Bool {
            name == "Look" || name.hasSuffix("Corrections")
        }

        private static let curveNames: [String: ToneCurve.Channel] = [
            "ToneCurvePV2012": .rgb, "ToneCurvePV2012Red": .red,
            "ToneCurvePV2012Green": .green, "ToneCurvePV2012Blue": .blue,
        ]

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String]
        ) {
            currentText = ""
            let name = Self.localName(of: elementName)
            if Self.isSkipped(name) { skipped += 1 }
            guard skipped == 0 else { return }
            if let channel = Self.curveNames[name] { curve = (channel, []) }
            guard name == "Description" else { return }
            for (attribute, value) in attributeDict {
                apply(localName: Self.localName(of: attribute), rawValue: value)
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            currentText += string
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let localName = Self.localName(of: elementName)
            defer { currentText = "" }
            if Self.isSkipped(localName) { skipped -= 1 }
            guard skipped == 0, localName != "Description" else { return }
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = curve {
                if localName == "li" {
                    // "59, 68"
                    let numbers = text.split(separator: ",").compactMap {
                        Double($0.trimmingCharacters(in: .whitespaces))
                    }
                    if numbers.count == 2 {
                        curve?.points.append(ToneCurve.Point(numbers[0], numbers[1]))
                    }
                } else if Self.curveNames[localName] == open.channel {
                    if open.points.count >= 2 {
                        settings.toneCurves[open.channel] = ToneCurve(open.points)
                    }
                    curve = nil
                }
                return
            }
            apply(localName: localName, rawValue: text)
        }

        /// Strips a namespace prefix (`"crs:Temperature"` → `"Temperature"`);
        /// matching on the local name alone tolerates whatever prefix the
        /// sidecar declared for the `camera-raw-settings` namespace.
        private static func localName(of qualifiedName: String) -> String {
            guard let colon = qualifiedName.lastIndex(of: ":") else { return qualifiedName }
            return String(qualifiedName[qualifiedName.index(after: colon)...])
        }

        private func apply(localName: String, rawValue: String) {
            if localName == "WhiteBalance" { settings.whiteBalance = rawValue }
            guard !rawValue.isEmpty, let number = Double(rawValue) else { return }
            switch localName {
            case "Exposure2012": settings.exposure2012 = settings.exposure2012 ?? number
            case "Contrast2012": settings.contrast2012 = settings.contrast2012 ?? number
            case "Highlights2012": settings.highlights2012 = settings.highlights2012 ?? number
            case "Shadows2012": settings.shadows2012 = settings.shadows2012 ?? number
            case "Temperature": settings.temperatureKelvin = settings.temperatureKelvin ?? number
            case "IncrementalTemperature":
                settings.incrementalTemperature = settings.incrementalTemperature ?? number
            case "Tint": settings.tint = settings.tint ?? number
            case "IncrementalTint": settings.incrementalTint = settings.incrementalTint ?? number
            case "Vibrance": settings.vibrance = settings.vibrance ?? number
            case "Saturation": settings.saturation = settings.saturation ?? number
            case "Whites2012": settings.whites2012 = settings.whites2012 ?? number
            case "Blacks2012": settings.blacks2012 = settings.blacks2012 ?? number
            case "SplitToningShadowHue": settings.tintHue[.shadows] = number
            case "SplitToningShadowSaturation": settings.tintSaturation[.shadows] = number
            case "SplitToningHighlightHue": settings.tintHue[.highlights] = number
            case "SplitToningHighlightSaturation": settings.tintSaturation[.highlights] = number
            case "SplitToningBalance": settings.gradeBalance = number
            case "ColorGradeBlending": settings.gradeBlending = number
            case "ColorGradeMidtoneHue": settings.tintHue[.midtones] = number
            case "ColorGradeMidtoneSat": settings.tintSaturation[.midtones] = number
            case "ColorGradeGlobalHue": settings.tintHue[.global] = number
            case "ColorGradeGlobalSat": settings.tintSaturation[.global] = number
            // Not the colour one: 25 there is only Lightroom's default for RAW, and
            // the system's RAW development has already done its own.
            case "LuminanceSmoothing": settings.effects[EffectSliders.Key.noise] = number
            case "Texture": settings.effects[EffectSliders.Key.texture] = number
            case "Clarity2012": settings.effects[EffectSliders.Key.clarity] = number
            case "Dehaze": settings.effects[EffectSliders.Key.dehaze] = number
            case "GrainAmount": settings.effects[EffectSliders.Key.grain] = number
            // 0…100 there, −100…100 here.
            case "GrainSize": settings.effects[EffectSliders.Key.grainSize] = number * 2 - 100
            case "VignetteAmount": settings.vignettes[0].amount = number
            case "VignetteMidpoint": settings.vignettes[0].midpoint = number
            case "PostCropVignetteAmount": settings.vignettes[1].amount = number
            case "PostCropVignetteMidpoint": settings.vignettes[1].midpoint = number
            case "ParametricShadows": settings.parametric.shadows = number
            case "ParametricDarks": settings.parametric.darks = number
            case "ParametricLights": settings.parametric.lights = number
            case "ParametricHighlights": settings.parametric.highlights = number
            case "ParametricShadowSplit": settings.parametric.shadowSplit = number
            case "ParametricMidtoneSplit": settings.parametric.midtoneSplit = number
            case "ParametricHighlightSplit": settings.parametric.highlightSplit = number
            default:
                if let axis = CalibrationAxis.allCases.first(where: { $0.lightroomName == localName }) {
                    settings.calibration[axis] = number
                } else {
                    applyBand(localName, number)
                }
            }
        }

        /// "HueAdjustmentRed" and its 23 siblings.
        private func applyBand(_ name: String, _ number: Double) {
            for (prefix, table) in [
                ("SaturationAdjustment", \LightroomXMPSettings.saturationAdjustment),
                ("HueAdjustment", \.hueAdjustment), ("LuminanceAdjustment", \.luminanceAdjustment),
            ] where name.hasPrefix(prefix) {
                let band = name.dropFirst(prefix.count).lowercased()
                guard HueBand.allCases.contains(where: { String(describing: $0) == band }) else {
                    continue
                }
                settings[keyPath: table][band] = number
            }
        }
    }
}

extension LightroomXMPSettings {
    /// Maps this sidecar onto ``ColorSliders``' keys, **at full strength** —
    /// what a 100 % "Cường độ" (intensity) means when the file is imported.
    /// Only keys this sidecar actually declared are present; a caller blends
    /// each one in from the shot's current value, and leaves every key that is
    /// absent here untouched at any intensity.
    ///
    /// White balance comes over the way the file says it: how far to move
    /// (`IncrementalTemperature` / `IncrementalTint`), or the temperature a RAW photo ends
    /// up at (docs/ADR-0062). "As Shot" and "Auto" leave the photo's own.
    public func colorSliderOverrides() -> [String: Double] {
        var overrides: [String: Double] = [:]
        let range = Slider.signedRange

        if let exposure2012 {
            // ColorSliders.exposure is ±100 for ±5 EV.
            overrides[ColorSliders.Key.exposure] = Slider.clamp(exposure2012 / 5 * 100, to: range)
        }
        if let contrast2012 {
            overrides[ColorSliders.Key.contrast] = Slider.clamp(contrast2012, to: range)
        }
        if let highlights2012 {
            overrides[ColorSliders.Key.highlights] = Slider.clamp(highlights2012, to: range)
        }
        if let shadows2012 {
            overrides[ColorSliders.Key.shadows] = Slider.clamp(shadows2012, to: range)
        }
        if let incrementalTemperature {
            overrides[ColorSliders.Key.wbTemperature] = Slider.clamp(incrementalTemperature, to: range)
        }
        if let incrementalTint {
            overrides[ColorSliders.Key.wbTint] = Slider.clamp(incrementalTint, to: range)
        }
        if let whites2012 { overrides[ColorSliders.Key.whites] = Slider.clamp(whites2012, to: range) }
        if let blacks2012 { overrides[ColorSliders.Key.blacks] = Slider.clamp(blacks2012, to: range) }
        for (zone, saturation) in tintSaturation where saturation > 0 {
            overrides[zone.saturationKey] = Slider.clamp(saturation)
            overrides[zone.hueKey] = Slider.clamp(tintHue[zone] ?? 0, to: Slider.hueRange)
            overrides[GradeZone.balanceKey] = Slider.clamp(gradeBalance ?? 0, to: range)
            overrides[GradeZone.blendingKey] = (gradeBlending ?? 50) - 50
        }
        if let temperatureKelvin, whiteBalance != "As Shot", whiteBalance != "Auto" {
            overrides[EditState.PresetWhiteBalance.kelvin] = min(max(temperatureKelvin, 2000), 50000)
            overrides[EditState.PresetWhiteBalance.tint] = min(max(tint ?? 0, -150), 150)
        }
        if let vibrance {
            overrides[ColorSliders.Key.vibrance] = Slider.clamp(vibrance, to: range)
        }
        if let saturation {
            overrides[ColorSliders.Key.saturation] = Slider.clamp(saturation, to: range)
        }
        for band in HueBand.allCases {
            let name = String(describing: band)
            for (key, table) in [
                (band.key, saturationAdjustment), (band.hueKey, hueAdjustment),
                (band.luminanceKey, luminanceAdjustment),
            ] {
                guard let value = table[name] else { continue }
                overrides[key] = Slider.clamp(value, to: range)
            }
        }
        for (key, value) in effects {
            // A size with no grain is Lightroom's leftover.
            if key == EffectSliders.Key.grainSize, effects[EffectSliders.Key.grain, default: 0] <= 0 {
                continue
            }
            overrides[key] = Slider.clamp(value, for: key, in: EditState.SectionKey.color)
        }
        // The one of the lens corrections is gentler and stays nearer the corners.
        let lens = vignettes[0].amount / 100
        let ofLens = (1 - exp2(-0.805 * abs(lens))) * 100 * (lens < 0 ? -1 : 1)
        let vignette = (ofLens + vignettes[1].amount).rounded()
        if vignette != 0 {
            let reach =
                abs(ofLens) > abs(vignettes[1].amount)
                ? 17 + 0.93 * vignettes[0].midpoint : (vignettes[1].midpoint - 50) * 2
            overrides[EffectSliders.Key.vignette] = Slider.clamp(vignette, to: range)
            overrides[EffectSliders.Key.vignetteReach] = Slider.clamp(reach.rounded(), to: range)
        }
        // Camera Raw no longer does anything with the shadow tint.
        for (axis, value) in calibration where axis != .shadowTint { overrides[axis.key] = Slider.clamp(value, to: range) }
        return overrides
    }

    /// The colour section of the preset this file becomes: the sliders above
    /// plus the point curves.
    public func colorSection() -> EditSection {
        var section = EditSection(
            sliders: colorSliderOverrides(), in: EditState.SectionKey.color)
        for (channel, curve) in toneCurves { section.setToneCurve(curve, channel) }
        if !parametric.isIdentity {
            let regions = parametric.toneCurve
            section.setToneCurve(
                toneCurves[.rgb]?.applied(after: regions) ?? regions, .rgb)
        }
        return section
    }
}
