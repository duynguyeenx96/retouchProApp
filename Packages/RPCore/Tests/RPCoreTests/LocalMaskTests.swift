import CoreGraphics
import Foundation
import Testing

@testable import RPCore

/// The document half of "Mask" (docs/ADR-0065).
@Suite("Local masks in the document")
struct LocalMaskTests {
    static let full = LocalMask(
        id: "a", name: "Cô dâu",
        parts: [
            MaskPart(.faceSkin, person: 1, place: CGPoint(x: 0.25, y: 0.5)),
            MaskPart(.object, outline: [[.zero, CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 0.5)]]),
            MaskPart(.hair, removes: true),
        ],
        isInverted: true, isOn: false, amount: 40,
        values: EditSection(sliders: ["exposure": -30, "wbTint": 12], in: "color"))

    @Test("A mask comes back from disk as it was, and an empty list leaves nothing behind")
    func roundTrip() throws {
        var state = EditState()
        state.localMasks = [Self.full, LocalMask(id: "b", parts: [MaskPart(.background)])]
        let back = try JSONDecoder().decode(
            EditState.self, from: JSONEncoder().encode(state))
        #expect(back.localMasks == state.localMasks)
        #expect(back.localMasks.first == Self.full)
        state.localMasks = []
        #expect(state[section: EditState.SectionKey.localMasks].isEmpty)
    }

    @Test("A mask with a part this build does not know is left out, not misread")
    func newerPart() throws {
        var state = EditState()
        state.localMasks = [Self.full]
        let json = try #require(
            String(data: JSONEncoder().encode(state), encoding: .utf8)
        ).replacingOccurrences(of: "\"faceSkin\"", with: "\"sky\"")
        let back = try JSONDecoder().decode(EditState.self, from: Data(json.utf8))
        #expect(back.localMasks.isEmpty)
    }

    @Test("Another photo gets the people, not where they stood nor what was drawn")
    func anotherPhoto() throws {
        let copy = try #require(Self.full.forAnotherPhoto)
        #expect(copy.parts.map(\.kind) == [.faceSkin, .hair])
        #expect(copy.parts.allSatisfy { $0.place == nil } && copy.values == Self.full.values)
        #expect(LocalMask(parts: [MaskPart(.brush)]).forAnotherPhoto == nil)
        // Nothing is left to take the hair from.
        #expect(
            LocalMask(parts: [MaskPart(.brush), MaskPart(.hair, removes: true)])
                .forAnotherPhoto == nil)
    }

    @Test("A mask is one person's only when every part is")
    func onlyPerson() {
        #expect(LocalMask(parts: [MaskPart(.hair, person: 2), MaskPart(.lips, person: 2)]).onlyPerson == 2)
        #expect(LocalMask(parts: [MaskPart(.hair, person: 2), MaskPart(.lips, person: 1)]).onlyPerson == nil)
        #expect(LocalMask(parts: [MaskPart(.hair)]).onlyPerson == nil)
        #expect(LocalMask(parts: [MaskPart(.background)]).onlyPerson == nil)
    }

    @Test("A stroke remembers its mask; a preset takes no mask along")
    func strokesAndPresets() throws {
        var stroke = ManualMaskStroke(
            radius: 0.1, hardness: 0.5, flow: 1, mode: .add, points: [], target: .region)
        stroke.maskID = "a"
        let back = try JSONDecoder().decode(
            ManualMaskStroke.self, from: JSONEncoder().encode(stroke))
        #expect(back.maskID == "a" && back.target == .region)
        #expect([stroke].correcting("a").count == 1 && [stroke].correcting("b").isEmpty)
        var state = EditState()
        state.localMasks = [Self.full]
        #expect(state.flattenedForPreset.localMasks.isEmpty)
    }
}
