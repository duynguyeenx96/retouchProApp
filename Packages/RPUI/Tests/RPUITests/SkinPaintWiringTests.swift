import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// "Cọ da" (docs/ADR-0040) from the panel to the render and the document.
@Suite("Skin paint (wiring)", .serialized)
@MainActor
struct SkinPaintWiringTests {
    typealias Panel = SliderPanelLayout.PanelKey

    @Test("One brush at a time, gone with its panel, and tinted only while in hand")
    func exclusive() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.activeGroupKey = Panel.smooth
        chrome.showsSkinArea = true
        chrome.skinBrush = .add
        chrome.skinPaint = .redness
        #expect(chrome.skinBrush == nil && chrome.isPainting)
        // The effect has to be seen while it is painted, not a red cover.
        #expect(!chrome.tintsSkin && chrome.tintedSkinPaint == nil)
        #expect(chrome.brushInHand == chrome.skinPaintSettings)
        chrome.showsSkinPaint = true
        #expect(chrome.tintedSkinPaint == .redness)

        chrome.skinBrush = .subtract
        #expect(chrome.skinPaint == nil && chrome.tintedSkinPaint == nil)
        chrome.skinPaint = .smooth
        chrome.maskBrush = .add
        #expect(chrome.skinPaint == nil)
        chrome.skinPaint = .smooth
        #expect(chrome.maskBrush == nil)
        chrome.macTool = .heal
        #expect(chrome.skinPaint == nil)
        chrome.skinPaint = .smooth
        #expect(chrome.macTool == .pan)
        chrome.activeGroupKey = Panel.eyes
        #expect(chrome.skinPaint == nil && !chrome.isPainting)
        chrome.skinPaint = .lighten
        chrome.tab = .library
        #expect(chrome.skinPaint == nil)
    }

    @Test("Each brush has its strokes, cleared and undone apart, and they are saved")
    func document() async throws {
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let size = CGSize(width: 256, height: 256)
        for target in [ManualMaskStroke.Target.smooth, .smooth, .redness, .skin] {
            model.recordBrushStroke(SkinRegionWiringTests.dab, maskSize: size, target: target)
        }
        model.removeStrokes(painting: .smooth)
        #expect(model.activeStrokes.map(\.target) == [.redness, .skin])
        #expect(!model.hasStrokes(of: .smooth))
        await model.undo()
        #expect(model.activeStrokes.map(\.target) == [.smooth, .smooth, .redness, .skin])
        await model.undo()
        #expect(model.activeStrokes.map(\.target) == [.smooth, .smooth, .redness])
        await model.flushPendingWrites()
        let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        #expect(reopened.activeStrokes == model.activeStrokes)
    }

    @Test("A stroke reaches the render without a face, and undo and the next photo take it off")
    func canvas() async throws {
        guard let context = MetalContext.shared else { return }
        try await ExportMaskWiringTests.withFlags(manualMask: true) {
            let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
            defer { try? FileManager.default.removeItem(at: url) }
            let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
            await live.open(image, contentHash: "a", editState: EditState())
            #expect(live.renderRequest.skinPaint == nil)

            let before = live.version
            live.beginSkinPaint(
                at: CGPoint(x: 100, y: 100), painting: .redness,
                settings: ManualMaskBrushSettings(flow: 30))
            live.extendSkinPaint(to: CGPoint(x: 140, y: 100))
            #expect(live.version > before)
            #expect(live.renderRequest.skinPaint?.has(.redness) == true)
            let finished = try #require(live.endSkinPaint())
            #expect(live.renderRequest.skinRegion == nil && live.renderRequest.gateMasks.isEmpty)

            let stored = finished.normalized(imageSize: image.pixelSize, target: .redness)
            let version = live.version
            live.setManualMaskStrokes([stored])
            #expect(live.version == version)
            var off = EditState()
            off.hide("smooth", [EditState.skinPaint])
            live.update(editState: off)
            #expect(live.renderRequest.skinPaint == nil)
            live.update(editState: EditState())
            #expect(live.renderRequest.skinPaint != nil)
            live.setManualMaskStrokes([])
            #expect(live.renderRequest.skinPaint == nil)
            live.setManualMaskStrokes([stored])
            #expect(live.renderRequest.skinPaint?.has(.redness) == true)

            await live.open(image, contentHash: "b", editState: EditState())
            #expect(live.renderRequest.skinPaint == nil)
            await live.open(
                image, contentHash: "a", editState: EditState(), manualMaskStrokes: [stored])
            #expect(live.renderRequest.skinPaint?.has(.redness) == true)
        }
    }
}
