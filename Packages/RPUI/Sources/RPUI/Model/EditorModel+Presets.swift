import Foundation
import RPCore
import RPEngine

/// Where a preset lands (docs/PLAN.md §Phase 3: *"áp cho ảnh chọn / cả project,
/// auto-apply mọi ảnh mới vào project"*).
///
/// The photos the user has selected are ``EditorModel/applyPresetToSelection(_:intensity:)``.
public enum PresetApplyScope: String, CaseIterable, Hashable, Sendable, Identifiable {
    /// The photo on the canvas.
    case activeShot
    /// Every photo in the project, the one on the canvas included.
    case allShots

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .activeShot: "Ảnh này"
        case .allShots: "Cả project"
        }
    }
}

/// One preset selected in the library, waiting on the "Cường độ" slider
/// before it is committed to the open photo — see
/// ``EditorModel/selectPresetForApply(_:)``.
public struct PresetIntensityPreview: Sendable, Equatable {
    public let presetID: PresetID
    /// Which sections applying this preset is allowed to touch —
    /// ``Preset/inferredKind``'s `sectionNames`, fixed for the life of one
    /// preview even if the preset's own tag could theoretically change under
    /// it (it cannot, in practice, but the type does not need to know that).
    let sectionNames: Set<String>
    /// A key the preset does not carry reads as neutral (0) for every key
    /// inside `sectionNames`, not "untouched".
    let preset: Preset
    /// The shot's own state before this preset was selected.
    public let baseline: EditState
    /// The photo ``baseline`` belongs to, and the sections the last blend left
    /// on it. See ``EditorModel/presetApply``.
    var shotID: ShotID?
    var blended: [String: EditSection] = [:]
    /// 0…100, default 100 — the preset at full strength, exactly like
    /// selecting it promises before the slider has been touched.
    public var intensity: Double = 100

    init(_ preset: Preset, baseline: EditState) {
        presetID = preset.id
        sectionNames = preset.inferredKind.sectionNames
        self.preset = preset
        self.baseline = baseline
    }
}

/// Applying presets — the write half of the preset library.
///
/// Kept out of `EditorModel.swift` because it is a self-contained Phase 3
/// feature, and kept *in* `EditorModel` (rather than in the library's own model)
/// because only this type owns the project, the `EditState` and the live
/// preview. The library UI reads the two stores; everything that touches a photo
/// goes through here.
extension EditorModel {

    /// Applies `preset` to the chosen photos.
    ///
    /// **Which sections are touched is the preset kind's business, not the
    /// preset's**: a Look replaces `color` and nothing else even if it happens
    /// to be empty (that is what "Gốc" means), while a template replaces every
    /// section it is allowed to carry. `EditState.perImage` — the face
    /// selection, later the crop — is never touched by either, so applying a
    /// preset cannot silently retarget the sliders onto a different face.
    ///
    /// Returns the number of photos actually written.
    @discardableResult
    public func applyPreset(
        _ preset: Preset,
        replacingSections sectionNames: Set<String>,
        scope: PresetApplyScope = .activeShot
    ) async -> Int {
        switch scope {
        case .activeShot:
            guard activeShot != nil else { return 0 }
            replaceActiveEditState(
                activeEditState.applying(preset, replacingSections: sectionNames))
            await commitEditState()
            return 1

        case .allShots:
            let result = await changeEdits(
                of: project.shots.map(\.id), label: "Áp preset \(preset.name)"
            ) { _, state in
                state.applying(preset, replacingSections: sectionNames)
            }
            lastSettingsMessage = result.failureMessage
            return result.written
        }
    }

