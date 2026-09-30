import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// "Tẩy vết" (docs/PLAN.md Phase 5 M2, docs/ADR-0028): the toolbar tool, its
/// click → image-point mapping, and the spot list as part of the shot's
/// document (undo/redo, persisted, never in a preset).
@MainActor
@Suite("Tẩy vết tool")
struct BlemishToolTests {

    @Test("Heal is a working tool now; the brush is still planned")
    func toolIsLive() {
        #expect(!EditorChrome.MacTool.heal.isPlanned)
        #expect(EditorChrome.MacTool.brush.isPlanned)
        #expect(!EditorChrome.MacTool.pan.isPlanned)
    }

    @Test("Heal and the mask brush are exclusive, and leaving the editor drops heal")
    func exclusiveWithBrush() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.isBrushing = true
        chrome.macTool = .heal
        #expect(!chrome.isBrushing)
        chrome.tab = .library
        #expect(chrome.macTool == .pan)
    }

    @Test("Default radius follows the widest face, else the image size; [ ] step and clamp")
    func radius() {
        let size = CGSize(width: 2048, height: 1365)
        #expect(BlemishBrush.defaultRadius(faceWidths: [], imageSize: size) == BlemishBrush.noFaceFraction)
        let withFace = BlemishBrush.defaultRadius(faceWidths: [300, 600], imageSize: size)
        #expect(abs(withFace - 600 * 0.02 / 2048) < 1e-12)
        #expect(BlemishBrush.resized(0.01, larger: true) == 0.0125)
        #expect(BlemishBrush.resized(0.01, larger: false) == 0.008)
        #expect(BlemishBrush.resized(1, larger: true) == BlemishSpots.radiusRange.upperBound)
        #expect(BlemishBrush.resized(0.0001, larger: false) == BlemishSpots.radiusRange.lowerBound)
    }

    @Test("A click maps to the image point under it — zoomed, panned, either pane")
    func mapping() throws {
        let imageSize = CGSize(width: 2000, height: 1000)
        // Single pane, 2× zoom, picture shifted so image (0,0) is at view (-500, -200).
        let frame = CGRect(x: -500, y: -200, width: 4000, height: 2000)
        let single = try #require(
            BlemishBrush.imagePoint(
                viewPoint: CGPoint(x: 300, y: 100), paneWidth: 800, afterPaneOriginX: 0,
                imageSize: imageSize, frame: frame))
        #expect(single == CGPoint(x: 400, y: 150))
        let normalized = try #require(BlemishBrush.normalized(single, imageSize: imageSize))
        #expect(normalized == CGPoint(x: 0.2, y: 0.075))

        // Dual pane: 400 pt panes, 2 pt gap → "Sau" starts at 402. The same
        // image point in either pane.
        let fit = CGRect(x: 0, y: 100, width: 400, height: 200)
        let after = try #require(
            BlemishBrush.imagePoint(
                viewPoint: CGPoint(x: 402 + 100, y: 150), paneWidth: 400, afterPaneOriginX: 402,
                imageSize: imageSize, frame: fit))
        let before = try #require(
            BlemishBrush.imagePoint(
                viewPoint: CGPoint(x: 100, y: 150), paneWidth: 400, afterPaneOriginX: 402,
                imageSize: imageSize, frame: fit))
        #expect(after == before)
        #expect(after == CGPoint(x: 500, y: 250))
        // The gap, and the letterbox above the picture, are no picture.
        #expect(
            BlemishBrush.imagePoint(
                viewPoint: CGPoint(x: 401, y: 150), paneWidth: 400, afterPaneOriginX: 402,
                imageSize: imageSize, frame: fit) == nil)
        #expect(
            BlemishBrush.imagePoint(
                viewPoint: CGPoint(x: 502, y: 20), paneWidth: 400, afterPaneOriginX: 402,
                imageSize: imageSize, frame: fit) == nil)
    }

    @Test("Adding / removing a spot is an undo step, persisted, and survives a reopen")
    func documentAndHistory() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let id = try #require(model.activeShot?.id)

        await model.toggleBlemishSpot(at: CGPoint(x: 0.3, y: 0.2), radius: 0.01)
        await model.toggleBlemishSpot(at: CGPoint(x: 0.6, y: 0.4), radius: 0.02)
        #expect(model.blemishSpots.count == 2)
        #expect(BlemishSpots.read(try temp.store.loadEditState(for: id)).count == 2)

        // A click on the first spot removes it.
        await model.toggleBlemishSpot(at: CGPoint(x: 0.302, y: 0.201), radius: 0.01)
        #expect(model.blemishSpots == [BlemishSpot(x: 0.6, y: 0.4, radius: 0.02)])

        await model.undo()
        #expect(model.blemishSpots.count == 2)
        await model.redo()
        #expect(model.blemishSpots.count == 1)
        await model.undo()
        await model.flushPendingWrites()

        let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        #expect(reopened.blemishSpots.count == 2)
        #expect(reopened.canUndo)
        await reopened.undo()
        #expect(reopened.blemishSpots.count == 1)
    }

    @Test("Spots stay behind when the look is saved as a preset")
    func notInPresets() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider(ColorSliders.Key.exposure, in: EditState.SectionKey.color, to: 20)
        await model.toggleBlemishSpot(at: CGPoint(x: 0.3, y: 0.2), radius: 0.01)
        let preset = Preset(name: "look", from: model.activeEditState)
        let data = try JSONEncoder().encode(preset)
        #expect(!String(decoding: data, as: UTF8.self).contains(BlemishSpots.key))
    }
}
