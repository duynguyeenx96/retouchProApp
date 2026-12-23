import CoreGraphics
import Foundation

/// How one photo is cropped, straightened and turned (docs/ADR-0031).
///
/// Lives in ``EditState/perImage``, so no preset or paste ever moves it. All
/// lengths are fractions, so the same value fits the 2048 px preview and the
/// 24 MP export.
///
/// The photo is first turned by quarter turns; `centre` and `size` are fractions
/// of that turned photo. The crop rectangle is always upright on screen and the
/// photo rotates behind it by `angle`.
public struct PhotoCrop: Hashable, Sendable {
    /// Clockwise quarter turns, 0…3.
    public var quarterTurns = 0 {
        didSet { quarterTurns = ((quarterTurns % 4) + 4) % 4 }
    }
    /// Degrees the photo is turned clockwise to straighten it, −45…45.
    public var angle: Double = 0
    public var centre = CGPoint(x: 0.5, y: 0.5)
    /// What was asked for. A tilt that would show empty corners shrinks it when
    /// it is drawn (``CropFrame``), so turning the angle back gives it back.
    public var size = CGSize(width: 1, height: 1)

    public init() {}

    public var isIdentity: Bool { self == PhotoCrop() }

    /// 90° more, keeping the same part of the photo.
    public func turned(clockwise: Bool) -> PhotoCrop {
        var result = self
        result.quarterTurns += clockwise ? 1 : -1
        result.centre =
            clockwise
            ? CGPoint(x: 1 - centre.y, y: centre.x) : CGPoint(x: centre.y, y: 1 - centre.x)
        result.size = CGSize(width: size.height, height: size.width)
        return result
    }

    /// The photo's size after the quarter turns.
    public func orientedSize(of imageSize: CGSize) -> CGSize {
        quarterTurns % 2 == 0
            ? imageSize : CGSize(width: imageSize.height, height: imageSize.width)
    }

    /// The largest crop of `ratio` (width / height, in pixels), centred.
    public func fitted(to ratio: CGFloat, imageSize: CGSize) -> PhotoCrop {
        let whole = orientedSize(of: imageSize)
        guard ratio > 0, whole.width > 0, whole.height > 0 else { return self }
        var result = self
        result.centre = CGPoint(x: 0.5, y: 0.5)
        let wholeRatio = whole.width / whole.height
        result.size =
            ratio > wholeRatio
            ? CGSize(width: 1, height: wholeRatio / ratio)
            : CGSize(width: ratio / wholeRatio, height: 1)
        return result
    }

    /// This crop for another photo. Photos of the same shape get exactly the
    /// same crop. On a photo of another shape, fractions would mean another
    /// aspect ratio, so only the ratio goes along, turned to match.
    public func adapted(from source: CGSize, to target: CGSize) -> PhotoCrop {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else {
            return self
        }
        let mine = source.width / source.height
        let theirs = target.width / target.height
        if abs(mine / theirs - 1) < 0.01 { return self }
        let frame = CropFrame.cropped(self, imageSize: source)
        var ratio = frame.size.width / frame.size.height
        let oriented = orientedSize(of: source)
        if (oriented.width > oriented.height) != (target.width > target.height) { ratio = 1 / ratio }
        return PhotoCrop().fitted(to: ratio, imageSize: target)
    }
}

extension EditState {
    private static let cropKey = "crop"

    public var crop: PhotoCrop {
        get {
            guard case .object(let values)? = perImage[Self.cropKey] else { return PhotoCrop() }
            func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
                guard let value = values[key]?.numberValue, value.isFinite else { return fallback }
                return min(range.upperBound, max(range.lowerBound, value))
            }
            var crop = PhotoCrop()
            crop.quarterTurns = Int(number("turns", 0, -3...3))
            crop.angle = number("angle", 0, -45...45)
            crop.centre = CGPoint(x: number("x", 0.5, 0...1), y: number("y", 0.5, 0...1))
            crop.size = CGSize(
                width: number("width", 1, 0.01...1), height: number("height", 1, 0.01...1))
            return crop
        }
        set {
            guard !newValue.isIdentity else {
                perImage[Self.cropKey] = nil
                return
            }
            perImage[Self.cropKey] = .object([
                "turns": .number(Double(newValue.quarterTurns)), "angle": .number(newValue.angle),
                "x": .number(newValue.centre.x), "y": .number(newValue.centre.y),
                "width": .number(newValue.size.width), "height": .number(newValue.size.height),
            ])
        }
    }

    /// Everything the render graph reads: the crop and the lens distortion only
    /// decide where the rendered picture is shown and written.
    public var withoutCrop: EditState {
        var state = self
        state.perImage[Self.cropKey] = nil
        for key in [LensSettings.Key.distortion] + LensSettings.Key.perspective {
            state.setSlider(key, in: SectionKey.lens, to: 0)
        }
        return state
    }
}

