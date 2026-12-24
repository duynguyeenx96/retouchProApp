import Foundation
import SwiftUI
import Testing

import RPCore
import RPEngine
@testable import RPUI

#if os(macOS)
    import AppKit
#endif

/// Working on many photos at once: a preset onto the selection, taking a whole
/// batch back, what the thumbnails ask for, and culling.
@MainActor
@Suite("Batch actions and culling")
struct BatchActionTests {
    private let color = EditState.SectionKey.color

    private func open(shots: Int = 3) async throws -> (TempProject, EditorModel, [ShotID]) {
        let temp = try TempProject(shots: shots)
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        return (temp, model, temp.project.shots.map(\.id))
    }

    private func look(_ exposure: Double) -> Preset {
        var state = EditState()
        state.setSlider("exposure", in: EditState.SectionKey.color, to: exposure)
        var preset = Preset(name: "Look \(Int(exposure))", from: state)
        preset.group = "Looks"
        return preset
    }

    private func exposure(_ temp: TempProject, _ id: ShotID) throws -> Double {
        try temp.store.loadEditState(for: id).slider("exposure", in: color)
    }

    private func lookExposure(_ temp: TempProject, _ id: ShotID) throws -> Double {
        try temp.store.loadEditState(for: id).scaledLook.slider("exposure")
    }

    // MARK: - Whole-batch undo

    @Test("Undoing a paste restores every photo, and redo brings it back")
    func undoAndRedoPaste() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        var earlier = EditState()
        earlier.setSlider("contrast", in: color, to: 12)
        try temp.store.saveEditState(earlier, for: ids[2])

        model.setSlider("exposure", in: color, to: 30)
        await model.commitEditState()
        await model.copySettingsFromActiveShot()
        await model.selectAllShots()
        await model.pasteSettingsIntoSelection()
        #expect(try exposure(temp, ids[1]) == 30)
        #expect(model.lastBatchEdit?.changes.count == 2, "the source itself did not change")

        await model.undoLastBatch()
        #expect(try temp.store.loadEditState(for: ids[1]).isDefault)
        #expect(try temp.store.loadEditState(for: ids[2]) == earlier)
        #expect(try exposure(temp, ids[0]) == 30)
        #expect(model.lastBatchEdit == nil)
        // The photo's own step was consumed, not stacked on top.
        #expect(try temp.store.loadShotHistory(for: ids[1]).undoSteps.isEmpty)
        #expect(try temp.store.loadShotHistory(for: ids[1]).redoSteps.count == 1)

