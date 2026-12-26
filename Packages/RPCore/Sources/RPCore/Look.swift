import Foundation

/// The **look layer** (docs/ADR-0030): a preset's colour sits in its own
/// section, on top of the photo's own colour section, with its own strength.
///
/// `sections["color"]` is what the user corrected on *this* photo — white
/// balance, exposure, and any grading by hand. `sections["look"]` holds the
/// preset's colour values as saved, plus the three keys below. Applying,
/// changing or removing a preset therefore never moves a photo's white balance
/// or exposure.
///
/// Preset files keep their colour under `"color"`, as they always have; only an
/// `EditState` has a look section.
extension EditState {
    /// The colour keys that correct one photo rather than style it. They are
    /// left out when a preset is saved from a photo.
    public static let correctionParameters: Set<String> = [
        "exposure", "wbTemperature", "wbTint",
    ]

    /// The white balance a preset names in its colour section: Kelvin and Lightroom's tint.
    /// Means something on a RAW photo only.
    public enum PresetWhiteBalance {
        public static let kelvin = "presetKelvin"
        public static let tint = "presetTint"
    }

    private enum LookKey {
        static let amount = "amount"
        static let name = "presetName"
        static let id = "presetID"
        /// The photo's own `wbTemperature` and `wbTint` when the preset went on.
        static let fromTemperature = "fromTemperature"
        static let fromTint = "fromTint"
        static let all: Set<String> = [
            amount, name, id, fromTemperature, fromTint, EditSection.TableKey.id, EditSection.TableKey.amount,
        ]
    }

    public var hasLook: Bool { sections[SectionKey.look] != nil }

    /// 0…100. Stored even at 0: "the preset is here, turned all the way down"
    /// is not "no preset". A missing value reads as full strength.
    public var lookAmount: Double {
        get { self[section: SectionKey.look][LookKey.amount]?.numberValue ?? 100 }
        set {
            guard hasLook else { return }
            sections[SectionKey.look]?[LookKey.amount] = .number(Slider.clamp(newValue))
        }
    }

    public var lookName: String? { self[section: SectionKey.look][LookKey.name]?.stringValue }

    public var lookPresetID: PresetID? {
        self[section: SectionKey.look][LookKey.id]?.stringValue.flatMap { PresetID($0) }
    }

    /// Puts `preset`'s colour on this photo, replacing the look it had. A
    /// preset without colour removes the look.
    public mutating func setLook(_ preset: Preset, amount: Double = 100) {
        guard var look = preset.sections[SectionKey.color], !look.isEmpty else {
            sections[SectionKey.look] = nil
            return
        }
        // The same preset again (its strength is being dragged): what was changed on top stays.
        let anchor =
            lookPresetID == preset.id
            ? lookAnchor : (number(SectionKey.color, "wbTemperature"), number(SectionKey.color, "wbTint"))
        look[LookKey.name] = .string(preset.name)
        look[LookKey.id] = .string(preset.id.rawValue)
        sections[SectionKey.look] = look
        lookAmount = amount
        setLookAnchor(anchor)
    }

    /// The photo's own temperature and tint sliders from which a preset's white balance is
    /// reached: a preset that says 4700 K gives 4700 K, and what the user moves after that
    /// is on top of it.
    public var lookAnchor: (temperature: Double, tint: Double) {
        (number(SectionKey.look, LookKey.fromTemperature), number(SectionKey.look, LookKey.fromTint))
    }

    /// What the user moved temperature and tint by since the preset went on.
    public var correctionAfterLook: (temperature: Double, tint: Double) {
        guard hasLook else { return (0, 0) }
        return (
            number(SectionKey.color, "wbTemperature") - lookAnchor.temperature,
            number(SectionKey.color, "wbTint") - lookAnchor.tint
        )
    }

    /// Makes the preset start from the photo's white balance as it is now, `moved` further
    /// on. For white balance given to make photos alike: under a preset that names its own
    /// they must stay alike.
    public mutating func anchorLook(moved: (temperature: Double, tint: Double) = (0, 0)) {
        setLookAnchor((
            number(SectionKey.color, "wbTemperature") - moved.temperature,
            number(SectionKey.color, "wbTint") - moved.tint
        ))
    }

    private mutating func setLookAnchor(_ anchor: (temperature: Double, tint: Double)) {
        // Only a preset that names a white balance starts from one.
        let names = number(SectionKey.look, PresetWhiteBalance.kelvin) > 0
        guard hasLook else { return }
        for (key, value) in [
            (LookKey.fromTemperature, anchor.temperature), (LookKey.fromTint, anchor.tint),
        ] {
            sections[SectionKey.look]?[key] = names && value != 0 ? .number(value) : nil
        }
    }

