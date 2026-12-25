import Foundation
import SwiftUI
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// The preset library screen's model layer (docs/PLAN.md §Phase 3): what the
/// three tabs contain, and what applying / arming a preset does to the project
/// on disk.
///
/// Every test gives ``PresetLibraryModel`` its own temporary root instead of the
/// real Application Support one, so a test run cannot see — or add to — the
/// presets on the machine it runs on.
@MainActor
@Suite("Preset library")
struct PresetLibraryTests {
    private func makeLibrary(_ temp: TemporaryLibraryRoot, kind: PresetLibraryKind = .templates)
        -> PresetLibraryModel
    {
        PresetLibraryModel(kind: kind, store: PresetLibraryStore(rootURL: temp.url))
    }

    /// A scratch root for the "Của tôi" store.
    final class TemporaryLibraryRoot {
        let url: URL
        init() throws {
            url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("rpui-presets-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Tabs

    @Test("'Nổi bật' is the bundled list, and it is not empty in this build")
    func featuredTabIsTheBundledList() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()

        #expect(library.tab == .featured)
        #expect(library.visiblePresets.map(\.id) == BuiltInPresets.templates.map(\.id))
        #expect(library.emptyMessage == nil)

        library.kind = .looks
        #expect(library.visiblePresets.map(\.name).first == "Gốc")
        #expect(library.visiblePresets.count == 5)
    }

    @Test("'Của tôi' is empty until something is saved, and says why")
    func mineStartsEmpty() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()
        library.tab = .mine

        #expect(library.visiblePresets.isEmpty)
        #expect(library.emptyMessage?.contains("Chưa có preset nào") == true)
    }

    @Test("A saved preset lands in 'Của tôi' and survives a reload of the same root")
    func savingPersistsAcrossReload() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()

        var state = EditState()
        state.setSlider("smooth", in: EditState.SectionKey.skin, to: 35)
        state.setSlider("exposure", in: EditState.SectionKey.color, to: 10)
        state.perImage["selectedFace"] = 2

        let saved = try #require(library.savePreset(named: "Buổi chụp A", from: state))
        #expect(library.tab == .mine)
        #expect(library.visiblePresets.map(\.id) == [saved.id])
        #expect(saved.group == "Mẫu")
        #expect(saved.sections[EditState.SectionKey.skin]?.slider("smooth") == 35)

        // A second model over the same root is what a relaunch looks like.
        let reopened = makeLibrary(temp)
        await reopened.reload()
        reopened.tab = .mine
        #expect(reopened.visiblePresets.map(\.name) == ["Buổi chụp A"])
    }

