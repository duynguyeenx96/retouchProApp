import Foundation

/// A tone curve drawn with points, on Lightroom's 0…255 scale
/// (docs/ADR-0032).
///
/// Monotone cubic between the points (Fritsch–Carlson), so a curve never dips
/// or overshoots where its points do not, and flat before the first point and
/// after the last. Stored in a colour section as an array of `[x, y]` pairs.
public struct ToneCurve: Hashable, Sendable {
    public struct Point: Hashable, Sendable {
        public var x: Double
        public var y: Double
        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// The four curves a colour section can hold. ``rgb`` runs first, on all
    /// three channels, then each channel's own.
    public enum Channel: String, CaseIterable, Sendable {
        case rgb = "toneCurve"
        case red = "toneCurveRed"
        case green = "toneCurveGreen"
        case blue = "toneCurveBlue"
    }

    public static let maximum: Double = 255
    /// Points closer than this in x are one point.
    public static let minimumGap: Double = 1
    public static let identity = ToneCurve([Point(0, 0), Point(maximum, maximum)])

    /// At least two, in strictly increasing x.
    public private(set) var points: [Point]

    /// Clamps, sorts and drops points that share an x. Fewer than two usable
    /// points is the straight line.
    public init(_ points: [Point]) {
        var kept: [Point] = []
        for point in points.filter({ $0.x.isFinite && $0.y.isFinite }).sorted(by: { $0.x < $1.x }) {
            let clamped = Point(Self.clamp(point.x), Self.clamp(point.y))
            if let last = kept.last, clamped.x - last.x < Self.minimumGap { continue }
            kept.append(clamped)
        }
        self.points = kept.count < 2 ? [Point(0, 0), Point(Self.maximum, Self.maximum)] : kept
    }

    public var isIdentity: Bool {
        points.first?.x == 0 && points.last?.x == Self.maximum && points.allSatisfy { $0.x == $0.y }
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), maximum) }

    // MARK: - Evaluation

    /// The curve at every one of `inputs`, 0…255 in and out.
    public func values(at inputs: [Double]) -> [Double] {
        let slopes = self.slopes
        return inputs.map { value(at: $0, slopes: slopes) }
    }

    public func value(at x: Double) -> Double { value(at: x, slopes: slopes) }

    private func value(at x: Double, slopes: [Double]) -> Double {
        guard let first = points.first, let last = points.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let i = (points.firstIndex { $0.x > x } ?? points.count - 1) - 1
        let a = points[i]
        let b = points[i + 1]
        let h = b.x - a.x
        let t = (x - a.x) / h
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slopes[i]
            + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * h * slopes[i + 1]
    }

    private var slopes: [Double] {
        let secants = zip(points, points.dropFirst()).map { ($1.y - $0.y) / ($1.x - $0.x) }
        var slopes = [secants[0]]
        for i in 1..<max(1, secants.count) where i < secants.count {
            let (a, b) = (secants[i - 1], secants[i])
            slopes.append(a * b <= 0 ? 0 : (a + b) / 2)
        }
        slopes.append(secants[secants.count - 1])
        for (i, secant) in secants.enumerated() {
            guard secant != 0 else {
                slopes[i] = 0
                slopes[i + 1] = 0
                continue
            }
            let a = slopes[i] / secant
            let b = slopes[i + 1] / secant
            let size = (a * a + b * b).squareRoot()
            if size > 3 {
                slopes[i] = 3 / size * a * secant
                slopes[i + 1] = 3 / size * b * secant
            }
        }
        return slopes
    }

    // MARK: - Combining

    /// This curve at `strength` (0 = straight line, 1 = as drawn).
    public func scaled(by strength: Double) -> ToneCurve {
        guard strength != 0 else { return .identity }
        return ToneCurve(points.map { Point($0.x, $0.x + ($0.y - $0.x) * strength) })
    }

    /// One curve that does `first` and then this one, sampled at `first`'s
    /// points and every 15 levels.
    public func applied(after first: ToneCurve) -> ToneCurve {
        if first.isIdentity { return self }
        if isIdentity { return first }
        let own = Set(first.points.map(\.x))
        let grid = stride(from: 0, through: Self.maximum, by: 15).filter { x in
            own.allSatisfy { abs($0 - x) >= Self.minimumGap }
        }
        let xs = (own + grid).sorted()
        return ToneCurve(zip(xs, values(at: first.values(at: xs))).map { Point($0, $1) })
    }

    // MARK: - Editing

    /// Adds a point on the curve at `x`, or returns the one already there.
    public mutating func insertPoint(at x: Double) -> Int {
        let x = Self.clamp(x)
        if let near = points.firstIndex(where: { abs($0.x - x) < 4 }) { return near }
        let point = Point(x.rounded(), value(at: x).rounded())
        let index = points.firstIndex { $0.x > x } ?? points.count
        points.insert(point, at: index)
        return index
    }

    /// Moves a point, never past its neighbours.
    public mutating func movePoint(_ index: Int, to target: Point) {
        guard points.indices.contains(index) else { return }
        let low = index > 0 ? points[index - 1].x + Self.minimumGap : 0
        let high = index < points.count - 1 ? points[index + 1].x - Self.minimumGap : Self.maximum
        points[index] = Point(
            min(max(target.x.rounded(), low), high), Self.clamp(target.y.rounded()))
    }

    /// Removes a point between the two ends; the ends stay.
    public mutating func removePoint(_ index: Int) {
        guard index > 0, index < points.count - 1 else { return }
        points.remove(at: index)
    }

    // MARK: - Storage

    public init?(_ json: JSONValue) {
        guard let pairs = json.arrayValue else { return nil }
        let points = pairs.compactMap { pair -> Point? in
            guard let numbers = pair.arrayValue, numbers.count == 2,
                let x = numbers[0].numberValue, let y = numbers[1].numberValue
            else { return nil }
            return Point(x, y)
        }
        guard points.count >= 2 else { return nil }
        self.init(points)
    }

    public var json: JSONValue { .array(points.map { .array([.number($0.x), .number($0.y)]) }) }
}

extension EditSection {
    /// The curve stored for `channel`, or `nil` for the straight line.
    public func toneCurve(_ channel: ToneCurve.Channel) -> ToneCurve? {
        self[channel.rawValue].flatMap(ToneCurve.init)
    }

    /// Stores a curve; the straight line removes the key, as 0 does for a slider.
    public mutating func setToneCurve(_ curve: ToneCurve?, _ channel: ToneCurve.Channel) {
        if let curve, !curve.isIdentity {
            values[channel.rawValue] = curve.json
        } else {
            values.removeValue(forKey: channel.rawValue)
        }
    }
}

/// The four places "Phối màu theo vùng" tints, each with a hue (0…360°) and a
/// saturation (0…100).
public enum GradeZone: String, CaseIterable, Sendable {
    case shadows = "Shadow"
    case midtones = "Mid"
    case highlights = "Highlight"
    case global = "Global"

    public var hueKey: String { "grade\(rawValue)Hue" }
    public var saturationKey: String { "grade\(rawValue)Sat" }
    /// Which side the split between shadows and highlights leans to.
    public static let balanceKey = "gradeBalance"

    /// Values that say *where* and not *how much*: a preset at half strength
    /// keeps them whole.
    public static let placementKeys = Set(
        allCases.map(\.hueKey) + [balanceKey] + effectPlacement.map(\.key))

    /// The same for a vignette and grain (docs/ADR-0036), each with the amount it
    /// belongs to.
    static let effectPlacement = [
        (key: "vignetteReach", amount: "vignette"), (key: "grainSize", amount: "grain"),
    ]
}
