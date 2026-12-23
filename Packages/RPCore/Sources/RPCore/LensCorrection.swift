import CoreGraphics
import Foundation

/// What a camera wrote about the lens a photo was taken with (docs/ADR-0043).
/// Each table runs evenly from the middle of the photo to its corner.
public struct LensProfile: Hashable, Sendable {
    /// How much further out a point of the undistorted picture lies on the photo.
    public var distortion: [Double]
    /// The same for the red and the blue light, on top of ``distortion``.
    public var red: [Double]
    public var blue: [Double]
    /// How much light reaches the sensor, 0…1.
    public var falloff: [Double]

    public init(
        distortion: [Double] = [], red: [Double] = [], blue: [Double] = [], falloff: [Double] = []
    ) {
        self.distortion = distortion
        self.red = red
        self.blue = blue
        self.falloff = falloff
    }

    /// `table` at `radius` (1 = the corner): a smooth line through its values,
    /// the first of which stands half a step from the middle.
    public static func value(_ table: [Double], at radius: Double) -> Double {
        guard table.count > 1 else { return table.first ?? 1 }
        let at = min(Double(table.count) - 1, max(0, radius * Double(table.count - 1) - 0.5))
        let index = min(table.count - 2, Int(at))
        let t = at - Double(index)
        let a = table[index]
        let b = table[index + 1]
        // A slope past either end keeps the one inside it.
        let before = index > 0 ? table[index - 1] : 2 * a - b
        let after = index + 2 < table.count ? table[index + 2] : 2 * b - a
        let (m0, m1) = ((b - before) / 2, (after - a) / 2)
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * a + (t3 - 2 * t2 + t) * m0
            + (3 * t2 - 2 * t3) * b + (t3 - t2) * m1
    }
}

/// The "Ống kính" sliders. They belong to a photo and its lens, not to a look:
/// copy and paste carries them, a preset does not.
public struct LensSettings: Hashable, Sendable {
    public enum Key {
        /// A switch: use the photo's ``LensProfile``.
        public static let profile = "profile"
        public static let distortion = "distortion"
        public static let vignette = "vignette"
        public static let midpoint = "vignetteMidpoint"
        public static let defringePurple = "defringePurple"
        public static let defringeGreen = "defringeGreen"
        public static let vertical = "perspectiveVertical"
        public static let horizontal = "perspectiveHorizontal"
        public static let aspect = "perspectiveAspect"
        public static let perspective = [vertical, horizontal, aspect]
        public static let sliders =
            [distortion, vignette, midpoint, defringePurple, defringeGreen] + perspective
    }

    public var usesProfile: Bool
    public var distortion: Double
    public var vignette: Double
    public var midpoint: Double
    public var defringePurple: Double
    public var defringeGreen: Double
    /// For the photo as stored.
    public var perspective: LensPerspective

    public init(_ state: EditState) {
        let section = state[section: EditState.SectionKey.lens]
        func value(_ key: String) -> Double {
            Slider.clamp(section.slider(key), for: key, in: EditState.SectionKey.lens)
        }
        usesProfile = section[Key.profile]?.boolValue == true
        distortion = value(Key.distortion)
        vignette = value(Key.vignette)
        midpoint = value(Key.midpoint)
        defringePurple = value(Key.defringePurple)
        defringeGreen = value(Key.defringeGreen)
        perspective = LensPerspective(
            vertical: value(Key.vertical) / 100, horizontal: value(Key.horizontal) / 100,
            aspect: value(Key.aspect) / 100
        ).onPhoto(turned: state.crop.quarterTurns)
    }

    /// How the photo is bent straight, or `nil` when it stays as it is.
    public func warp(profile: LensProfile?, imageSize: CGSize) -> LensWarp? {
        LensWarp(
            profile: usesProfile ? profile?.distortion ?? [] : [], manual: distortion / 100,
            perspective: perspective, imageSize: imageSize)
    }
}

extension EditState.SectionKey {
    /// "Ống kính" (docs/ADR-0043). Like ``mask`` it is not in ``all``: nothing
    /// that carries a look to another photo may carry this.
    public static let lens = "lens"
}