    @Test("A preset saved from the Looks picker is colour-only")
    func looksAreSavedColourOnly() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp, kind: .looks)
        await library.reload()

        var state = EditState()
        state.setSlider("smooth", in: EditState.SectionKey.skin, to: 35)
        state.setSlider("contrast", in: EditState.SectionKey.color, to: 10)

        let saved = try #require(library.savePreset(named: "Look A", from: state))
        #expect(saved.carriedSectionNames == [EditState.SectionKey.color])
        #expect(saved.group == "Looks")

        // …and it shows up under Looks, not under Mẫu.
        library.kind = .templates
        library.tab = .mine
        #expect(library.visiblePresets.isEmpty)
        library.kind = .looks
        #expect(library.visiblePresets.map(\.id) == [saved.id])
    }

    @Test("A favourite can be a built-in preset, and persists across a reload")
    func favoritesIncludeBuiltIns() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()

        let builtIn = BuiltInPresets.templates[2]
        library.toggleFavorite(builtIn)
        #expect(library.isFavorite(builtIn))

        library.tab = .favorites
        #expect(library.visiblePresets.map(\.id) == [builtIn.id])

        let reopened = makeLibrary(temp)
        await reopened.reload()
        #expect(reopened.isFavorite(builtIn))

        reopened.toggleFavorite(builtIn)
        #expect(!reopened.isFavorite(builtIn))
        reopened.tab = .favorites
        #expect(reopened.visiblePresets.isEmpty)
        #expect(reopened.emptyMessage == "Chưa đánh dấu preset nào.")
    }

    @Test("Deleting removes one of the user's presets but never a built-in")
    func deleteOnlyTouchesUserPresets() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()

        let saved = try #require(library.savePreset(named: "Tạm", from: EditState()))
        library.delete(saved)
        #expect(library.mineForKind.isEmpty)

        let builtIn = BuiltInPresets.templates[0]
        library.delete(builtIn)
        #expect(BuiltInPresets.templates.contains { $0.id == builtIn.id })
        #expect(library.lastErrorMessage == nil)
    }

    @Test("The default name does not repeat itself")
    func defaultNames() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()

        #expect(library.defaultPresetName() == "Mẫu 1")
        _ = library.savePreset(named: library.defaultPresetName(), from: EditState())
        #expect(library.defaultPresetName() == "Mẫu 2")
    }

    // MARK: - Applying

    @Test("Applying a template to the open photo writes edits/<id>.json")
    func applyToActiveShot() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let preset = BuiltInPresets.templates[0]

        let count = await model.applyPreset(
            preset, replacingSections: PresetLibraryKind.templates.sectionNames)

        #expect(count == 1)
        let target = try #require(model.activeShot?.id)
        let onDisk = try temp.store.loadEditState(for: target)
        #expect(onDisk.scaledLook == preset.sections[EditState.SectionKey.color])
        for name in [EditState.SectionKey.skin, EditState.SectionKey.eyesTeeth] {
            #expect(onDisk.sections[name] == preset.sections[name])
        }
        // The other two are untouched — scope was "this photo".
        for other in temp.project.shots.map(\.id) where other != target {
            #expect(try temp.store.loadEditState(for: other).isDefault)
        }
    }

    @Test("Applying to the whole project writes every shot")
    func applyToAllShots() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let preset = BuiltInPresets.templates[1]

        let count = await model.applyPreset(
            preset, replacingSections: PresetLibraryKind.templates.sectionNames, scope: .allShots)

        #expect(count == 3)
        for id in temp.project.shots.map(\.id) {
            let onDisk = try temp.store.loadEditState(for: id)
            #expect(onDisk.scaledLook == preset.sections[EditState.SectionKey.color])
            #expect(
                onDisk.sections[EditState.SectionKey.skin]
                    == preset.sections[EditState.SectionKey.skin])
        }
    }

    @Test("A Look replaces only colour, leaving skin work on disk untouched")
    func applyingALookKeepsSkin() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        await model.setSlider("smooth", in: EditState.SectionKey.skin, to: 40)
        await model.commitEditState()

        let look = BuiltInPresets.looks[4]  // "Điện ảnh"
        _ = await model.applyPreset(
            look, replacingSections: PresetLibraryKind.looks.sectionNames)

        let target = try #require(model.activeShot?.id)
        let onDisk = try temp.store.loadEditState(for: target)
        #expect(onDisk.slider("smooth", in: EditState.SectionKey.skin) == 40)
        #expect(
            onDisk.scaledLook
                == look.sections[EditState.SectionKey.color])

        // …and "Gốc" (the empty Look) takes the colour back off without
        // disturbing the skin sliders.
        _ = await model.applyPreset(
            BuiltInPresets.looks[0], replacingSections: PresetLibraryKind.looks.sectionNames)
        let reset = try temp.store.loadEditState(for: target)
        #expect(reset[section: EditState.SectionKey.color].isEmpty && !reset.hasLook)
        #expect(reset.slider("smooth", in: EditState.SectionKey.skin) == 40)
    }

    // MARK: - Applying with intensity (2026-09-22, replaces "Áp cho" + "Áp dụng")

    @Test("Picking a preset applies it at full strength and writes it to disk")
    func selectingAppliesAndSaves() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider("smooth", in: EditState.SectionKey.skin, to: 40)
        model.setSlider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color, to: 5)
        await model.commitEditState()
        let look = BuiltInPresets.looks[4]  // "Điện ảnh"

        await model.selectPresetForApply(look)

        #expect(model.presetApply?.presetID == look.id)
        #expect(model.presetApply?.intensity == 100)
        #expect(
            model.activeEditState.scaledLook
                == look.sections[EditState.SectionKey.color])
        // A Look never touches skin, selecting one included.
        #expect(model.slider("smooth", in: EditState.SectionKey.skin) == 40)
        // The 2026-09-23 bug: picking used to be preview-only.
        let onDisk = try temp.store.loadEditState(for: model.activeShot!.id)
        #expect(onDisk == model.activeEditState)
        #expect(model.canUndo)
    }

    @Test("Leaving the preset panel keeps the preset, and the Màu sliders work on top of it")
    func leavingThePanelKeepsThePreset() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let look = BuiltInPresets.looks[4]
        let contrast = try #require(look.sections[EditState.SectionKey.color])
            .slider(ColorSliders.Key.contrast)

        await model.selectPresetForApply(look)
        await model.endPresetApply()

        #expect(model.presetApply == nil)
        #expect(model.activeEditState.scaledLook.slider(ColorSliders.Key.contrast) == contrast)
        #expect(model.activeEditState.lookName == look.name)
        // Fine-tuning on top of the preset in the Màu panel keeps the rest of it.
        model.setSlider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color, to: 12)
        await model.commitEditState()
        let onDisk = try temp.store.loadEditState(for: model.activeShot!.id)
        #expect(onDisk.scaledLook.slider(ColorSliders.Key.contrast) == contrast)
        #expect(onDisk.slider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color) == 12)
    }

    @Test("Undo takes a picked preset back off")
    func undoRemovesThePreset() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color, to: 5)
        await model.commitEditState()
        let before = model.activeEditState

        await model.selectPresetForApply(BuiltInPresets.looks[4])
        await model.undo()

        #expect(model.presetApply == nil)
        #expect(model.activeEditState == before)
        let onDisk = try temp.store.loadEditState(for: model.activeShot!.id)
        #expect(onDisk == before)
    }

    @Test("\"Gốc\" resets colour to neutral even though it carries no data at all")
    func gocResetsColorToNeutral() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color, to: 42)
        await model.commitEditState()
        let goc = BuiltInPresets.looks[0]
        #expect(goc.name == "Gốc")
        #expect(goc.sections.isEmpty)

        await model.selectPresetForApply(goc)

        #expect(model.slider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color) == 0)
    }

    @Test("Strength scales the preset's colour and leaves the photo's own colour alone")
    func intensityScalesTheLook() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider(ColorSliders.Key.exposure, in: EditState.SectionKey.color, to: -20)
        model.setSlider(ColorSliders.Key.wbTemperature, in: EditState.SectionKey.color, to: 30)
        await model.commitEditState()
        let own = model.activeEditState[section: EditState.SectionKey.color]

        await model.selectPresetForApply(BuiltInPresets.looks[4])  // contrast 18
        model.setPresetApplyIntensity(50)

        #expect(model.activeEditState.scaledLook.slider(ColorSliders.Key.contrast) == 9)
        #expect(model.activeEditState[section: EditState.SectionKey.color] == own)
    }

    @Test("Saving a preset takes the look and the grading, not the photo's white balance")
    func savingLeavesTheCorrectionOut() async throws {
        let temp = try TemporaryLibraryRoot()
        let library = makeLibrary(temp)
        await library.reload()
        var state = EditState()
        state.setLook(BuiltInPresets.looks[4], amount: 50)
        state.setSlider("wbTemperature", in: EditState.SectionKey.color, to: 40)
        state.setSlider("vibrance", in: EditState.SectionKey.color, to: 10)

        let saved = try #require(library.savePreset(named: "x", from: state))
        let colour = try #require(saved.sections[EditState.SectionKey.color])
        #expect(colour.slider("contrast") == 9)
        #expect(colour.slider("vibrance") == 10)
        #expect(colour.slider("wbTemperature") == -4, "the preset's own cool tint, not the photo's 40")
        #expect(saved.sections[EditState.SectionKey.look] == nil)
    }

    @Test("Releasing the intensity slider writes the blend and keeps the session for another drag")
    func committingWritesToDisk() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let look = BuiltInPresets.looks[4]

        await model.selectPresetForApply(look)
        model.setPresetApplyIntensity(40)
        await model.commitPresetApply()

        #expect(model.presetApply?.intensity == 40)
        let onDisk = try temp.store.loadEditState(for: model.activeShot!.id)
        #expect(
            onDisk.sections == model.activeEditState.sections)
        // "Điện ảnh" sets contrast to 18.
        #expect(onDisk.scaledLook.slider(ColorSliders.Key.contrast) == 18 * 0.4)
    }

    @Test("Picking a second preset replaces the first instead of stacking on it")
    func switchingPresetsKeepsTheOriginalBaseline() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider(ColorSliders.Key.vibrance, in: EditState.SectionKey.color, to: 5)
        await model.commitEditState()
        let before = model.activeEditState

        await model.selectPresetForApply(BuiltInPresets.looks[4])
        await model.selectPresetForApply(BuiltInPresets.looks[1])

        #expect(model.presetApply?.presetID == BuiltInPresets.looks[1].id)
        #expect(
            model.activeEditState.scaledLook
                == BuiltInPresets.looks[1].sections[EditState.SectionKey.color])
        // Two picks, two undo steps, back to the photo as it was.
        await model.undo()
        await model.undo()
        #expect(model.activeEditState == before)
    }

    @Test("The strength slider never writes one photo's edits over another's")
    func sessionStaysWithItsPhoto() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let look = BuiltInPresets.looks[4]
        let (first, second) = (temp.project.shots[0].id, temp.project.shots[1].id)

        await model.select(shotID: first)
        model.setSlider("smooth", in: EditState.SectionKey.skin, to: 70)
        var crop = PhotoCrop()
        crop.angle = 5
        model.setCrop(crop)
        await model.commitEditState()
        await model.selectPresetForApply(look)
        #expect(model.presetApply != nil)
        let firstEdits = model.activeEditState

        await model.select(shotID: second)
        #expect(model.presetApply == nil)
        // What the slider does when touched here.
        model.setPresetApplyIntensity(50)
        #expect(model.activeEditState.isDefault)
        model.beginPresetBlend(look)
        model.setPresetApplyIntensity(50)
        await model.commitPresetApply()

        let onDisk = try temp.store.loadEditState(for: second)
        #expect(onDisk.lookAmount == 50)
        #expect(onDisk.crop.isIdentity)
        #expect(onDisk[section: EditState.SectionKey.skin].slider("smooth") == 0)
        #expect(try temp.store.loadEditState(for: first) == firstEdits)
    }

    @Test("The strength slider keeps what was pasted or cropped after the preset was picked")
    func sessionKeepsLaterEdits() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let look = BuiltInPresets.looks[4]
        await model.selectPresetForApply(look)

        var crop = PhotoCrop()
        crop.angle = 5
        model.setCrop(crop)
        #expect(model.presetApply != nil, "a crop is no preset's business")
        model.setPresetApplyIntensity(50)
        #expect(model.activeEditState.crop.angle == 5)
        #expect(model.activeEditState.lookAmount == 50)

        model.setSlider("smooth", in: EditState.SectionKey.skin, to: 70)
        #expect(model.presetApply == nil)
        model.beginPresetBlend(look)
        model.setPresetApplyIntensity(20)
        #expect(model.activeEditState[section: EditState.SectionKey.skin].slider("smooth") == 70)
        #expect(model.activeEditState.lookAmount == 20)
    }

    @Test("Trying a preset under the pointer changes nothing, and shows what picking it would")
    func tryingAPreset() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider("exposure", in: EditState.SectionKey.color, to: 12)
        model.setSlider("smooth", in: EditState.SectionKey.skin, to: 30)
        let before = model.activeEditState
        let look = try #require(
            BuiltInPresets.all.first { $0.inferredKind == .looks && !$0.isEmpty })

        let request = try #require(model.previewRequest(trying: look))
        #expect(model.activeEditState == before)
        #expect(request.maxPixelSize <= PassthroughPreviewRenderer.thumbnailPixelLimit)
        await model.selectPresetForApply(look)
        let picked = model.activeEditState
        for name in [EditState.SectionKey.color, EditState.SectionKey.look] {
            #expect(request.editState[section: name] == picked[section: name])
        }
        // The next one is tried from the photo as it was before the first.
        let next = try #require(
            BuiltInPresets.all.last { $0.inferredKind == .looks && $0.id != look.id && !$0.isEmpty })
        let second = try #require(model.previewRequest(trying: next))
        await model.selectPresetForApply(next)
        #expect(
            second.editState[section: EditState.SectionKey.look]
                == model.activeEditState[section: EditState.SectionKey.look])
    }

    @Test("Ending a session with nothing picked does nothing")
    func endWithNoSelectionDoesNothing() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let before = model.activeEditState

        await model.endPresetApply()

        #expect(model.activeEditState == before)
        #expect(!model.canUndo)
    }

    #if os(macOS)
        @Test("The row just picked stays above the strength slider it brings up")
        func pickedRowStaysInView() async throws {
            let root = try TemporaryLibraryRoot()
            let library = makeLibrary(root)
            await library.reload()
            for i in 0..<20 {
                var state = EditState()
                state.setSlider("exposure", in: EditState.SectionKey.color, to: Double(i + 1))
                _ = library.savePreset(named: "P\(i)", from: state)
            }
            let temp = try TempProject()
            defer { temp.cleanUp() }
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)

            let size = CGSize(width: 390, height: 340)
            let host = NSHostingView(
                rootView: PresetLibraryView(model: model, library: library, dismiss: {})
                    .frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            // Clicks reach only a window that is on; this one is far off the screen.
            window.alphaValue = 0
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            func settle() async throws {
                for _ in 0..<30 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            func scroller(in view: NSView) -> NSScrollView? {
                view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first
            }
            try await settle()
            let list = try #require(scroller(in: host))
            let before = list.convert(list.bounds, to: host)
            let offset = list.contentView.bounds.minY

            // The lowest row that shows, close above the footer.
            let point = CGPoint(x: size.width / 2, y: before.maxY - 20)
            let location = host.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                        clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                NSApplication.shared.sendEvent(event)
                try await Task.sleep(for: .milliseconds(30))
            }
            try await settle()

            #expect(model.presetApply != nil, "no row was hit")
            let after = list.convert(list.bounds, to: host)
            #expect(after.height < before.height)
            let shownAt = point.y - (list.contentView.bounds.minY - offset)
            #expect(shownAt < after.maxY, "the row is under the footer")
            #expect(shownAt > after.minY)
        }
    #endif

    // MARK: - Device self-test

    /// The env-var gate on ``PresetSelfTest`` — the only part of it that can be
    /// tested off-device. What it *does* is checked by running it on the phone
    /// (`RP_PRESET_SELFTEST=1`), because the two things it exists to catch (an
    /// empty resource bundle, an unwritable Application Support) cannot happen
    /// here.
    @Test("The preset self-test is off unless RP_PRESET_SELFTEST says otherwise")
    func selfTestIsOffByDefault() {
        #expect(PresetSelfTest.target(environment: [:]) == nil)
        #expect(PresetSelfTest.target(environment: [PresetSelfTest.environmentKey: " "]) == nil)
        #expect(
            PresetSelfTest.target(environment: [PresetSelfTest.environmentKey: "1"]) == .firstShot)
        #expect(
            PresetSelfTest.target(environment: [PresetSelfTest.environmentKey: "DSC05259.jpg"])
                == .fileName("DSC05259.jpg"))
    }
}
