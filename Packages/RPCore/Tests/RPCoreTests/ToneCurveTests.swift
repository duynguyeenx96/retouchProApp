import Foundation
import Testing

@testable import RPCore

@Suite("Tone curves and zone tints in a colour section")
struct ToneCurveTests {
    private let curve = ToneCurve([.init(0, 20), .init(70, 50), .init(180, 205), .init(255, 235)])

    @Test("Passes through its points, never overshoots, and is flat outside them")
    func evaluation() {
        for point in curve.points { #expect(abs(curve.value(at: point.x) - point.y) < 1e-9) }
        let values = curve.values(at: (0...255).map(Double.init))
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.allSatisfy { (20...235).contains($0) })
        let inner = ToneCurve([.init(50, 80), .init(200, 180)])
        #expect(inner.value(at: 10) == 80 && inner.value(at: 250) == 180)
        for x in stride(from: 0.0, through: 255, by: 5) {
            #expect(abs(ToneCurve.identity.value(at: x) - x) < 1e-9)
        }
    }

    @Test("Bad points are cleaned, and nothing usable is the straight line")
    func cleaning() {
        let messy = ToneCurve([.init(300, 300), .init(10, -5), .init(10.2, 90), .init(.nan, 3)])
        #expect(messy.points == [.init(10, 0), .init(255, 255)])
        #expect(ToneCurve([.init(4, 4)]).isIdentity)
        #expect(ToneCurve(JSONValue.string("x")) == nil)
        #expect(ToneCurve(JSONValue.array([.array([.number(1), .number(2)])])) == nil)
    }

    @Test("Editing keeps the order of the points and the two ends")
    func editing() {
        var edited = ToneCurve.identity
        let index = edited.insertPoint(at: 100)
        #expect(edited.points == [.init(0, 0), .init(100, 100), .init(255, 255)])
        #expect(edited.insertPoint(at: 102) == index, "a click next to a point takes it")
        edited.movePoint(index, to: .init(400, 130))
        #expect(edited.points[1] == .init(254, 130))
        edited.removePoint(0)
        #expect(edited.points.count == 3)
        edited.removePoint(1)
        #expect(edited.isIdentity)
        var section = EditSection()
        section.setToneCurve(curve, .red)
        #expect(section.toneCurve(.red) == curve)
        section.setToneCurve(.identity, .red)
        #expect(section.isEmpty)
    }

    @Test("A preset's strength scales curves and tints, not their hue or balance")
    func strength() throws {
        var section = EditSection(values: [
            "gradeShadowHue": .number(200), "gradeShadowSat": .number(40),
            "gradeBalance": .number(-30), "whites": .number(-60),
        ])
        section.setToneCurve(curve, .rgb)
        var state = EditState()
        state.setLook(Preset(name: "p", sections: [EditState.SectionKey.color: section]), amount: 50)
        let half = state.scaledLook
        #expect(half.slider("gradeShadowHue") == 200 && half.slider("gradeBalance") == -30)
        #expect(half.slider("gradeShadowSat") == 20 && half.slider("whites") == -30)
        #expect(half.toneCurve(.rgb)?.points.first == .init(0, 10))
        state.lookAmount = 0
        #expect(state.scaledLook.toneCurve(.rgb) == nil)
        // …and the document survives a save.
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(EditState.self, from: data) == state)
    }

    @Test("Saving a preset from both layers joins their curves and mixes their tints")
    func flattening() throws {
        var look = EditSection(values: [
            "gradeGlobalHue": .number(350), "gradeGlobalSat": .number(20),
        ])
        look.setToneCurve(curve, .rgb)
        let own = ToneCurve([.init(0, 0), .init(128, 160), .init(255, 255)])
        var state = EditState()
        state.setLook(Preset(name: "p", sections: [EditState.SectionKey.color: look]))
        state[section: EditState.SectionKey.color] = EditSection(values: [
            "gradeGlobalHue": .number(10), "gradeGlobalSat": .number(20), "toneCurveRed": own.json,
            "toneCurve": own.json,
        ])
        let flat = state.flattenedForPreset[section: EditState.SectionKey.color]
        #expect(flat.slider("gradeGlobalHue") == 0, "350° and 10° meet at red, not at 180°")
        #expect(flat.slider("gradeGlobalSat") == 39)
        #expect(flat.toneCurve(.red) == own)
        let joined = try #require(flat.toneCurve(.rgb))
        for x in stride(from: 0.0, through: 255, by: 3) {
            #expect(abs(joined.value(at: x) - curve.value(at: own.value(at: x))) < 1)
        }
    }

    @Test("A preset's white balance starts from the photo's own, and what comes after is on top")
    func presetWhiteBalanceAnchor() {
        let color = EditState.SectionKey.color
        func preset(_ name: String, kelvin: Double) -> Preset {
            Preset(
                name: name,
                sections: [color: EditSection(values: ["presetKelvin": .number(kelvin), "contrast": 20])])
        }
        let film = preset("Phim", kelvin: 4700)
        var state = EditState()
        state.setSlider("wbTemperature", in: color, to: 12)
        state.setLook(film)
        #expect(state.lookAnchor.temperature == 12 && state.correctionAfterLook.temperature == 0)
        state.setSlider("wbTemperature", in: color, to: 20)
        #expect(state.correctionAfterLook.temperature == 8)
        // Dragging the preset's strength is no new start; another preset is.
        state.setLook(film, amount: 40)
        #expect(state.correctionAfterLook.temperature == 8)
        #expect(state.scaledLook.slider("presetKelvin") == 4700, "a place is not an amount")
        state.setLook(preset("Khác", kelvin: 6000))
        #expect(state.correctionAfterLook.temperature == 0)
        state.anchorLook(moved: (5, 0))
        #expect(state.correctionAfterLook.temperature == 5)
        state.setLook(preset("Không có", kelvin: 0))
        #expect(state.lookAnchor.temperature == 0)
        state.removeLook()
        #expect(state.correctionAfterLook.temperature == 0)
    }
}
