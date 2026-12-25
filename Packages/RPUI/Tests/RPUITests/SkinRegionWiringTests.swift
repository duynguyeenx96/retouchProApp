import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// "Hiện / Thêm / Bớt vùng da" (docs/ADR-0039): who may be armed at once, what a
/// stroke does to the document and the canvas, and what a panel says without a
/// face.
@Suite("Skin area (wiring)", .serialized)
@MainActor
struct SkinRegionWiringTests {
    typealias Panel = SliderPanelLayout.PanelKey

    static let dab = BrushStroke(
        radius: 12, hardness: 0.5, flow: 1, mode: .add,
        points: [BrushPoint(location: CGPoint(x: 100, y: 100))])

    @Test("One brush or tool at a time, and the tint only beside its switch")
    func exclusive() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.activeGroupKey = Panel.smooth
        chrome.isBrushing = true
        chrome.skinBrush = .add
        #expect(!chrome.isBrushing && chrome.isPainting && chrome.tintsSkin)
        chrome.macTool = .heal
        #expect(chrome.skinBrush == nil && !chrome.tintsSkin)
        chrome.skinBrush = .subtract
        #expect(chrome.macTool == .pan)
        chrome.isBrushing = true
        #expect(chrome.skinBrush == nil)
        chrome.isBrushing = false

