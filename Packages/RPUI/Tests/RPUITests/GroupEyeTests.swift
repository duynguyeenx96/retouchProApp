import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// The eye in a panel's header (docs/ADR-0046), from the panel to the document.
@Suite("The eye of a group")
@MainActor
struct GroupEyeTests {
    private static func panel(_ key: String) throws -> SliderSectionDescriptor {
        try #require(SliderPanelLayout.section(forKey: key))
    }

    @Test("Every panel hides all it edits, and nothing of the panel next to it")
    func contents() throws {
        var owners: [String: String] = [:]
        for section in SliderPanelLayout.sections where !section.isTool && !section.isLocked {
            #expect(!section.hiddenContents.isEmpty, "\(section.key)")
            for content in section.hiddenContents {
                #expect(owners.updateValue(section.key, forKey: content) == nil, "\(content)")
            }
            var state = EditState()
            for parameter in section.parameters {
                state.setSlider(parameter.key, in: section.storageKey, to: 50)
            }
            for toggle in section.toggles {
                state[section: section.storageKey][toggle.key] = .bool(true)
            }
            state.hide(section.key, section.hiddenContents)
            #expect(section.activeParameterCount(in: state.visible) == 0, "\(section.key)")
        }
        #expect(try Self.panel(SliderPanelLayout.PanelKey.match).hiddenContents.isEmpty)
    }

    @Test("Off, on again by its own slider, and back with undo; saved with the photo")
    func document() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let teeth = try Self.panel(SliderPanelLayout.PanelKey.teeth)
        #expect(!model.hasEdits(in: teeth))
        model.setSlider(EyesTeethSliders.Key.teethWhiten, in: teeth.storageKey, to: 60)
        await model.commitEditState()
        #expect(model.hasEdits(in: teeth))

        model.setHidden(true, teeth)
        await model.commitEditState()
        #expect(model.isHidden(teeth))
        #expect(model.slider(EyesTeethSliders.Key.teethWhiten, in: teeth.storageKey) == 60)
        let saved = try temp.store.loadEditState(for: model.activeShot!.id)
        #expect(saved.isHidden(teeth.key))

        model.setSlider(EyesTeethSliders.Key.teethWhiten, in: teeth.storageKey, to: 70)
        #expect(!model.isHidden(teeth))
        await model.commitEditState()
        await model.undo()
        #expect(model.isHidden(teeth))
        await model.undo()
        #expect(!model.isHidden(teeth))

        model.setHidden(true, teeth)
        model.resetSection(teeth)
        #expect(!model.isHidden(teeth) && !model.hasEdits(in: teeth))
    }

    @Test("A preset switches colour on again; thumbnails follow the eye")
    func preset() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let colour = try Self.panel(EditState.SectionKey.color)
        model.setSlider(ColorSliders.Key.contrast, in: colour.key, to: 20)
        model.setHidden(true, colour)
        await model.commitEditState()
        let shot = model.activeShot!
        #expect(model.thumbnailRequest(for: shot).editState.isDefault)

        let preset = Preset(
            name: "Phim", sections: ["color": EditSection(sliders: ["contrast": 30])])
        await model.selectPresetForApply(preset)
        #expect(!model.isHidden(colour) && model.presetApply != nil)
        #expect(model.thumbnailRequest(for: shot).editState.hasLook)
    }

    @Test("A paste carries the eye along; a batch that changes the group opens it")
    func batch() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let colour = try Self.panel(EditState.SectionKey.color)
        model.setSlider(ColorSliders.Key.wbTemperature, in: colour.key, to: 20)
        model.setHidden(true, colour)
        await model.commitEditState()
        await model.copySettingsFromActiveShot()
        let others = model.project.shots.dropFirst().map(\.id)
        #expect(await model.pasteSettings(to: Array(others)) == 2)
        #expect(try temp.store.loadEditState(for: others[0]).isHidden(colour.key))

        await model.selectShots([others[0]], adding: false)
        await model.resetWhiteBalance()
        #expect(!model.isHidden(colour))
        #expect(try temp.store.loadEditState(for: others[1]).isHidden(colour.key))
    }

    @Test("Painting with a skin brush switches Mịn da on again")
    func painting() async throws {
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let smooth = try Self.panel(SliderPanelLayout.PanelKey.smooth)
        let size = CGSize(width: 256, height: 256)
        model.recordBrushStroke(SkinRegionWiringTests.dab, maskSize: size, target: .smooth)
        #expect(model.hasEdits(in: smooth))
        model.setHidden(true, smooth)
        model.recordBrushStroke(SkinRegionWiringTests.dab, maskSize: size, target: .skin)
        #expect(model.isHidden(smooth))
        model.recordBrushStroke(SkinRegionWiringTests.dab, maskSize: size, target: .redness)
        #expect(!model.isHidden(smooth))
    }
}
