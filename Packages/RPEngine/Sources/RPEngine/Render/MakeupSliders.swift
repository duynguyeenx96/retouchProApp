import Foundation
import RPCore

/// "Trang điểm": brings out the makeup the model already wears (docs/ADR-0059).
/// Nothing is painted on. 0…100, 0 changes nothing.
public struct MakeupSliders: Sendable, Equatable {
    /// Lip colour, and the depth of the lips.
    public var lips: Double = 0
    /// Blush.
    public var blush: Double = 0
    /// Eye shadow, lashes, liner and brows.
    public var eyes: Double = 0

    public init(lips: Double = 0, blush: Double = 0, eyes: Double = 0) {
        self.lips = Slider.clamp(lips)
        self.blush = Slider.clamp(blush)
        self.eyes = Slider.clamp(eyes)
    }

    /// Parameter names inside `EditState.SectionKey.makeup`.
    public enum Key {
        public static let lips = "lipBoost"
        public static let blush = "blushBoost"
        public static let eyes = "eyeBoost"
        public static let all = [lips, blush, eyes]
    }

    public init(_ state: EditState) {
        let section = state[section: EditState.SectionKey.makeup]
        self.init(
            lips: section.slider(Key.lips), blush: section.slider(Key.blush),
            eyes: section.slider(Key.eyes))
    }

    public func write(into state: inout EditState) {
        let section = EditState.SectionKey.makeup
        state.setSlider(Key.lips, in: section, to: lips)
        state.setSlider(Key.blush, in: section, to: blush)
        state.setSlider(Key.eyes, in: section, to: eyes)
    }

    public var isIdentity: Bool { lips == 0 && blush == 0 && eyes == 0 }
}
