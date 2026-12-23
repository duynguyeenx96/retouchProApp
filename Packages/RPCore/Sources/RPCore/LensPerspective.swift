import CoreGraphics
import Foundation

/// "Phối cảnh": the photo as a camera turned a little would have taken it
/// (docs/ADR-0047). Every amount is −1…1.
///
/// All of it is measured from the middle of the photo, in half diagonals.
public struct LensPerspective: Hashable, Sendable {
    /// − opens the top out (a building photographed from below), + the bottom.
    public var vertical: Double
    /// + opens the right out, − the left.
    public var horizontal: Double
    /// + taller and narrower, − wider.
    public var aspect: Double

    public init(vertical: Double = 0, horizontal: Double = 0, aspect: Double = 0) {
        self.vertical = vertical
        self.horizontal = horizontal
        self.aspect = aspect
    }

    public var isIdentity: Bool { vertical == 0 && horizontal == 0 && aspect == 0 }

    /// For the photo as stored, when these are what is wanted on the photo turned
    /// by `quarterTurns`: up on screen is a side of the stored photo then.
    public func onPhoto(turned quarterTurns: Int) -> LensPerspective {
        switch quarterTurns {
        case 1: LensPerspective(vertical: -horizontal, horizontal: vertical, aspect: -aspect)
        case 2: LensPerspective(vertical: -vertical, horizontal: -horizontal, aspect: aspect)
        case 3: LensPerspective(vertical: horizontal, horizontal: -vertical, aspect: -aspect)
        default: self
        }
    }

    /// The other way round: what the sliders have to say.
    func onScreen(turned quarterTurns: Int) -> LensPerspective {
        onPhoto(turned: (4 - quarterTurns) % 4)
    }

    /// A lens of about 35 mm on full frame.
    static let focal = 1.6
    /// How far the camera turns at ±1.
    static let maximumAngle = 35 * Double.pi / 180
    /// How much longer one side gets against the other at ±1.
    static let maximumStretch = 1.5

    /// A point of the corrected picture → the picture before, as three rows. The
    /// middle stays where it is, and no edge is left empty.
    func matrix(imageSize: CGSize) -> [Double] {
        let f = Self.focal
        // One turn about one axis, and not first one slider and then the other:
        // that way it does not matter which side of the photo is up.
        let angle = hypot(vertical, horizontal) * Self.maximumAngle
        let (c, s, rest) = (cos(angle), sin(angle), 1 - cos(angle))
        let length = max(hypot(vertical, horizontal), 1e-12)
        let (x0, y0) = (vertical / length, -horizontal / length)
        let turn = [
            c + x0 * x0 * rest, x0 * y0 * rest, f * y0 * s,
            x0 * y0 * rest, c + y0 * y0 * rest, -f * x0 * s,
            -y0 * s / f, x0 * s / f, c,
        ]
        let middle = Self.apply(Self.inverse(turn), 0, 0)
        let half = hypot(imageSize.width, imageSize.height) / 2
        let (x, y) = (imageSize.width / 2 / half, imageSize.height / 2 / half)
        let stretch = pow(Self.maximumStretch, aspect / 2)
        func placed(_ scale: Double) -> [Double] {
            Self.product(
                turn, [scale * stretch, 0, middle.x, 0, scale / stretch, middle.y, 0, 0, 1])
        }
        // A straight-edged picture stays one, so its corners speak for its edges.
        func fits(_ scale: Double) -> Bool {
            let m = placed(scale)
            return [(-x, -y), (x, -y), (-x, y), (x, y)].allSatisfy { corner in
                let depth = m[6] * corner.0 + m[7] * corner.1 + m[8]
                let p = Self.apply(m, corner.0, corner.1)
                return depth > 0 && abs(p.x) <= x && abs(p.y) <= y
            }
        }
        var low = 0.05
        var high = 3.0
        for _ in 0..<40 {
            let scale = (low + high) / 2
            if fits(scale) { low = scale } else { high = scale }
        }
        return placed(low)
    }

    static func product(_ a: [Double], _ b: [Double]) -> [Double] {
        (0..<9).map { i in
            (0..<3).reduce(0) { $0 + a[i / 3 * 3 + $1] * b[$1 * 3 + i % 3] }
        }
    }

    static func inverse(_ m: [Double]) -> [Double] {
        let cofactors = [
            m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
            m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
            m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3],
        ]
        let determinant = m[0] * cofactors[0] + m[1] * cofactors[3] + m[2] * cofactors[6]
        return cofactors.map { $0 / determinant }
    }

    static func apply(_ m: [Double], _ x: Double, _ y: Double) -> CGPoint {
        let depth = m[6] * x + m[7] * y + m[8]
        return CGPoint(
            x: (m[0] * x + m[1] * y + m[2]) / depth, y: (m[3] * x + m[4] * y + m[5]) / depth)
    }
}

extension EditState {
    /// The crop tool's way to set ``crop``: a photo that is straightened and then
    /// turned stays straightened, so the perspective sliders change places.
    public mutating func replaceCrop(_ new: PhotoCrop) {
        let onPhoto = LensSettings(self).perspective
        let turns = crop.quarterTurns
        crop = new
        guard new.quarterTurns != turns, !onPhoto.isIdentity else { return }
        let onScreen = onPhoto.onScreen(turned: new.quarterTurns)
        for (key, value) in [
            (LensSettings.Key.vertical, onScreen.vertical),
            (LensSettings.Key.horizontal, onScreen.horizontal),
            (LensSettings.Key.aspect, onScreen.aspect),
        ] {
            setSlider(key, in: SectionKey.lens, to: value * 100)
        }
    }
}
