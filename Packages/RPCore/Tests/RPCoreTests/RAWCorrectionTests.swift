import Foundation
import Testing

@testable import RPCore

@Suite("Which photos are corrected in the RAW")
struct RAWCorrectionTests {
    private func state(_ exposure: Double, inRAW: Bool = false) -> EditState {
        var state = EditState()
        state.setSlider("exposure", in: EditState.SectionKey.color, to: exposure)
        state.correctsInRAW = inRAW
        return state
    }

    @Test("A first correction goes into the RAW")
    func first() {
        #expect(state(20).markingRAWCorrection(after: EditState()).correctsInRAW)
        #expect(state(30).markingRAWCorrection(after: state(20, inRAW: true)).correctsInRAW)
    }

    @Test("A photo corrected before stays the way it was, until its correction is replaced")
    func old() {
        #expect(!state(30).markingRAWCorrection(after: state(20)).correctsInRAW)
        #expect(!state(20).markingRAWCorrection(after: state(20), replacing: true).correctsInRAW)
        #expect(state(30).markingRAWCorrection(after: state(20), replacing: true).correctsInRAW)
    }

    @Test("Passing through zero in a drag does not lose the mark; ending there does")
    func zero() {
        let before = state(20, inRAW: true)
        let atZero = state(0).markingRAWCorrection(after: before)
        #expect(atZero.isDefault)
        var beyond = atZero
        beyond.setSlider("exposure", in: EditState.SectionKey.color, to: -5)
        #expect(beyond.markingRAWCorrection(after: before).correctsInRAW)
    }

    @Test("The mark survives the file")
    func coding() throws {
        let data = try JSONEncoder().encode(state(20, inRAW: true))
        #expect(try JSONDecoder().decode(EditState.self, from: data).correctsInRAW)
    }
}
