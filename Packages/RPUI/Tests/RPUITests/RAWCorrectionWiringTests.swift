import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// Which photos' corrections go into the RAW (docs/ADR-0033). The files are
/// PNGs named `.arw`: only the name decides here, and no other suite uses RAW
/// names on disk, so the process-wide flag does not disturb them.
@MainActor
@Suite("RAW correction marks", .serialized)
struct RAWCorrectionWiringTests {
    private let color = EditState.SectionKey.color

    /// Two RAW photos and a PNG.
    private func withProject(_ body: (TempProject, EditorModel, [ShotID]) async throws -> Void)
        async throws
    {
        var temp = try TempProject(shots: 0)
        defer { temp.cleanUp() }
        for name in ["A.arw", "B.arw", "C.png"] {
            let url = temp.root.appendingPathComponent(name)
            // A different size each, so that no two files are duplicates.
            try TempProject.writePNG(at: url, size: 40 + temp.project.shots.count * 10)
            try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
        }
        RPEngineFeatureFlags.rawDevelopment = true
        defer { RPEngineFeatureFlags.rawDevelopment = false }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        try await body(temp, model, temp.project.shots.map(\.id))
    }

    private func old(_ exposure: Double) -> EditState {
        var state = EditState()
        state.setSlider("exposure", in: color, to: exposure)
        return state
    }

    @Test("A slider marks a RAW photo, not a PNG, and a reset leaves nothing behind")
    func slider() async throws {
        try await withProject { temp, model, ids in
            await model.select(shotID: ids[0])
            model.setSlider("exposure", in: color, to: 0)
            model.setSlider("exposure", in: color, to: 12)
            await model.commitEditState()
            let saved1 = try temp.store.loadEditState(for: ids[0])
            #expect(saved1.correctsInRAW)
            model.setSlider("contrast", in: color, to: 12)
            #expect(model.activeEditState.correctsInRAW)
            await model.undo()
            model.resetAllSliders()
            #expect(model.activeEditState.isDefault)

            await model.select(shotID: ids[2])
            model.setSlider("exposure", in: color, to: 12)
            #expect(!model.activeEditState.correctsInRAW)
        }
    }

    @Test("A photo corrected before keeps its way when adjusted, undo included")
    func oldPhoto() async throws {
        try await withProject { temp, model, ids in
            try temp.store.saveEditState(old(20), for: ids[1])
            await model.select(shotID: ids[1])
            model.setSlider("exposure", in: color, to: 30)
            await model.commitEditState()
            let saved2 = try temp.store.loadEditState(for: ids[1])
            #expect(!saved2.correctsInRAW)
            await model.autoWhiteBalance()
            await model.undo()
            #expect(!model.activeEditState.correctsInRAW)
        }
    }

    @Test("Pasted corrections are applied the way the source applies them")
    func paste() async throws {
        try await withProject { temp, model, ids in
            // From an old photo: the target must look like it.
            try temp.store.saveEditState(old(20), for: ids[1])
            await model.copySettings(from: ids[1])
            await model.pasteSettings(to: [ids[0], ids[2]])
            let saved3 = try temp.store.loadEditState(for: ids[0])
            #expect(saved3 == old(20))
            let saved4 = try temp.store.loadEditState(for: ids[2])
            #expect(saved4 == old(20))

            // From a new one onto the old, same numbers or not.
            var new = old(20)
            new.correctsInRAW = true
            await model.select(shotID: ids[2])
            try temp.store.saveEditState(new, for: ids[0])
            await model.copySettings(from: ids[0])
            await model.pasteSettings(to: [ids[1], ids[2]])
            let saved5 = try temp.store.loadEditState(for: ids[1])
            #expect(saved5 == new)
            let saved6 = try temp.store.loadEditState(for: ids[2])
            #expect(!saved6.correctsInRAW)

            // Keeping the target's own correction keeps its way too.
            try temp.store.saveEditState(old(35), for: ids[1])
            await model.pasteSettings(to: [ids[1]], keepingCorrection: true)
            let saved7 = try temp.store.loadEditState(for: ids[1])
            #expect(saved7 == old(35))
        }
    }
}
