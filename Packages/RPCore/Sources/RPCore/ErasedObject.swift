import CoreGraphics
import Foundation

/// Something taken out of the photo (docs/ADR-0066). Only its edge is kept: what stands in
/// its place is worked out from the photo again.
public struct ErasedObject: Hashable, Sendable, Identifiable {
    public var id: String
    /// Closed lines, 0–1 across and down.
    public var outline: [[CGPoint]]

    public init(id: String = UUID().uuidString, outline: [[CGPoint]]) {
        self.id = id
        self.outline = outline
    }
}

extension EditState {
    public static let mostErasedObjects = 24
    private static let erasedKey = "erasedObjects"

    /// In the order they were deleted; each is filled from what the ones before it left.
    /// Bound to this photo, so neither a preset nor a paste carries them.
    public var erasedObjects: [ErasedObject] {
        get {
            guard case .array(let items)? = perImage[Self.erasedKey] else { return [] }
            return items.prefix(Self.mostErasedObjects).compactMap {
                guard case .object(let object) = $0, let id = object["id"]?.stringValue else {
                    return nil
                }
                let outline = OutlineJSON.lines(object["outline"])
                return outline.isEmpty ? nil : ErasedObject(id: id, outline: outline)
            }
        }
        set {
            perImage[Self.erasedKey] =
                newValue.isEmpty
                ? nil
                : .array(
                    newValue.prefix(Self.mostErasedObjects).map {
                        .object(["id": .string($0.id), "outline": OutlineJSON.json($0.outline)])
                    })
        }
    }
}
