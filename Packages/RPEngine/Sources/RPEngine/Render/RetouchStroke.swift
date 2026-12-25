import CoreGraphics
import Foundation
import RPCore

/// What a stroke of the "Tẩy vết" tool does with what it covers (docs/ADR-0053).
public enum RetouchMode: String, CaseIterable, Hashable, Sendable {
    /// The app picks the source; it is blended into its new place.
    case remove
    /// The user picks the source; it is blended the same way.
    case heal
    /// The source as it is.
    case clone
    /// Hairs that stand off the head (docs/ADR-0060). Takes nothing from elsewhere.
    case hair

    /// Whether the user or the app has to find a source.
    public var needsSource: Bool { self != .hair }
    /// Whether the light of the place it goes to is kept.
    public var blends: Bool { self != .clone }
}

/// One stroke of the "Tẩy vết" tool: where it was painted, and how far away the
/// picture is that covers it (docs/ADR-0053).
///
/// Every number is a fraction of the photo's long side from the top-left corner,
/// y down, on the decoded photo before crop, lens and warp: ``BlemishSpot``'s unit.
public struct RetouchStroke: Hashable, Sendable {
    public var mode: RetouchMode
    /// The middle of the brush. One point is a dab.
    public var points: [CGPoint]
    public var radius: Double
    /// From the painted place to its source.
    public var offset: CGVector
    /// 0 is a hard edge, 1 fades from the middle out.
    public var feather: Double
    public var opacity: Double
    /// Painted over the outline of something: what lies behind it stays, and the
    /// source is all of the near side. Found with the source, used by
    /// ``RetouchMode/remove`` only.
    public var keepsOutline: Bool
    /// ``RetouchMode/hair`` only: not just single hairs, everything under the brush
    /// gives way to what is behind.
    public var takesAll: Bool

    public static let defaultFeather = 0.4

    public init(
        mode: RetouchMode, points: [CGPoint], radius: Double, offset: CGVector,
        feather: Double = defaultFeather, opacity: Double = 1, keepsOutline: Bool = false,
        takesAll: Bool = false
    ) {
        self.mode = mode
        self.points = points
        self.radius = radius
        self.offset = offset
        self.feather = feather
        self.opacity = opacity
        self.keepsOutline = keepsOutline
        self.takesAll = takesAll
    }

    /// Whether `point` lies under the brush.
    public func contains(_ point: CGPoint) -> Bool {
        RetouchOutline.distance(from: point, to: points) <= radius
    }

    /// Whether `point` lies on what the stroke takes its picture from.
    public func sourceContains(_ point: CGPoint) -> Bool {
        mode.needsSource && contains(CGPoint(x: point.x - offset.dx, y: point.y - offset.dy))
    }

    /// The box round the painted place.
    public var bounds: CGRect { RetouchOutline.bounds(of: points, radius: radius) }

    /// A drag gives a point per mouse event. This keeps the ones that shape it.
    public static func simplified(_ points: [CGPoint], radius: Double) -> [CGPoint] {
        guard let first = points.first, let last = points.last, points.count > 1 else {
            return points
        }
        let tolerance = 0.05 * radius
        guard points.contains(where: { hypot($0.x - first.x, $0.y - first.y) > tolerance }) else {
            return [first]
        }
        var keep = Set([0, points.count - 1])
        var spans = [(0, points.count - 1)]
        while let (from, to) = spans.popLast() {
            var furthest = (index: from, distance: tolerance)
            for index in from..<to where index > from {
                let away = RetouchOutline.distance(
                    from: points[index], to: [points[from], points[to]])
                if away > furthest.distance { furthest = (index, away) }
            }
            guard furthest.index > from else { continue }
            keep.insert(furthest.index)
            spans.append((from, furthest.index))
            spans.append((furthest.index, to))
        }
        var kept = keep.sorted().map { points[$0] }
        // Far more than a hand draws in one go.
        if kept.count > maximumPoints {
            let step = Double(kept.count - 1) / Double(maximumPoints - 1)
            kept = (0..<maximumPoints - 1).map { kept[Int(Double($0) * step)] } + [last]
        }
        return kept
    }

    static let maximumPoints = 200
}

/// Reads and writes the strokes in `EditState.perImage`, for the reasons given at
/// ``BlemishSpots``. Oldest first; each one works on what those before it left.
public enum RetouchStrokes {
    public static let key = "retouchStrokes"
    public static let maximumCount = 256

    public static func read(_ state: EditState) -> [RetouchStroke] {
        guard let array = state.perImage[key]?.arrayValue else { return [] }
        return Array(array.compactMap(stroke).prefix(maximumCount))
    }

    private static func stroke(_ value: JSONValue) -> RetouchStroke? {
        guard let object = value.objectValue,
            let mode = object["mode"]?.stringValue.flatMap(RetouchMode.init(rawValue:)),
            let radius = object["r"]?.numberValue, radius.isFinite, radius > 0,
            let numbers = object["points"]?.arrayValue?.compactMap(\.numberValue),
            numbers.count >= 2, numbers.count.isMultiple(of: 2), numbers.allSatisfy(\.isFinite),
            let dx = object["dx"]?.numberValue, let dy = object["dy"]?.numberValue,
            dx.isFinite, dy.isFinite
        else { return nil }
        let points = stride(from: 0, to: numbers.count, by: 2).map {
            CGPoint(x: numbers[$0], y: numbers[$0 + 1])
        }
        return RetouchStroke(
            mode: mode, points: Array(points.prefix(RetouchStroke.maximumPoints)),
            radius: min(BlemishSpots.radiusRange.upperBound, radius),
            offset: CGVector(dx: dx, dy: dy),
            feather: unit(object["feather"]?.numberValue ?? RetouchStroke.defaultFeather),
            opacity: unit(object["opacity"]?.numberValue ?? 1),
            keepsOutline: object["outline"]?.boolValue ?? false,
            takesAll: object["all"]?.boolValue ?? false)
    }