/// Straightens what a lens bends, a radial stretch around the middle of the
/// photo, and on top of that the perspective. The result has the photo's own size
/// and no empty edges.
public struct LensWarp: Hashable, Sendable {
    /// Entries of ``table``. Must match `kRPLensSteps` in PreviewShaders.metal.
    public static let steps = 65
    /// Shift of the corner at ±100 on the slider.
    static let manualStrength = 0.15

    /// By distance from the middle, 0 to the corner: how many times further out
    /// the point lies on the photo.
    public let table: [Double]
    /// A point of the picture → the picture ``table`` is about, both from the
    /// middle in half diagonals. `nil`: the same point.
    public let perspective: [Double]?
    private let back: [Double]?

    /// ``table``, then nine numbers of ``perspective``: what the shaders read.
    public var values: [Double] { table + (perspective ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]) }

    public init?(
        profile: [Double], manual: Double, perspective: LensPerspective = LensPerspective(),
        imageSize: CGSize
    ) {
        let diagonal = hypot(imageSize.width, imageSize.height)
        let bends = manual != 0 || profile.contains { $0 != 1 }
        guard diagonal > 0, bends || !perspective.isIdentity else { return nil }
        self.perspective =
            perspective.isIdentity ? nil : perspective.matrix(imageSize: imageSize)
        back = self.perspective.map(LensPerspective.inverse)
        guard bends else {
            table = Array(repeating: 1, count: Self.steps)
            return
        }
        /// Where a point of the straight picture lies on the photo.
        func source(_ radius: Double) -> Double {
            let bent = radius * (1 - Self.manualStrength * manual * radius * radius)
            return bent * (profile.isEmpty ? 1 : LensProfile.value(profile, at: bent))
        }
        // The largest picture without empty edges: every point of its border,
        // from the middle of the long side to the corner, still on the photo.
        let nearest = min(imageSize.width, imageSize.height) / diagonal
        let border = (0...32).map { nearest + (1 - nearest) * Double($0) / 32 }
        var low = 0.5
        var high = 1.5
        for _ in 0..<30 {
            let scale = (low + high) / 2
            if border.allSatisfy({ source(scale * $0) <= $0 }) { low = scale } else { high = scale }
        }
        table = (0..<Self.steps).map {
            let radius = max(1e-4, Double($0) / Double(Self.steps - 1))
            return source(low * radius) / radius
        }
    }

    private func factor(at radius: Double) -> Double {
        let at = min(radius, 1) * Double(Self.steps - 1)
        let index = min(Self.steps - 2, Int(at))
        return table[index] + (table[index + 1] - table[index]) * (at - Double(index))
    }

    /// A point of the straight picture → the photo as stored.
    public func toPhoto(_ point: CGPoint, imageSize: CGSize) -> CGPoint {
        scaled(turned(point, perspective, imageSize), imageSize: imageSize) { factor(at: $0) }
    }

    public func fromPhoto(_ point: CGPoint, imageSize: CGSize) -> CGPoint {
        let straight = scaled(point, imageSize: imageSize) { photo in
            var straight = photo / factor(at: photo)
            for _ in 0..<12 {
                let next = photo / factor(at: straight)
                if abs(next - straight) < 1e-9 { break }
                straight = next
            }
            return 1 / factor(at: straight)
        }
        return turned(straight, back, imageSize)
    }

    private func turned(_ point: CGPoint, _ matrix: [Double]?, _ imageSize: CGSize) -> CGPoint {
        guard let matrix else { return point }
        let half = hypot(imageSize.width, imageSize.height) / 2
        let (x, y) = (imageSize.width / 2, imageSize.height / 2)
        let p = LensPerspective.apply(matrix, (point.x - x) / half, (point.y - y) / half)
        return CGPoint(x: x + p.x * half, y: y + p.y * half)
    }

    private func scaled(
        _ point: CGPoint, imageSize: CGSize, by factor: (Double) -> Double
    ) -> CGPoint {
        let x = point.x - imageSize.width / 2
        let y = point.y - imageSize.height / 2
        let scale = factor(hypot(x, y) / (hypot(imageSize.width, imageSize.height) / 2))
        return CGPoint(x: imageSize.width / 2 + x * scale, y: imageSize.height / 2 + y * scale)
    }
}
