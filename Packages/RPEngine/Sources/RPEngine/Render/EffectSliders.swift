import Foundation
import RPCore

/// Texture, Clarity, Dehaze, vignette and grain (docs/ADR-0036). They live in the
/// colour section, so a preset carries them.
public struct EffectSliders: Sendable, Equatable {
    public enum Key {
        /// Brightness noise and colour noise (docs/ADR-0037).
        public static let noise = "noise"
        public static let noiseColour = "noiseColour"
        public static let texture = "texture"
        public static let clarity = "clarity"
        public static let dehaze = "dehaze"
        public static let vignette = "vignette"
        /// Lightroom's "Midpoint", 0 = its default 50.
        public static let vignetteReach = "vignetteReach"
        public static let grain = "grain"
        /// 0 = the middle size.
        public static let grainSize = "grainSize"

        public static let all = [
            noise, noiseColour, texture, clarity, dehaze, vignette, vignetteReach, grain,
            grainSize,
        ]
    }

    public var noise = 0.0
    public var noiseColour = 0.0
    public var texture = 0.0
    public var clarity = 0.0
    public var dehaze = 0.0
    public var vignette = 0.0
    public var vignetteReach = 0.0
    public var grain = 0.0
    public var grainSize = 0.0

    public init() {}

    public init(_ section: EditSection) {
        func read(_ key: String) -> Double {
            Slider.clamp(section.slider(key), for: key, in: EditState.SectionKey.color)
        }
        noise = read(Key.noise)
        noiseColour = read(Key.noiseColour)
        texture = read(Key.texture)
        clarity = read(Key.clarity)
        dehaze = read(Key.dehaze)
        vignette = read(Key.vignette)
        vignetteReach = read(Key.vignetteReach)
        grain = read(Key.grain)
        grainSize = read(Key.grainSize)
    }

    /// The photo's own values plus its preset's: one pass, not one per layer.
    public init(_ state: EditState) {
        let own = EffectSliders(state[section: EditState.SectionKey.color])
        let look = EffectSliders(state.scaledLook)
        func sum(_ value: KeyPath<EffectSliders, Double>) -> Double {
            min(max(own[keyPath: value] + look[keyPath: value], -100), 100)
        }
        noise = sum(\.noise)
        noiseColour = sum(\.noiseColour)
        texture = sum(\.texture)
        clarity = sum(\.clarity)
        dehaze = sum(\.dehaze)
        vignette = sum(\.vignette)
        grain = sum(\.grain)
        // Where and how coarse: from whichever layer has more of it.
        vignetteReach =
            abs(own.vignette) >= abs(look.vignette) ? own.vignetteReach : look.vignetteReach
        grainSize = own.grain >= look.grain ? own.grainSize : look.grainSize
    }

    var changesNoise: Bool { noise > 0 || noiseColour > 0 }
    var changesDetail: Bool { texture != 0 || clarity != 0 || dehaze != 0 }
    var changesFinish: Bool { vignette != 0 || grain > 0 }
}

extension ColorSliders.Key {
    /// Every slider the colour **section** holds: this group's and the effects'.
    public static let section: [String] = all + EffectSliders.Key.all
}