        await model.redoLastBatch()
        #expect(try exposure(temp, ids[1]) == 30)
        #expect(try exposure(temp, ids[2]) == 30)
        #expect(model.nextBatchRedo == nil)
    }

    @Test("A photo edited after the batch keeps its later work")
    func laterWorkSurvives() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        await model.selectAllShots()
        await model.applyPresetToSelection(look(40))
        #expect(model.lastBatchEdit?.changes.count == 3)

        await model.select(shotID: ids[1])
        model.setSlider("contrast", in: color, to: 5)
        await model.commitEditState()
        await model.undoLastBatch()

        #expect(try lookExposure(temp, ids[0]) == 0)
        #expect(try lookExposure(temp, ids[1]) == 40)
        #expect(try lookExposure(temp, ids[2]) == 0)
        #expect(model.lastSettingsMessage?.contains("1 ảnh được giữ nguyên") == true)
    }

    @Test("The open photo's stroke painted after the batch is not what gets undone")
    func strokeAfterBatch() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        await model.selectAllShots()
        await model.applyPresetToSelection(look(40))
        let stroke = BrushStroke(
            radius: 6, hardness: 0.5, flow: 1, mode: .add,
            points: [BrushPoint(location: CGPoint(x: 10, y: 10))])
        model.recordBrushStroke(stroke, maskSize: CGSize(width: 40, height: 40))
        try #require(model.activeStrokes.count == 1)

        await model.undoLastBatch()
        #expect(model.activeEditState.isDefault)
        #expect(model.activeStrokes.count == 1)
        #expect(try lookExposure(temp, ids[2]) == 0)
    }

    @Test("A change to one photo makes no batch record")
    func singleIsNotABatch() async throws {
        let (temp, model, _) = try await open()
        defer { temp.cleanUp() }
        await model.applyPresetToSelection(look(40))
        #expect(model.activeEditState.scaledLook.slider("exposure") == 40)
        #expect(model.lastBatchEdit == nil)
    }

    // MARK: - Preset onto the selection

    @Test("The panel's strength reaches the others, and a second try replaces the first")
    func presetFromPanel() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        var earlier = EditState()
        earlier.setSlider("exposure", in: color, to: 10)
        earlier.setSlider("smooth", in: EditState.SectionKey.skin, to: 25)
        try temp.store.saveEditState(earlier, for: ids[1])

        await model.selectShots([ids[0], ids[1]], adding: false)
        let preset = look(50)
        await model.selectPresetForApply(preset)
        #expect(try lookExposure(temp, ids[1]) == 0, "picking a row is the open photo only")

        await model.applyPresetToSelection(preset, intensity: 100)
        #expect(try lookExposure(temp, ids[1]) == 50)
        #expect(try exposure(temp, ids[1]) == 10, "the photo keeps its own exposure")
        #expect(model.lastBatchEdit?.changes.count == 2, "the open photo belongs to the batch")

        model.setPresetApplyIntensity(50)
        await model.commitPresetApply()
        await model.applyPresetToSelection(preset, intensity: 50)
        #expect(try lookExposure(temp, ids[0]) == 25)
        #expect(try lookExposure(temp, ids[1]) == 25)
        #expect(try exposure(temp, ids[1]) == 10)
        #expect(try temp.store.loadEditState(for: ids[1]).slider("smooth", in: EditState.SectionKey.skin) == 25)
        #expect(try temp.store.loadEditState(for: ids[2]).isDefault, "not selected")

        await model.undoLastBatch()
        await model.undoLastBatch()
        #expect(try temp.store.loadEditState(for: ids[1]) == earlier)
        #expect(model.activeEditState.isDefault)
    }

    @Test("Pasting can leave every photo its own white balance and exposure")
    func pasteKeepingCorrection() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        var earlier = EditState()
        earlier.setSlider("exposure", in: color, to: 10)
        earlier.setSlider("wbTemperature", in: color, to: -15)
        try temp.store.saveEditState(earlier, for: ids[1])
        await model.selectPresetForApply(look(50))
        await model.endPresetApply()
        model.setSlider("exposure", in: color, to: 30)
        model.setSlider("contrast", in: color, to: 8)
        await model.commitEditState()
        await model.copySettingsFromActiveShot()

        await model.pasteSettings(to: [ids[1], ids[2]], keepingCorrection: true)
        let pasted = try temp.store.loadEditState(for: ids[1])
        #expect(pasted.slider("exposure", in: color) == 10)
        #expect(pasted.slider("wbTemperature", in: color) == -15)
        #expect(pasted.slider("contrast", in: color) == 8)
        #expect(pasted.scaledLook.slider("exposure") == 50)
        #expect(try exposure(temp, ids[2]) == 0)
    }

    @Test("The strength set in Màu is saved, down to 0, and taking the look off keeps the rest")
    func lookStrengthFromColourPanel() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        model.setSlider("exposure", in: color, to: 10)
        await model.selectPresetForApply(look(50))
        await model.endPresetApply()

        model.setLookAmount(0)
        await model.commitEditState()
        let saved = try temp.store.loadEditState(for: ids[0])
        #expect(saved.hasLook && saved.lookAmount == 0)
        #expect(saved.scaledLook.isEmpty)

        await model.removeLook()
        #expect(!model.activeEditState.hasLook)
        #expect(model.activeEditState.slider("exposure", in: color) == 10)
    }

    // MARK: - Thumbnails

    @Test("A thumbnail asks for the saved colour, and only the colour")
    func thumbnailRequests() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        let shots = model.shots
        #expect(model.thumbnailRequest(for: shots[1]).editState.isDefault)

        await model.selectAllShots()
        await model.applyPresetToSelection(look(40))
        for shot in model.shots {
            #expect(model.thumbnailRequest(for: shot).editState.scaledLook.slider("exposure") == 40)
        }
        let before = model.thumbnailRequest(for: shots[0])
        model.setSlider("smooth", in: EditState.SectionKey.skin, to: 60)
        await model.commitEditState()
        #expect(model.thumbnailRequest(for: shots[0]) == before, "a skin slider redraws nothing")

        await model.undoLastBatch()
        #expect(model.thumbnailRequest(for: shots[2]).editState.isDefault)
        _ = ids
    }

    // MARK: - Culling

    @Test("Ratings and flags land on every target and reach the manifest")
    func rateMany() async throws {
        let (temp, model, ids) = try await open()
        defer { temp.cleanUp() }
        await model.setRating(4, for: [ids[0], ids[2]])
        await model.setFlag(.reject, for: [ids[1]])
        let saved = try temp.reloadedProject()
        #expect(saved.shots.map(\.rating) == [4, 0, 4])
        #expect(saved.shots.map(\.flag) == [.unflagged, .reject, .unflagged])
        let rejects = LibraryFiltering.apply(
            model.shots, filter: .all, search: "", flag: .reject, edited: { _ in false })
        #expect(rejects.map(\.id) == [ids[1]])
    }

    @Test("Arrows walk the visible photos, also from one the filter has just hidden")
    func arrows() async throws {
        let (temp, model, ids) = try await open(shots: 5)
        defer { temp.cleanUp() }
        let shots = model.shots
        await model.select(shotID: ids[2])
        let visible = [shots[0], shots[1], shots[3], shots[4]]
        await model.selectShot(offsetBy: 1, in: visible)
        #expect(model.activeShot?.id == ids[3])
        await model.select(shotID: ids[2])
        await model.selectShot(offsetBy: -1, in: visible)
        #expect(model.activeShot?.id == ids[1])
        await model.selectShot(offsetBy: 5, in: visible)
        #expect(model.activeShot?.id == ids[4], "stops at the end")
        await model.selectShot(offsetBy: 1, in: [])
        #expect(model.activeShot?.id == ids[4])
    }

    @Test("Keys typed faster than they are carried out each land on the right photo")
    func fastKeys() async throws {
        let (temp, model, _) = try await open(shots: 5)
        defer { temp.cleanUp() }
        let keys: [EditorKey] = [
            .flag(.pick), .move(1), .rate(3), .move(1), .flag(.reject), .move(1), .move(1),
            .flag(.pick), .move(-1), .rate(5),
        ]
        for key in keys {
            _ = model.handle(
                key, targets: { model.activeShot.map { [$0.id] } ?? [] },
                visible: { model.shots })
        }
        await model.keyTask?.value
        let saved = try temp.reloadedProject().shots
        #expect(saved.map(\.flag) == [.pick, .unflagged, .reject, .unflagged, .pick])
        #expect(saved.map(\.rating) == [0, 3, 0, 5, 0])
    }

    @Test("⌘A takes what is on screen and keeps the open photo open; ⌘D goes back to it")
    func selectingByKey() async throws {
        let (temp, model, _) = try await open(shots: 4)
        defer { temp.cleanUp() }
        let open = try #require(model.activeShot?.id)
        func press(_ key: EditorKey) async {
            _ = model.handle(key, targets: { [] }, visible: { Array(model.shots.prefix(3)) })
            await model.keyTask?.value
        }
        await press(.selectAll)
        #expect(model.selection.selectedShotIDs == Set(model.shots.prefix(3).map(\.id)))
        #expect(model.activeShot?.id == open)
        await press(.selectOne)
        #expect(model.selection.selectedShotIDs == [open])
    }

    #if os(macOS)
        @Test("Keys map the way Lightroom's do, and modified letters stay free")
        func keys() {
            #expect(EditorKey(characters: "3", modifiers: []) == .rate(3))
            #expect(EditorKey(characters: "6", modifiers: []) == nil)
            #expect(EditorKey(characters: "p", modifiers: []) == .flag(.pick))
            #expect(EditorKey(characters: "X", modifiers: .capsLock) == .flag(.reject))
            #expect(EditorKey(characters: "x", modifiers: .command) == nil)
            #expect(EditorKey(characters: "\t", modifiers: []) == .panels)
            #expect(EditorKey(characters: "q", modifiers: []) == .retouch)
            #expect(EditorKey(characters: "q", modifiers: .command) == nil)
            #expect(EditorKey(characters: "\u{7f}", modifiers: []) == .delete)
            #expect(EditorKey(characters: "a", modifiers: .command) == .selectAll)
            #expect(EditorKey(characters: "a", modifiers: []) == nil)
            #expect(EditorKey(characters: "d", modifiers: .command) == .selectOne)
            #expect(EditorKey(characters: "u", modifiers: .command) == .auto)
            #expect(EditorKey(characters: "u", modifiers: []) != .auto)
            #expect(EditorKey(characters: "z", modifiers: .command) == .undo)
            #expect(EditorKey(characters: "z", modifiers: [.command, .shift]) == .redo)
            #expect(EditorKey(characters: "z", modifiers: [.command, .option]) == .undoBatch)
            let right = String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)
            #expect(
                EditorKey(characters: right, modifiers: [.function, .numericPad]) == .move(1))
        }

        /// 2026-12-23: every photo from one camera has the same pixel size, so
        /// nothing refitted the viewport that opening a photo had just reset.
        @Test("Opening another photo of the same size keeps the canvas fitted")
        func canvasRefits() async throws {
            var temp = try TempProject(shots: 0)
            defer { temp.cleanUp() }
            for index in 0..<2 {
                let url = try TempProject.writePNG(
                    at: temp.root.appendingPathComponent("BIG\(index).png"), size: 1600)
                try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
            }
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            let host = NSHostingView(
                rootView: CanvasView(model: model, cache: PreviewImageCache())
                    .frame(width: 400, height: 400))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 400, height: 400), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil }

            func waitUntilFitted() async throws -> Bool {
                for _ in 0..<100 {
                    host.layoutSubtreeIfNeeded()
                    if model.viewport.zoom < 0.3 { return true }
                    try await Task.sleep(for: .milliseconds(30))
                }
                return false
            }
            try #require(await waitUntilFitted())
            await model.selectNextShot()
            #expect(try await waitUntilFitted())
        }
    #endif
}