        chrome.showsSkinArea = true
        #expect(chrome.tintsSkin && !chrome.isPainting)
        chrome.skinBrush = .add
        chrome.selectGroup(EditState.SectionKey.color)
        #expect(chrome.skinBrush == nil && !chrome.tintsSkin)
        chrome.activeGroupKey = Panel.acne
        #expect(chrome.tintsSkin)
        chrome.presetLibrary = .templates
        #expect(!chrome.tintsSkin)
        chrome.presetLibrary = nil
        chrome.skinBrush = .add
        chrome.tab = .library
        #expect(chrome.skinBrush == nil)
    }

    @Test("The makeup found shows only beside its switch, and goes to the canvas's render")
    func makeupArea() {
        let chrome = EditorChrome()
        chrome.showsMakeupArea = true
        #expect(!chrome.tintsMakeup)
        chrome.selectGroup(EditState.SectionKey.makeup)
        #expect(chrome.tintsMakeup && !chrome.tintsSkin)
        chrome.isBrushing = true
        #expect(!chrome.tintsMakeup)
        chrome.isBrushing = false
        chrome.macTool = .crop
        #expect(!chrome.tintsMakeup)
        chrome.macTool = .pan
        chrome.presetLibrary = .templates
        #expect(!chrome.tintsMakeup)
        chrome.presetLibrary = nil
        #expect(chrome.tintsMakeup)
        chrome.selectGroup(EditState.SectionKey.color)
        #expect(!chrome.tintsMakeup)
    }

    @Test("Without a face the skin panels work on skin, or say how to paint it in")
    func availability() throws {
        let ready = GroupAvailability.PreviewState.ready(faceAnalysisRan: true)
        func reason(_ key: String, hasSkin: Bool) throws -> String? {
            GroupAvailability.blockedReason(
                section: try #require(SliderPanelLayout.section(forKey: key)),
                detectedFaceCount: 0, hasSkin: hasSkin, preview: ready, notices: [:])
        }
        for key in [Panel.smooth, Panel.shine, Panel.acne] {
            #expect(try reason(key, hasSkin: true) == nil)
            #expect(try reason(key, hasSkin: false)?.contains("Thêm vùng da") == true)
        }
        #expect(try reason(Panel.eyes, hasSkin: true) == "Không nhận diện được khuôn mặt trong ảnh này.")
    }

    @Test("A photo still being read is opening, not a broken GPU")
    func opening() throws {
        let live = try #require(LivePreviewController.standard())
        #expect(GroupAvailability.previewState(of: live) == .notReady)
        // Two at once: the photo left behind ends after the next one began.
        live.beginOpening()
        live.beginOpening()
        live.endOpening()
        #expect(live.isPreparing)
        #expect(GroupAvailability.previewState(of: live) == .opening)
        live.endOpening()
        #expect(!live.isPreparing)
        #expect(
            GroupAvailability.blockedReason(
                section: try #require(SliderPanelLayout.section(forKey: Panel.eyes)),
                detectedFaceCount: 0, preview: .opening, notices: [:]) == "Đang mở ảnh…")
    }

    @Test("Mask strokes and skin strokes are cleared apart, each in one undo step")
    func document() async throws {
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let size = CGSize(width: 256, height: 256)
        model.recordBrushStroke(Self.dab, maskSize: size)
        #expect(!model.hasSkinStrokes)
        model.recordBrushStroke(Self.dab, maskSize: size, target: .skin)
        #expect(model.hasSkinStrokes && model.hasSkin)

        model.clearBrushStrokes()
        #expect(model.activeStrokes.map(\.target) == [.skin])
        await model.undo()
        #expect(model.activeStrokes.map(\.target) == [.limit, .skin])
        model.resetSkinArea()
        #expect(model.activeStrokes.map(\.target) == [.limit])
        await model.undo()
        await model.flushPendingWrites()
        let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        #expect(reopened.hasSkinStrokes && reopened.activeStrokes.count == 2)
    }

    @Test("A skin stroke reaches the render, not the mask, and goes with its shot")
    func canvas() async throws {
        guard let context = MetalContext.shared else { return }
        try await ExportMaskWiringTests.withFlags(manualMask: true) {
            let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
            defer { try? FileManager.default.removeItem(at: url) }
            let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
            await live.open(image, contentHash: "a", editState: EditState())
            #expect(live.canPaintSkin && live.renderRequest.skinRegion == nil)

            let before = live.version
            live.beginSkinStroke(
                at: CGPoint(x: 100, y: 100), mode: .add, settings: ManualMaskBrushSettings())
            live.extendSkinStroke(to: CGPoint(x: 140, y: 100))
            let finished = try #require(live.endSkinStroke())
            #expect(live.version > before)
            #expect(live.renderRequest.skinRegion != nil)
            #expect(live.renderRequest.gateMasks.isEmpty && live.manualMaskStrokes.isEmpty)
            #expect(live.detectedFaceCount == 0)

            // The document coming back with the same stroke changes nothing …
            let stored = finished.normalized(imageSize: image.pixelSize, target: .skin)
            let version = live.version
            live.setManualMaskStrokes([stored])
            #expect(live.version == version)
            // … undo takes it off, redo puts it back.
            live.setManualMaskStrokes([])
            #expect(live.renderRequest.skinRegion == nil)
            live.setManualMaskStrokes([stored])
            #expect(live.renderRequest.skinRegion != nil)

            live.showsSkinArea = true
            #expect(live.renderRequest.showsSkinArea)
            #expect(!live.renderRequest.showsMakeupArea)
            live.showsMakeupArea = true
            #expect(live.renderRequest.showsMakeupArea)
            live.showsMakeupArea = false

            await live.open(image, contentHash: "b", editState: EditState())
            #expect(live.renderRequest.skinRegion == nil)
            await live.open(
                image, contentHash: "a", editState: EditState(), manualMaskStrokes: [stored])
            #expect(live.renderRequest.skinRegion != nil)
        }
    }

    @Test("Skin without a face is no face to pick")
    func faceCount() async throws {
        guard let context = MetalContext.shared else { return }
        let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let skin = FaceRenderInput(
            faceWidth: 100,
            masks: [
                .skin: RenderMask(
                    width: 1, height: 1, values: [255],
                    maskToImage: CGAffineTransform(scaleX: 256, y: 256))
            ], isSkinOnly: true)
        let live = LivePreviewController(
            renderer: try LivePreviewRenderer(context: context),
            faceProvider: LivePreviewWiringTests.CountingFaceProvider(faces: [skin]))
        await live.open(image, contentHash: "a", editState: EditState())
        #expect(live.faces.count == 1 && live.detectedFaceCount == 0)
        #expect(live.faceSelection.selectedIndex == nil)
    }
}