    private static func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    public static func write(_ strokes: [RetouchStroke], into state: inout EditState) {
        guard !strokes.isEmpty else {
            state.perImage[key] = nil
            return
        }
        state.perImage[key] = .array(
            strokes.prefix(maximumCount).map { stroke in
                var entry: [String: JSONValue] = [
                    "mode": .string(stroke.mode.rawValue),
                    "points": .array(
                        stroke.points.flatMap { [.double($0.x), .double($0.y)] }),
                    "r": .double(stroke.radius),
                    "dx": .double(stroke.offset.dx), "dy": .double(stroke.offset.dy),
                    "feather": .double(stroke.feather), "opacity": .double(stroke.opacity),
                ]
                if stroke.keepsOutline { entry["outline"] = .bool(true) }
                if stroke.takesAll { entry["all"] = .bool(true) }
                return .object(entry)
            })
    }

    /// The stroke under `point`, the newest where they overlap.
    public static func index(at point: CGPoint, in strokes: [RetouchStroke]) -> Int? {
        strokes.indices.last { strokes[$0].contains(point) }
    }
}

/// The shape of a stroke: a disk drawn along a line.
enum RetouchOutline {
    /// Samples round one stroke, at most about this many.
    static let maximumSamples = 512
    /// How far out the light is compared, in brush radii: ``BlemishHealRenderNode``'s.
    static let reach = 1.15

    static func distance(from point: CGPoint, to line: [CGPoint]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count > 1 else { return hypot(point.x - first.x, point.y - first.y) }
        var nearest = Double.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let length = dx * dx + dy * dy
            let t =
                length > 0
                ? min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length)) : 0
            nearest = min(nearest, hypot(point.x - a.x - t * dx, point.y - a.y - t * dy))
        }
        return nearest
    }

    static func bounds(of points: [CGPoint], radius: Double) -> CGRect {
        var box = CGRect.null
        for point in points { box = box.union(CGRect(origin: point, size: .zero)) }
        return box.insetBy(dx: -radius, dy: -radius)
    }

    struct Sample: Hashable {
        var point: CGPoint
        /// Points away from the stroke.
        var normal: CGVector
    }

    /// Evenly spaced points round the stroke, ``reach`` radii from its line, in the
    /// order one meets them going round it. A dab gives the 32 of
    /// ``BlemishHealRenderNode``.
    static func samples(of points: [CGPoint], radius: Double) -> [Sample] {
        let away = reach * radius
        var length = 0.0
        for (a, b) in zip(points, points.dropFirst()) { length += hypot(b.x - a.x, b.y - a.y) }
        let around = 2 * Double.pi * away
        let spacing = max(around / 32, (2 * length + around) / Double(maximumSamples))
        var out: [(place: Double, sample: Sample)] = []
        func add(_ base: CGPoint, _ normal: CGVector, _ place: Double) {
            let point = CGPoint(x: base.x + away * normal.dx, y: base.y + away * normal.dy)
            // Inside a bend, or where the stroke crosses itself, is not outside.
            guard distance(from: point, to: points) >= away * 0.999 else { return }
            out.append((place, Sample(point: point, normal: normal)))
        }
        // Up one side, round the end, back down the other, round the start.
        let cap = Double.pi * away
        var walked = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let along = hypot(b.x - a.x, b.y - a.y)
            defer { walked += along }
            guard along > 0 else { continue }
            let normal = CGVector(dx: -(b.y - a.y) / along, dy: (b.x - a.x) / along)
            let count = max(1, Int((along / spacing).rounded()))
            for step in 0..<count {
                let t = (Double(step) + 0.5) / Double(count)
                let base = CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
                let there = walked + t * along
                add(base, normal, there)
                add(base, CGVector(dx: -normal.dx, dy: -normal.dy), 2 * length + cap - there)
            }
        }
        let turns = max(8, Int((around / spacing).rounded()))
        walked = 0
        for (index, point) in points.enumerated() {
            let (from, to) = (points[max(0, index - 1)], points[min(points.count - 1, index + 1)])
            let heading = atan2(to.y - from.y, to.x - from.x)
            for step in 0..<turns {
                let angle = 2 * Double.pi * Double(step) / Double(turns)
                // 0 on the first side, half a turn on the other.
                var turn = heading + Double.pi / 2 - angle
                turn -= 2 * Double.pi * (turn / (2 * Double.pi)).rounded(.down)
                let place: Double
                if index == points.count - 1, turn <= Double.pi || points.count == 1 {
                    place = length + turn * away
                } else if index == 0, turn > Double.pi {
                    place = 2 * length + turn * away
                } else {
                    // The first side is a quarter turn either way of 0.
                    let isFirst = turn < Double.pi / 2 || turn > 1.5 * Double.pi
                    place = isFirst ? walked : 2 * length + cap - walked
                }
                add(point, CGVector(dx: cos(angle), dy: sin(angle)), place)
            }
            walked += hypot(to.x - point.x, to.y - point.y)
        }
        return out.sorted { $0.place < $1.place }.map(\.sample)
    }
}
