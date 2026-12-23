import Foundation

/// Groups the user switched off with the eye in the panel's header: their values
/// stay in the document and are left out of the picture (docs/ADR-0046).
///
/// Each entry lists what it hides, so everything that renders can leave it out
/// without knowing the panels: a section (`"lens"`), one of its parameters
/// (`"eyesTeeth.teethWhiten"`), a value of this photo alone
/// (`"perImage.blemishAuto"`) or ``skinPaint``.
extension EditState {
    /// The strokes of "Cọ da", which live outside this document.
    public static let skinPaint = "strokes.skinPaint"
    private static let photoOnly = "perImage."

    public var hiddenGroups: [String: [String]] {
        self[section: SectionKey.hidden].values.compactMapValues { value in
            guard case .array(let items) = value else { return nil }
            return items.compactMap(\.stringValue)
        }
    }

    public func isHidden(_ group: String) -> Bool { hiddenGroups[group] != nil }

    /// `true` when a switched-off group hides exactly `content`.
    public func hides(_ content: String) -> Bool {
        hiddenGroups.values.contains { $0.contains(content) }
    }

    public mutating func hide(_ group: String, _ contents: [String]) {
        self[section: SectionKey.hidden][group] = .array(contents.map(JSONValue.string))
    }

    public mutating func show(_ group: String) {
        guard isHidden(group) else { return }
        self[section: SectionKey.hidden][group] = nil
    }

    /// Switches on every group that hides `parameter`: touching a slider means
    /// wanting to see it.
    public mutating func showGroup(hiding parameter: String, in section: String) {
        showGroups { $0 == section || $0 == "\(section).\(parameter)" }
    }

    public mutating func showGroups(where hides: (String) -> Bool) {
        for (group, contents) in hiddenGroups where contents.contains(where: hides) { show(group) }
    }

    /// Switches on every group that was off in `old` too and whose values are
    /// not what they were.
    public func showingGroups(changedSince old: EditState) -> EditState {
        let before = old.hiddenGroups
        guard !before.isEmpty else { return self }
        var result = self
        for (group, contents) in hiddenGroups
        where before[group] != nil && contents.contains(where: { value($0) != old.value($0) }) {
            result.show(group)
        }
        return result
    }

    /// A paste says which groups are off, but not about what only this photo has.
    public func keepingPhotoOnlyHiddenGroups(of old: EditState) -> EditState {
        func isPhotoOnly(_ contents: [String]) -> Bool {
            contents.allSatisfy { $0.hasPrefix(Self.photoOnly) }
        }
        var result = self
        for (group, contents) in hiddenGroups where isPhotoOnly(contents) { result.show(group) }
        for (group, contents) in old.hiddenGroups where isPhotoOnly(contents) {
            result.hide(group, contents)
        }
        return result
    }

    /// What there is to see: without the values of the groups that are off. The
    /// list of those stays, for the strokes.
    public var visible: EditState {
        var result = self
        for content in hiddenGroups.values.joined() {
            guard content != Self.skinPaint else { continue }
            guard let dot = content.firstIndex(of: ".") else {
                result.sections[content] = nil
                continue
            }
            let name = String(content[content.index(after: dot)...])
            if content.hasPrefix(Self.photoOnly) {
                result.perImage[name] = nil
            } else {
                result[section: String(content[..<dot])][name] = nil
            }
        }
        return result
    }

    private func value(_ content: String) -> [String: JSONValue] {
        guard let dot = content.firstIndex(of: ".") else { return self[section: content].values }
        let name = String(content[content.index(after: dot)...])
        let found =
            content.hasPrefix(Self.photoOnly)
            ? perImage[name] : self[section: String(content[..<dot])][name]
        return found.map { [name: $0] } ?? [:]
    }
}

extension EditState.SectionKey {
    /// Which groups are switched off. Not in ``all``: it is no panel of sliders.
    public static let hidden = "hidden"
}
