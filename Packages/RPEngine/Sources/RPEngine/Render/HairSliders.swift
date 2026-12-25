import Foundation
import RPCore

/// "Tóc" (docs/ADR-0061). 0…100, 0 changes nothing.
public struct HairSliders: Sendable, Equatable {
    /// More contrast between strands, and a lift of those that already shine.
    public var gloss: Double = 0
    public var lighten: Double = 0
    public var darken: Double = 0

    public init(gloss: Double = 0, lighten: Double = 0, darken: Double = 0) {
        self.gloss = Slider.clamp(gloss)
        self.lighten = Slider.clamp(lighten)
        self.darken = Slider.clamp(darken)
    }

    /// Parameter names inside `EditState.SectionKey.hair`.
    public enum Key {
        public static let gloss = "gloss"
        public static let lighten = "lighten"
        public static let darken = "darken"
        public static let all = [gloss, lighten, darken]
    }

    public init(_ state: EditState) {
        let section = state[section: EditState.SectionKey.hair]
        self.init(
            gloss: section.slider(Key.gloss), lighten: section.slider(Key.lighten),
            darken: section.slider(Key.darken))
    }

    public func write(into state: inout EditState) {
        let section = EditState.SectionKey.hair
        state.setSlider(Key.gloss, in: section, to: gloss)
        state.setSlider(Key.lighten, in: section, to: lighten)
        state.setSlider(Key.darken, in: section, to: darken)
    }

    public var isIdentity: Bool { gloss == 0 && lighten == 0 && darken == 0 }

    /// Of the light in the hair, at 100.
    static let lightenExponent = 0.72
    static let darkenExponent = 1.35

    /// Halfway in the slider is halfway in the logarithm. The two cancel out.
    var lightnessExponent: Double {
        pow(Self.lightenExponent, lighten / 100) * pow(Self.darkenExponent, darken / 100)
    }
}