/// A rectangle of output pixels laid over a photo: where every output pixel
/// comes from. The canvas, the thumbnails and the export all go through this,
/// so they cannot disagree about a crop.
public struct CropFrame: Hashable, Sendable {
    public let imageSize: CGSize
    public let quarterTurns: Int
    public let angle: Double
    /// Centre in pixels of the turned photo.
    public let centre: CGPoint
    /// Size of the picture that comes out, in pixels at the photo's own scale.
    public let size: CGSize
    /// Between the photo as stored and the straight picture everything above is
    /// measured on (docs/ADR-0043).
    public var lens: LensWarp?

    /// `true` when output pixels sit exactly on photo pixels, so nothing has to
    /// be interpolated.
    public var isPixelExact: Bool { angle == 0 && lens == nil }

    /// What `crop` leaves of the photo.
    public static func cropped(
        _ crop: PhotoCrop, imageSize: CGSize, lens: LensWarp? = nil
    ) -> CropFrame {
        let whole = crop.orientedSize(of: imageSize)
        var centre = CGPoint(x: crop.centre.x * whole.width, y: crop.centre.y * whole.height)
        var size = CGSize(width: crop.size.width * whole.width, height: crop.size.height * whole.height)
        if crop.angle == 0 {
            let minX = min(whole.width - 1, max(0, (centre.x - size.width / 2).rounded()))
            let minY = min(whole.height - 1, max(0, (centre.y - size.height / 2).rounded()))
            let maxX = max(minX + 1, min(whole.width, (centre.x + size.width / 2).rounded()))
            let maxY = max(minY + 1, min(whole.height, (centre.y + size.height / 2).rounded()))
            centre = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            size = CGSize(width: maxX - minX, height: maxY - minY)
        } else {
            let reach = Self.reach(of: size, angle: crop.angle)
            let k = max(
                0,
                min(
                    1, min(centre.x, whole.width - centre.x) / reach.width,
                    min(centre.y, whole.height - centre.y) / reach.height))
            size = CGSize(
                width: max(1, (size.width * k).rounded(.down)),
                height: max(1, (size.height * k).rounded(.down)))
        }
        return CropFrame(
            imageSize: imageSize, quarterTurns: crop.quarterTurns, angle: crop.angle,
            centre: centre, size: size, lens: lens)
    }

    /// The whole photo at `crop`'s turn and tilt, corners included: what the
    /// crop tool shows.
    public static func whole(
        _ crop: PhotoCrop, imageSize: CGSize, lens: LensWarp? = nil
    ) -> CropFrame {
        let whole = crop.orientedSize(of: imageSize)
        let reach = Self.reach(of: whole, angle: crop.angle)
        return CropFrame(
            imageSize: imageSize, quarterTurns: crop.quarterTurns, angle: crop.angle,
            centre: CGPoint(x: whole.width / 2, y: whole.height / 2),
            size: CGSize(width: reach.width * 2, height: reach.height * 2), lens: lens)
    }

    /// Half the upright box around a `size` rectangle tilted by `angle`.
    private static func reach(of size: CGSize, angle: Double) -> CGSize {
        let c = abs(cos(angle * .pi / 180))
        let s = abs(sin(angle * .pi / 180))
        return CGSize(
            width: (size.width * c + size.height * s) / 2,
            height: (size.width * s + size.height * c) / 2)
    }

    private var turnedSize: CGSize {
        quarterTurns % 2 == 0
            ? imageSize : CGSize(width: imageSize.height, height: imageSize.width)
    }

    /// Output pixels → pixels of the photo, before ``lens``.
    public var toImage: CGAffineTransform {
        toTurned.concatenating(turnBack)
    }

    private var toTurned: CGAffineTransform {
        CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
            .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
            .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
    }

