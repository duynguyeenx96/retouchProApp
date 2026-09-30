import CoreGraphics
import Foundation
import RPCore

/// One "Tẩy vết" spot: a disk to heal (docs/PLAN.md Phase 5 M1/M2, docs/ADR-0028).
///
/// All three numbers are **fractions of the image's long side**, measured from
/// the top-left corner, y down — the same unit `ManualMaskStroke` uses
/// (docs/ADR-0025). A spot therefore means the same patch of the photograph on
/// the 2048 px preview and on the 6000 px export, with no knowledge of either
/// size stored anywhere.
///
/// The coordinates are those of the **decoded (oriented) original**, i.e. the
/// picture *before* any warp: ``BlemishHealRenderNode`` runs at
/// ``RenderStage/blemish``, ahead of ``RenderStage/warp``.
public struct BlemishSpot: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var radius: Double

    public init(x: Double, y: Double, radius: Double) {
        self.x = x
        self.y = y
        self.radius = radius
    }

    /// Centre and radius in pixels of an image whose long side is `longSide`.
    public func pixels(longSide: Double) -> (center: CGPoint, radius: Double) {
        (CGPoint(x: x * longSide, y: y * longSide), radius * longSide)
    }

    /// Whether `point` (same normalised unit) is inside this spot's disk.
    public func contains(_ point: CGPoint) -> Bool {
        let dx = Double(point.x) - x
        let dy = Double(point.y) - y
        return dx * dx + dy * dy <= radius * radius
    }
}

/// Reads and writes the spot list in `EditState.perImage`.
///
/// **Why `perImage`.** Where a blemish is on one photograph says nothing about
/// the next, so the list must not travel in a `Preset` or a "copy settings" —
/// `Preset.make` and `EditState.applying` both drop / never touch `perImage`,
/// which is exactly the rule `FaceSelection` relies on (ADR-0013). Storing it
/// as metadata inside the shot's edit document also gives the tool undo/redo
/// and persistence through the one history every other edit uses
/// (`EditorModel.commitEditState()`, docs/ADR-0025) with no new file.
///
/// Stored as `[{"x": …, "y": …, "r": …}, …]`, oldest first. Anything
/// unreadable in the JSON is skipped rather than fatal: a malformed entry must
/// not stop the rest of the document from rendering.
public enum BlemishSpots {
    /// The parameter name inside ``RPCore/EditState/perImage``.
    public static let key = "blemishSpots"

    /// Hard cap on how many spots one image may carry. The composite loops over
    /// every spot per pixel, so the cost is linear in this; 256 is far beyond
    /// any real retouch and keeps the worst case bounded.
    public static let maximumCount = 256

    /// Radius bounds, in long-side fractions (0.1 % … 10 % of the long side).
    public static let radiusRange: ClosedRange<Double> = 0.001...0.1

    public static func read(_ state: EditState) -> [BlemishSpot] {
        guard let array = state.perImage[key]?.arrayValue else { return [] }
        var spots: [BlemishSpot] = []
        for entry in array {
            guard let object = entry.objectValue,
                let x = object["x"]?.numberValue, let y = object["y"]?.numberValue,
                let r = object["r"]?.numberValue,
                x.isFinite, y.isFinite, r.isFinite, r > 0
            else { continue }
            spots.append(BlemishSpot(x: x, y: y, radius: r))
            if spots.count == maximumCount { break }
        }
        return spots
    }

    /// Writes `spots` into `state`, *removing* the key when the list is empty so
    /// an untouched document stays empty (`EditState.isDefault`).
    public static func write(_ spots: [BlemishSpot], into state: inout EditState) {
        guard !spots.isEmpty else {
            state.perImage[key] = nil
            return
        }
        state.perImage[key] = .array(
            spots.prefix(maximumCount).map { spot in
                .object([
                    "x": .double(spot.x), "y": .double(spot.y), "r": .double(spot.radius),
                ])
            })
    }

    /// The index of the spot a click at `point` lands on, or `nil`. The most
    /// recently added spot wins where two overlap, because it is the one drawn
    /// on top.
    public static func index(at point: CGPoint, in spots: [BlemishSpot]) -> Int? {
        spots.indices.last { spots[$0].contains(point) }
    }

    /// "Tẩy vết" click semantics: a click on an existing spot removes it, a
    /// click anywhere else adds a new spot of `radius` there. Returns the new
    /// list, or `nil` when nothing changed (the list is full).
    public static func toggling(
        at point: CGPoint, radius: Double, in spots: [BlemishSpot]
    ) -> [BlemishSpot]? {
        var result = spots
        if let hit = index(at: point, in: spots) {
            result.remove(at: hit)
            return result
        }
        guard spots.count < maximumCount, point.x.isFinite, point.y.isFinite else { return nil }
        let r = min(radiusRange.upperBound, max(radiusRange.lowerBound, radius))
        result.append(BlemishSpot(x: Double(point.x), y: Double(point.y), radius: r))
        return result
    }
}
