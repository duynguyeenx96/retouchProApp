import CoreGraphics
import Foundation
import Testing

@testable import RPCore

/// The document half of "Xoá vật thể" (docs/ADR-0066).
@Suite("Deleted objects in the document")
struct ErasedObjectTests {
    static let triangle = [[CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.5, y: 0.5)]]

    @Test("The list comes back from disk in its order, and an empty one leaves nothing behind")
    func roundTrip() throws {
        var state = EditState()
        state.erasedObjects = [
            ErasedObject(id: "a", outline: Self.triangle),
            ErasedObject(id: "b", outline: Self.triangle + Self.triangle),
        ]
        let back = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(state))
        #expect(back.erasedObjects == state.erasedObjects)
        #expect(!back.isDefault)
        state.erasedObjects = []
        #expect(state.isDefault)
    }

    @Test("What was deleted from one photo is not deleted from another by a preset")
    func staysWithItsPhoto() {
        var state = EditState()
        state.setSlider("exposure", in: "color", to: 20)
        state.erasedObjects = [ErasedObject(id: "a", outline: Self.triangle)]
        let preset = Preset(name: "x", from: state)
        var other = EditState()
        other.erasedObjects = [ErasedObject(id: "b", outline: Self.triangle)]
        let applied = other.applying(preset)
        #expect(applied.erasedObjects.map(\.id) == ["b"])
        #expect(applied.slider("exposure", in: "color") == 20)
    }

    @Test("No more than the limit is kept, and an entry without an edge is no object")
    func limits() {
        var state = EditState()
        state.erasedObjects = (0..<40).map { ErasedObject(id: "\($0)", outline: Self.triangle) }
        #expect(state.erasedObjects.count == EditState.mostErasedObjects)
        state.erasedObjects = [ErasedObject(id: "x", outline: [])]
        #expect(state.erasedObjects.isEmpty)
    }
}