    private var turnBack: CGAffineTransform {
        let (w, h) = (imageSize.width, imageSize.height)
        return switch quarterTurns {
        case 1: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h)
        case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 3: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0)
        default: .identity
        }
    }

    /// Output pixels → pixels of the photo as stored.
    public func imagePoint(_ point: CGPoint) -> CGPoint {
        let straight = point.applying(toImage)
        return lens?.toPhoto(straight, imageSize: imageSize) ?? straight
    }

    public func outputPoint(ofImage point: CGPoint) -> CGPoint {
        (lens?.fromPhoto(point, imageSize: imageSize) ?? point).applying(toImage.inverted())
    }

    /// The upright box around an image rectangle, in output pixels.
    public func outputRect(ofImage rect: CGRect) -> CGRect {
        guard lens != nil else { return rect.applying(toImage.inverted()) }
        // A bent edge reaches furthest somewhere along it.
        let points = (0...8).flatMap { step -> [CGPoint] in
            let t = CGFloat(step) / 8
            let x = rect.minX + rect.width * t
            let y = rect.minY + rect.height * t
            return [
                CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY),
                CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y),
            ]
        }.map(outputPoint(ofImage:))
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max()
        else { return .null }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// This frame over the photo as the lens drew it.
    public var withoutLens: CropFrame {
        var frame = self
        frame.lens = nil
        return frame
    }

    /// ``toImage`` with both sides in 0…1, which is what a shader samples.
    public var unitTransform: CGAffineTransform {
        CGAffineTransform(scaleX: size.width, y: size.height)
            .concatenating(toImage)
            .concatenating(
                CGAffineTransform(scaleX: 1 / imageSize.width, y: 1 / imageSize.height))
    }

    // MARK: - The crop tool, on a ``whole(_:imageSize:)`` frame

    /// Where `crop` sits in this frame.
    public func rect(of crop: PhotoCrop) -> CGRect {
        let frame = Self.cropped(crop, imageSize: imageSize)
        let centre = frame.centre.applying(toTurned.inverted())
        return CGRect(
            x: centre.x - frame.size.width / 2, y: centre.y - frame.size.height / 2,
            width: frame.size.width, height: frame.size.height)
    }

    /// The crop whose rectangle in this frame is `rect`.
    public func crop(_ crop: PhotoCrop, movedTo rect: CGRect) -> PhotoCrop {
        let centre = CGPoint(x: rect.midX, y: rect.midY).applying(toTurned)
        var result = crop
        result.centre = CGPoint(x: centre.x / turnedSize.width, y: centre.y / turnedSize.height)
        result.size = CGSize(
            width: rect.width / turnedSize.width, height: rect.height / turnedSize.height)
        return result
    }

    /// `true` when no corner of `rect` leaves the photo.
    func contains(_ rect: CGRect) -> Bool {
        let slack: CGFloat = 0.01
        return [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ].allSatisfy { corner in
            let p = corner.applying(toTurned)
            return p.x >= -slack && p.y >= -slack && p.x <= turnedSize.width + slack
                && p.y <= turnedSize.height + slack
        }
    }

    public enum Handle: Hashable, Sendable, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        /// −1, 0 or 1 on each axis.
        public var direction: (x: CGFloat, y: CGFloat) {
            switch self {
            case .topLeft: (-1, -1)
            case .top: (0, -1)
            case .topRight: (1, -1)
            case .right: (1, 0)
            case .bottomRight: (1, 1)
            case .bottom: (0, 1)
            case .bottomLeft: (-1, 1)
            case .left: (-1, 0)
            }
        }

        public func point(on rect: CGRect) -> CGPoint {
            CGPoint(
                x: rect.midX + direction.x * rect.width / 2,
                y: rect.midY + direction.y * rect.height / 2)
        }
    }

    /// `rect` dragged by `delta`: moved when `handle` is `nil`, resized
    /// otherwise, stopping at the photo's edge. `ratio` keeps the shape.
    public func dragged(
        _ rect: CGRect, handle: Handle?, by delta: CGSize, ratio: CGFloat? = nil
    ) -> CGRect {
        guard let handle else {
            // One axis after the other, so a drag along an edge slides.
            let across = furthest(from: rect, to: rect.offsetBy(dx: delta.width, dy: 0))
            return furthest(from: across, to: across.offsetBy(dx: 0, dy: delta.height))
        }
        let (dx, dy) = handle.direction
        let least = max(8, min(turnedSize.width, turnedSize.height) * 0.05)
        var width = max(least, rect.width + dx * delta.width)
        var height = max(least, rect.height + dy * delta.height)
        if let ratio {
            if dx == 0 || (dy != 0 && height * ratio > width) {
                width = height * ratio
            } else {
                height = width / ratio
            }
        }
        // The opposite side stays put; an edge handle grows both ways across.
        let anchor = CGPoint(
            x: rect.midX - dx * rect.width / 2, y: rect.midY - dy * rect.height / 2)
        let wanted = CGRect(
            x: anchor.x + (dx - 1) / 2 * width, y: anchor.y + (dy - 1) / 2 * height,
            width: width, height: height)
        return furthest(from: rect, to: wanted)
    }

    /// The last rectangle on the way from `start` to `end` that is still inside
    /// the photo. The photo is convex, so there is one such point.
    private func furthest(from start: CGRect, to end: CGRect) -> CGRect {
        if contains(end) { return end }
        func at(_ t: CGFloat) -> CGRect {
            CGRect(
                x: start.minX + (end.minX - start.minX) * t,
                y: start.minY + (end.minY - start.minY) * t,
                width: start.width + (end.width - start.width) * t,
                height: start.height + (end.height - start.height) * t)
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if contains(at(middle)) { low = middle } else { high = middle }
        }
        return at(low)
    }
}
