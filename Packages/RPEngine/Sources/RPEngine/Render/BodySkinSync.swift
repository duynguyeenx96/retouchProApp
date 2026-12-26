import Foundation
import RPCore

/// Whether the "Da" sliders reach the skin of the whole body or stay on the face
/// (docs/ADR-0021, docs/ADR-0068). It changes where the skin node may work, not how much
/// it does, so it is a switch, and a setting of the photo that presets carry.
///
/// **On unless the photo says otherwise.** It was off until 2026-12-26, behind a panel, and
/// "Hiện vùng da" showed a red face over a bare neck. What is stored is the exception,
/// `sections["mask"]["faceSkinOnly"]`, so that an untouched document stays empty.
/// `bodySkinSync`, which older documents have for "on", is no longer read.
public struct BodySkinSync: Sendable, Equatable, Hashable {
    /// The `EditState` namespace this lives in — shared with ``BackgroundLock``.
    public static let section = EditState.SectionKey.mask
    /// `true` there keeps the sliders on the face.
    public static let faceOnlyKey = "faceSkinOnly"

    /// `true` when the "Da" sliders reach body skin.
    public var isOn: Bool

    public init(isOn: Bool = true) {
        self.isOn = isOn
    }

    public init(_ state: EditState) {
        self.isOn = state[section: Self.section][Self.faceOnlyKey]?.boolValue != true
    }

    public func write(into state: inout EditState) {
        var values = state[section: Self.section]
        values[Self.faceOnlyKey] = isOn ? nil : .bool(true)
        state[section: Self.section] = values
    }

    /// What this document contributes to ``RenderRequest/bodySkinMask``. `nil` in means
    /// "not computed", never "found nothing": that is a coverage of about 0, which
    /// ``SkinRenderNode/detectionNotice(for:)`` tells the user.
    public static func mask(for editState: EditState, bodySkinMask: RenderMask?) -> RenderMask? {
        guard RPEngineFeatureFlags.bodySkinSync else { return nil }
        guard BodySkinSync(editState).isOn else { return nil }
        return bodySkinMask
    }

    /// Whether an export of this document needs to know where skin and clothes are.
    public static func isNeeded(for editState: EditState, strokes: [ManualMaskStroke]) -> Bool {
        RPEngineFeatureFlags.bodySkinSync
            && (!SkinSliders(editState).isIdentity || strokes.contains { $0.target.retouches })
    }
}
