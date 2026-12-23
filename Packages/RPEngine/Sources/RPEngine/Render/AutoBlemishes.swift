import CoreGraphics
import Foundation
import RPCore

/// "Mụn" (docs/ADR-0034): what ``BlemishDetector`` found on a photo and how much
/// of it to heal.
///
/// The marks themselves are stored, not just the amount, so that the canvas, the
/// thumbnails and the export heal the same list without looking at the photo
/// again. Like ``BlemishSpots`` it lives in `perImage`: it means nothing on
/// another photo.
public struct AutoBlemishes: Hashable, Sendable {
    public struct Mark: Hashable, Sendable {
        public var blemish: DetectedBlemish
        /// The user clicked it away with "Tẩy vết": it stays on the photo.
        public var isKept: Bool

        public init(_ blemish: DetectedBlemish, isKept: Bool = false) {
            self.blemish = blemish
            self.isKept = isKept
        }
    }

    public static let key = "blemishAuto"
    /// Reaches marks of contrast 0.13. Between 0.10 and 0.15 nearly everything
    /// found on the test photos was a real mark; below that it is pores.
    public static let defaultAmount = 60.0

    /// 0…100: nothing, then the obvious marks, then ever fainter ones.
    public var amount: Double
    public var healsMoles: Bool
    public var marks: [Mark]

    public init(
        amount: Double = Self.defaultAmount, healsMoles: Bool = false, marks: [Mark]
    ) {
        self.amount = amount
        self.healsMoles = healsMoles
        self.marks = marks
    }

    /// The faintest contrast healed at `amount`.
    public static func threshold(_ amount: Double) -> Double {
        let strongest = 0.5
        let t = min(100, max(0, amount)) / 100
        return strongest * pow(BlemishDetector.minimumContrast / strongest, t)
    }

    /// The marks being healed.
    public var spots: [BlemishSpot] {
        guard amount > 0 else { return [] }
        let faintest = Self.threshold(amount)
        return marks.compactMap { mark in
            guard !mark.isKept, mark.blemish.contrast >= faintest,
                healsMoles || !mark.blemish.isMole
            else { return nil }
            return mark.blemish.spot
        }
    }

    /// The result of searching the photo again: the settings stay, and so does
    /// every mark the user wanted to keep.
    public func updated(with found: [DetectedBlemish]) -> AutoBlemishes {
        let kept = marks.filter(\.isKept).map(\.blemish.spot)
        var copy = self
        copy.marks = found.map { blemish in
            let centre = CGPoint(x: blemish.spot.x, y: blemish.spot.y)
            return Mark(blemish, isKept: kept.contains { $0.contains(centre) })
        }
        return copy
    }

    /// Leaves the healed marks under `point` on the photo.
    public mutating func keep(at point: CGPoint) {
        for index in marks.indices where marks[index].blemish.spot.contains(point) {
            marks[index].isKept = true
        }
    }

    // MARK: - In the document

    public static func read(_ state: EditState) -> AutoBlemishes? {
        guard let object = state.perImage[key]?.objectValue else { return nil }
        let marks: [Mark] = (object["marks"]?.arrayValue ?? []).compactMap { entry in
            guard let mark = entry.objectValue,
                let x = mark["x"]?.numberValue, let y = mark["y"]?.numberValue,
                let r = mark["r"]?.numberValue, let c = mark["c"]?.numberValue,
                x.isFinite, y.isFinite, r.isFinite, c.isFinite, r > 0
            else { return nil }
            return Mark(
                DetectedBlemish(
                    spot: BlemishSpot(x: x, y: y, radius: r), contrast: c,
                    isMole: mark["mole"]?.boolValue ?? false),
                isKept: mark["kept"]?.boolValue ?? false)
        }
        return AutoBlemishes(
            amount: object["amount"]?.numberValue ?? defaultAmount,
            healsMoles: object["moles"]?.boolValue ?? false, marks: marks)
    }

    /// `nil` takes the whole entry out, so the photo counts as untouched.
    public static func write(_ value: AutoBlemishes?, into state: inout EditState) {
        guard let value, !value.marks.isEmpty else {
            state.perImage[key] = nil
            return
        }
        state.perImage[key] = .object([
            "amount": .double(value.amount),
            "moles": .bool(value.healsMoles),
            "marks": .array(
                value.marks.map { mark in
                    var entry: [String: JSONValue] = [
                        "x": .double(mark.blemish.spot.x), "y": .double(mark.blemish.spot.y),
                        "r": .double(mark.blemish.spot.radius), "c": .double(mark.blemish.contrast),
                    ]
                    if mark.blemish.isMole { entry["mole"] = .bool(true) }
                    if mark.isKept { entry["kept"] = .bool(true) }
                    return .object(entry)
                }),
        ])
    }
}

extension BlemishSpots {
    /// Everything to heal on this photo: the user's own spots, then the marks
    /// found automatically that none of those already covers.
    public static func active(_ state: EditState) -> [BlemishSpot] {
        let own = read(state)
        guard let auto = AutoBlemishes.read(state) else { return own }
        let found = auto.spots.filter { spot in
            !own.contains { $0.contains(CGPoint(x: spot.x, y: spot.y)) }
        }
        return Array((own + found).prefix(maximumCount))
    }

    /// A "Tẩy vết" click on the whole of ``active(_:)``: on a healed spot it puts
    /// the skin back, anywhere else it adds one. `nil` when the list is full.
    public static func toggling(
        at point: CGPoint, radius: Double, in state: EditState
    ) -> EditState? {
        var result = state
        let own = read(state)
        let isHealed = index(at: point, in: active(state)) != nil
        if isHealed, var auto = AutoBlemishes.read(state) {
            auto.keep(at: point)
            AutoBlemishes.write(auto, into: &result)
            guard index(at: point, in: own) != nil else { return result }
        }
        guard let spots = toggling(at: point, radius: radius, in: own) else { return nil }
        write(spots, into: &result)
        return result
    }
}
