import Foundation
import Testing

@testable import RPCore

/// The eye in a panel's header (docs/ADR-0046).
@Suite("Groups switched off")
struct HiddenGroupsTests {
    private static func edited() -> EditState {
        var state = EditState()
        state.setSlider("exposure", in: "color", to: 20)
        state.setSlider("teethWhiten", in: "eyesTeeth", to: 30)
        state.setSlider("eyeBright", in: "eyesTeeth", to: 40)
        state.perImage["blemishAuto"] = .string("found")
        state.setLook(Preset(name: "Phim", sections: ["color": EditSection(sliders: ["contrast": 10])]))
        return state
    }

    @Test("What is off is left out of the picture and stays in the document")
    func visible() throws {
        let whole = Self.edited()
        var state = whole
        #expect(state.visible == state)
        state.hide("teeth", ["eyesTeeth.teethWhiten"])
        state.hide("color", ["color", "look"])
        state.hide("acne", ["perImage.blemishAuto"])
        state.hide("smooth", [EditState.skinPaint])

        let seen = state.visible
        #expect(seen.slider("teethWhiten", in: "eyesTeeth") == 0)
        #expect(seen.slider("eyeBright", in: "eyesTeeth") == 40)
        #expect(seen.slider("exposure", in: "color") == 0 && !seen.hasLook)
        #expect(seen.perImage["blemishAuto"] == nil)
        #expect(seen.hides(EditState.skinPaint))
        #expect(seen.visible == seen)

        let back = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(state))
        #expect(back == state && back.isHidden("teeth"))
        for group in ["teeth", "color", "acne", "smooth"] { state.show(group) }
        #expect(state == whole)
    }

    @Test("Moving a slider of a group that is off switches that group on, and no other")
    func touching() {
        var state = Self.edited()
        state.hide("teeth", ["eyesTeeth.teethWhiten"])
        state.hide("eyes", ["eyesTeeth.eyeBright"])
        state.hide("color", ["color", "look"])
        var touched = state
        touched.showGroup(hiding: "teethWhiten", in: "eyesTeeth")
        #expect(Set(touched.hiddenGroups.keys) == ["eyes", "color"])

        var changed = state
        changed.lookAmount = 40
        changed = changed.showingGroups(changedSince: state)
        #expect(Set(changed.hiddenGroups.keys) == ["eyes", "teeth"])
        #expect(state.showingGroups(changedSince: state) == state)
        // Switching a group off is not touching it.
        #expect(state.showingGroups(changedSince: Self.edited()) == state)
    }

    @Test("A paste does not carry what is only about one photo")
    func pasting() {
        var source = Self.edited()
        source.hide("acne", ["perImage.blemishAuto"])
        source.hide("color", ["color", "look"])
        var target = EditState()
        #expect(
            Set(source.keepingPhotoOnlyHiddenGroups(of: target).hiddenGroups.keys) == ["color"])
        target.hide("acne", ["perImage.blemishAuto"])
        source.show("acne")
        #expect(
            Set(source.keepingPhotoOnlyHiddenGroups(of: target).hiddenGroups.keys)
                == ["color", "acne"])
    }

    @Test("A preset made from the photo is what the photo looks like")
    func presets() {
        var state = Self.edited()
        state.hide("teeth", ["eyesTeeth.teethWhiten"])
        let made = Preset(name: "Mới", from: state.flattenedForPreset)
        #expect(made.sections["hidden"] == nil)
        #expect(made.sections["eyesTeeth"]?.values.keys.sorted() == ["eyeBright"])
    }
}