    private func number(_ name: String, _ key: String) -> Double { self[section: name].slider(key) }

    public mutating func removeLook() { sections[SectionKey.look] = nil }

    /// The look's values at its current strength, without the layer's own keys.
    public var scaledLook: EditSection {
        var scaled = EditSection()
        for (key, value) in self[section: SectionKey.look].values where !LookKey.all.contains(key) {
            if let channel = ToneCurve.Channel(rawValue: key) {
                scaled.setToneCurve(ToneCurve(value)?.scaled(by: lookAmount / 100), channel)
                continue
            }
            guard let number = value.numberValue else { continue }
            let strength = GradeZone.placementKeys.contains(key) ? 1 : lookAmount / 100
            scaled.setSlider(
                key, to: number * strength,
                range: Slider.range(for: key, in: SectionKey.look))
        }
        return scaled
    }

    /// This photo's edits in the shape a preset file has: one colour section,
    /// the look plus the hand grading, without the photo's own correction.
    ///
    /// Exact when only one of the two layers grades the photo. When both do,
    /// their amounts are added, which is close to and not the same as rendering
    /// one after the other.
    public var flattenedForPreset: EditState {
        // A preset is what is seen, so without the groups that are switched off.
        guard hiddenGroups.isEmpty else {
            var seen = visible
            seen.sections[SectionKey.hidden] = nil
            return seen.flattenedForPreset
        }
        var result = self
        // Masks are about the people of one photo, not a look.
        result.sections[SectionKey.localMasks] = nil
        let own = self[section: SectionKey.color]
        let look = scaledLook
        var colour = look
        for channel in ToneCurve.Channel.allCases {
            guard let curve = own.toneCurve(channel) else { continue }
            colour.setToneCurve(
                colour.toneCurve(channel)?.applied(after: curve) ?? curve, channel)
        }
        for zone in GradeZone.allCases { colour.addTint(of: own, zone) }
        let tints = Set(GradeZone.allCases.flatMap { [$0.hueKey, $0.saturationKey] })
        for (key, value) in own.values
        where !Self.correctionParameters.contains(key) && !tints.contains(key) {
            guard let number = value.numberValue else { continue }
            // A place or a size is not added up: the preset's stays if it has one.
            if let amount = GradeZone.effectPlacement.first(where: { $0.key == key })?.amount {
                if look.slider(amount) == 0 {
                    colour.setSlider(
                        key, to: number, range: Slider.range(for: key, in: SectionKey.color))
                }
                continue
            }
            colour.setSlider(
                key, to: colour.slider(key) + number,
                range: Slider.range(for: key, in: SectionKey.color))
        }
        // The table comes after every slider here as it does in the picture.
        if let table = lookTable {
            colour[EditSection.TableKey.id] = .string(table.id)
            colour[EditSection.TableKey.amount] =
                table.strength == 1 ? nil : .number(table.strength * 100)
        }
        result.removeLook()
        result[section: SectionKey.lens] = EditSection()
        result[section: SectionKey.color] = colour
        return result
    }

    /// Drops the hand grading and keeps white balance and exposure.
    public mutating func removeGrading() {
        self[section: SectionKey.color] = EditSection(
            values: self[section: SectionKey.color].values.filter {
                Self.correctionParameters.contains($0.key)
            })
    }

    /// `self` with `other`'s white balance and exposure.
    public func withCorrection(of other: EditState) -> EditState {
        var values = self[section: SectionKey.color].values
        let theirs = other[section: SectionKey.color].values
        for key in Self.correctionParameters { values[key] = theirs[key] }
        var result = self
        result[section: SectionKey.color] = EditSection(values: values)
        result.anchorLook()
        return result
    }
}

extension EditSection {
    /// Adds another section's tint for one zone: two hues mix as colours do on
    /// a wheel, they are not summed as numbers.
    fileprivate mutating func addTint(of other: EditSection, _ zone: GradeZone) {
        let theirs = other.slider(zone.saturationKey)
        guard theirs > 0 else { return }
        let angles = [slider(zone.hueKey), other.slider(zone.hueKey)].map { $0 * .pi / 180 }
        let mine = slider(zone.saturationKey)
        let x = mine * cos(angles[0]) + theirs * cos(angles[1])
        let y = mine * sin(angles[0]) + theirs * sin(angles[1])
        let hue = atan2(y, x) * 180 / .pi
        setSlider(
            zone.hueKey, to: (hue + 360).rounded().truncatingRemainder(dividingBy: 360),
            range: Slider.hueRange)
        setSlider(zone.saturationKey, to: hypot(x, y).rounded())
    }
}