    /// Applies `preset` to every selected photo, each blended from its **own**
    /// edits by `intensity`, as one batch action.
    ///
    /// While the preset panel is open, trying another preset or strength starts
    /// again from what each photo was before the panel session, exactly as it
    /// does on the open photo; otherwise 50 % after 100 % would change nothing.
    public func applyPresetToSelection(_ preset: Preset, intensity: Double = 100) async {
        guard !isPastingSettings else { return }
        let selected = pasteTargetIDs
        // The open photo already carries what the panel is previewing.
        let isOnCanvas = presetApply?.presetID == preset.id
        let targets = selected.filter { !(isOnCanvas && $0 == activeShot?.id) }
        guard !targets.isEmpty else { return }

        isPastingSettings = true
        defer { isPastingSettings = false }
        keepTable(of: preset)

        var blend = PresetIntensityPreview(preset, baseline: EditState())
        blend.intensity = Slider.clamp(intensity)
        let settings = blend
        let earlier = presetBatchBaselines
        @Sendable func baseline(_ id: ShotID, _ state: EditState) -> EditState {
            guard let known = earlier[id], known.after == state else { return state }
            return known.before
        }
        var onCanvas: [ShotID: EditChange] = [:]
        if isOnCanvas, let id = activeShot?.id, let before = presetBaseline,
            before != activeEditState
        {
            onCanvas[id] = EditChange(before: before, after: activeEditState)
        }
        let result = await changeEdits(
            of: targets, label: "Áp preset \(preset.name)", also: onCanvas
        ) { id, state in
            Self.blend(settings, onto: baseline(id, state))
        }
        if isOnCanvas {
            for (id, change) in result.changes {
                presetBatchBaselines[id] = EditChange(
                    before: baseline(id, change.before), after: change.after)
            }
        }
        lastSettingsMessage = [
            result.failureMessage,
            "Đã áp \(preset.name) cho \(selected.count - result.failedFileNames.count) ảnh.",
        ].compactMap { $0 }.joined(separator: " ")
    }

    // MARK: - Applying with intensity

    /// The preset the "Cường độ" slider is blending on the open photo.
    ///
    /// `nil` once another photo is open or anything else (a paste, a slider)
    /// has changed the settings: ``PresetIntensityPreview/baseline`` is a whole
    /// photo's edits, so blending from a stale one would write one photo's
    /// retouch, crop and healed spots over another's.
    public var presetApply: PresetIntensityPreview? {
        guard let session = presetSession, session.shotID == activeShot?.id,
            session.blended == activeEditState.sections
        else { return nil }
        return session
    }

    /// The open photo as it was before the preset, with the crop, face and
    /// healed spots it has now: no preset touches those.
    private var presetBaseline: EditState? {
        guard var state = presetApply?.baseline else { return nil }
        state.perImage = activeEditState.perImage
        return state
    }

    /// Picking a preset **applies it** — to the canvas and to disk, one undo
    /// step — at full strength. The "Cường độ" slider below then dials it up
    /// or down (drag previews, release writes, like every slider).
    ///
    /// 2026-09-23 fix: selecting used to be preview-only, written only when
    /// the slider was released, and closing the panel reverted it. So picking
    /// a preset and moving on to the Màu panel to fine-tune threw the preset
    /// away, and that panel never showed its values. Now what you pick is what
    /// the photo has; to get rid of it, Hoàn tác.
    ///
    /// Picking a **second** preset while the panel is still open blends from
    /// the same baseline as the first (the photo as it was before this panel
    /// session), so browsing presets replaces rather than stacks them. Each
    /// pick is its own undo step.
    public func selectPresetForApply(_ preset: Preset) async {
        guard activeShot != nil else { return }
        beginPresetBlend(preset)
        await commitEditState()
    }

    /// The open photo as `preset` would leave it, small and in colour only: what
    /// the Navigator shows while the pointer is over a preset.
    func previewRequest(trying preset: Preset) -> PreviewRequest? {
        guard let shot = activeShot else { return nil }
        let baseline = presetBaseline ?? activeEditState
        let state = Self.blend(PresetIntensityPreview(preset, baseline: baseline), onto: baseline)
        return PreviewRequest(
            originalURL: thumbnailURL(for: shot), editState: Self.colourOnly(state) ?? EditState(),
            maxPixelSize: 512)
    }

    /// Opens a blending session for `preset` at full strength on the canvas
    /// without writing — for the "Cường độ" slider when it is touched after
    /// the session was ended (e.g. by an undo); its release writes.
    public func beginPresetBlend(_ preset: Preset) {
        guard activeShot != nil else { return }
        keepTable(of: preset)
        blendPreset(PresetIntensityPreview(preset, baseline: presetBaseline ?? activeEditState))
    }

    /// The look's strength from the "Màu" panel, without a preset session.
    /// Memory and GPU preview only; ``commitEditState()`` writes.
    /// A project opens on another machine too, so it keeps the LUTs it uses.
    private func keepTable(of preset: Preset) {
        guard let id = preset.sections[EditState.SectionKey.color]?.colorTableID else { return }
        do {
            try ColorTables.copy(id, to: store.colorTablesURL)
        } catch {
            lastSettingsMessage =
                "Không chép được bảng màu của \(preset.name) vào dự án: \(error.localizedDescription)"
        }
    }

