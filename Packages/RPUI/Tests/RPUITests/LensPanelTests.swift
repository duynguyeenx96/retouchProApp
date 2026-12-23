import CoreGraphics
import Foundation
import RPCore
import RPEngine
import Testing

@testable import RPUI

/// "Ống kính" in the editor (docs/ADR-0043).
@MainActor
@Suite("Lens panel")
struct LensPanelTests {
    private let lens = EditState.SectionKey.lens
    private static let raw = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Research/data/DSC05123.ARW")

    @Test("Reset, copy and the thumbnails know the lens; the canvas graph skips its bend")
    func wiring() async throws {
        let temp = try TempProject(shots: 3)
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let ids = temp.project.shots.map(\.id)
        model.setToggle(LensSettings.Key.profile, in: lens, to: true)
        model.setSlider(LensSettings.Key.distortion, in: lens, to: -30)
        await model.commitEditState()
        let edited = model.activeEditState
        #expect(EditorModel.colourOnly(edited)?.sections[lens] == edited.sections[lens])

        await model.copySettingsFromActiveShot()
        await model.pasteSettings(to: [ids[1]])
        let pasted = try temp.store.loadEditState(for: ids[1])
        #expect(LensSettings(pasted).usesProfile && LensSettings(pasted).distortion == -30)

        let panel = try #require(SliderPanelLayout.section(forKey: lens))
        #expect(panel.activeParameterCount(in: edited) == 2)
        model.resetSection(panel)
        #expect(model.activeEditState.isDefault)
        await model.commitEditState()
    }

    @Test("On a selection, the profile goes only to photos that carry one, in one undo")
    func batch() async throws {
        guard FileManager.default.fileExists(atPath: Self.raw.path) else { return }
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        var project = temp.project
        for name in ["DSC05123.ARW", "DSC05239.ARW"] {
            try temp.store.addShot(
                copyingOriginalAt: Self.raw.deletingLastPathComponent().appendingPathComponent(name),
                into: &project)
        }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let ids = model.project.shots.map(\.id)
        try #require(ids.count == 3)
        await model.useLensProfile(on: ids)
        #expect(try temp.store.loadEditState(for: ids[0]).isDefault)
        for id in ids.dropFirst() {
            #expect(LensSettings(try temp.store.loadEditState(for: id)).usesProfile)
        }
        #expect(model.lensMessage == "Đã bật hồ sơ ống kính cho 2 ảnh. 1 ảnh không kèm hồ sơ.")
        await model.undoLastBatch()
        for id in ids { #expect(try temp.store.loadEditState(for: id).isDefault) }
    }
}
