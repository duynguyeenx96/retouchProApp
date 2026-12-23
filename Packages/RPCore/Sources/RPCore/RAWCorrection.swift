import Foundation

/// Which way a photo's own exposure and white balance are applied to a RAW file
/// (docs/ADR-0033).
extension EditState {
    private static let rawDevelopKey = "rawDevelop"

    /// `true`: ``correctionParameters`` go into the RAW development. `false`: they
    /// are multiplied onto the developed picture, as every edit before
    /// 2026-12-23 was — those photos must keep the colours they were given.
    public var correctsInRAW: Bool {
        get { perImage[Self.rawDevelopKey]?.boolValue == true }
        set { perImage[Self.rawDevelopKey] = newValue ? .bool(true) : nil }
    }

    /// Exposure, temperature or tint of the photo's own is off zero.
    public var hasCorrection: Bool {
        let color = self[section: SectionKey.color]
        return Self.correctionParameters.contains { color.slider($0) != 0 }
    }

    /// This state after an edit to a RAW photo that held `previous`: a
    /// correction that starts from nothing is made in the RAW, one that was
    /// already there stays the way it was made.
    ///
    /// - Parameter replacing: the values were set as a whole (auto, match,
    ///   paste) rather than adjusted, so an old photo moves to the RAW too.
    public func markingRAWCorrection(after previous: EditState, replacing: Bool = false) -> EditState {
        var state = self
        let before = previous[section: SectionKey.color]
        let now = self[section: SectionKey.color]
        let changed = Self.correctionParameters.contains { before.slider($0) != now.slider($0) }
        state.correctsInRAW =
            hasCorrection
            && (previous.correctsInRAW || (changed && (replacing || !previous.hasCorrection)))
        return state
    }
}