    public func setLookAmount(_ value: Double) {
        guard activeEditState.hasLook else { return }
        var state = activeEditState
        state.lookAmount = value
        replaceActiveEditState(state)
    }

    /// Takes the preset's colour off the open photo and keeps the photo's own.
    public func removeLook() async {
        guard activeEditState.hasLook else { return }
        var state = activeEditState
        state.removeLook()
        replaceActiveEditState(state)
        await commitEditState()
    }

    /// Moves the intensity slider — memory and GPU preview only.
    public func setPresetApplyIntensity(_ value: Double) {
        guard var session = presetApply, let baseline = presetBaseline else { return }
        session = PresetIntensityPreview(session.preset, baseline: baseline)
        session.intensity = Slider.clamp(value)
        blendPreset(session)
    }

    /// Slider released: writes the current blend. The session stays open so
    /// the slider can be dragged again from the same baseline.
    public func commitPresetApply() async {
        guard presetApply != nil else { return }
        await commitEditState()
    }

    /// The preset panel went away. Whatever was picked is already applied
    /// and saved, so nothing is reverted; only the blending session ends
    /// (a drag still in flight is written first).
    public func endPresetApply() async {
        presetBatchBaselines = [:]
        guard presetSession != nil else { return }
        presetSession = nil
        await commitEditState()
    }

    /// Blends every key of every section the preset scopes, from the
    /// baseline toward whatever the preset holds there (0 — neutral — for a
    /// key the preset does not set), by `intensity / 100`. Whole-section
    /// replace, the way ``EditState/applying(_:replacingSections:)`` itself
    /// works, is what makes "Gốc" reset colour to neutral even though its own
    /// `sections` dictionary is empty — see ``Preset/inferredKind``.
    private func blendPreset(_ preview: PresetIntensityPreview) {
        let state = Self.blend(preview, onto: preview.baseline)
        var session = preview
        session.shotID = activeShot?.id
        session.blended = state.sections
        presetSession = session
        replaceActiveEditState(state)
    }

    nonisolated private static func blend(
        _ preview: PresetIntensityPreview, onto baseline: EditState
    ) -> EditState {
        var state = baseline
        let t = preview.intensity / 100
        for sectionName in preview.sectionNames {
            var section = state[section: sectionName]
            if sectionName == EditState.SectionKey.color {
                // The look layer carries its own strength; the photo's
                // correction underneath stays (docs/ADR-0030).
                state.setLook(preview.preset, amount: preview.intensity)
                guard !state.hasLook else { continue }
            }
            let presetSection = preview.preset.sections[sectionName] ?? EditSection()
            for key in allSliderKeys(inSection: sectionName)
            where !(sectionName == EditState.SectionKey.color
                && EditState.correctionParameters.contains(key))
            {
                let target = presetSection.slider(key)
                let start = section.slider(key)
                guard start != target else { continue }
                // A hue has no half-way to "none"; its saturation fades instead.
                if GradeZone.placementKeys.contains(key), t < 1 { continue }
                section.setSlider(
                    key, to: start + (target - start) * t,
                    range: Slider.range(for: key, in: sectionName))
            }
            if sectionName == EditState.SectionKey.color {
                for channel in ToneCurve.Channel.allCases {
                    section.setToneCurve(section.toneCurve(channel)?.scaled(by: 1 - t), channel)
                }
            }
            state[section: sectionName] = section
        }
        return state.showingGroups(changedSince: baseline)
    }

    /// Every slider parameter a section can hold — RPEngine's own key list for
    /// "Color", RPUI's panel layout (unioned across the several panels that
    /// can share one storage section, e.g. "Mắt" + "Răng" both write
    /// `eyesTeeth`) for the other five. Needed only so a preset that sets a
    /// handful of keys still resets the rest of its section to neutral rather
    /// than leaving them at whatever the photo already had.
    nonisolated private static func allSliderKeys(inSection sectionName: String) -> Set<String> {
        guard sectionName != EditState.SectionKey.color else { return Set(ColorSliders.Key.section) }
        return Set(
            SliderPanelLayout.sections
                .filter { $0.storageKey == sectionName }
                .flatMap { $0.parameters.map(\.key) })
    }
}
