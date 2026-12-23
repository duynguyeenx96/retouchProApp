import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

import RPCore
import RPEngine
@testable import RPUI

/// The "Mụn" panel on real files in a real project (docs/ADR-0034). The face is
/// handed in, as RPVision is not linked here.
@MainActor
@Suite("Mụn")
struct AutoBlemishTests {
    /// Three photos of skin 3000 px wide, so the search has to use the full-size
    /// file: two with a red dot, one clean.
    private func project() throws -> TempProject {
        var temp = try TempProject(shots: 0)
        for index in 0..<3 {
            let url = temp.root.appendingPathComponent("FACE\(index).png")
            let context = try #require(
                CGContext(
                    data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.63, blue: 0.53, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
            if index < 2 {
                context.setFillColor(CGColor(srgbRed: 0.75, green: 0.53, blue: 0.46, alpha: 1))
                context.fillEllipse(in: CGRect(x: 1492, y: 992, width: 16, height: 16))
            }
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(destination))
            try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
        }
        return temp
    }

    /// In the pixels of the 2048 px canvas picture.
    private static func face() -> FaceRenderInput {
        FaceRenderInput(
            landmarks: [CGPoint(x: 700, y: 400), CGPoint(x: 1350, y: 1000)], faceWidth: 600,
            masks: [
                .skin: RenderMask(
                    width: 2048, height: 1366,
                    values: [UInt8](repeating: 255, count: 2048 * 1366), maskToImage: .identity)
            ])
    }

    private func open(_ temp: TempProject, faces: [FaceRenderInput]) async throws -> EditorModel? {
        guard let context = MetalContext.shared else { return nil }
        let live = LivePreviewController(
            renderer: try LivePreviewRenderer(context: context),
            faceProvider: LivePreviewWiringTests.CountingFaceProvider(faces: faces))
        return try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
    }

    @Test("Searches the selected photos, heals at the default amount, one undo step")
    func batch() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        await model.selectAllShots()
        await model.findBlemishes()

        let ids = temp.project.shots.map(\.id)
        for id in ids.prefix(2) {
            let auto = try #require(AutoBlemishes.read(try temp.store.loadEditState(for: id)))
            #expect(auto.spots.count == 1)
            let spot = try #require(auto.spots.first)
            #expect(abs(spot.x - 0.5) < 0.001 && abs(spot.y - 1.0 / 3) < 0.001)
        }
        #expect(try temp.store.loadEditState(for: ids[2]).isDefault)
        #expect(model.blemishMessage?.contains("2 nốt trên 2 ảnh") == true)
        #expect(model.blemishMessage?.contains("1 ảnh không thấy") == true)
        #expect(model.blemishProgress == nil && !model.isPastingSettings)

        await model.undo()
        #expect(model.autoBlemishes == nil)
    }

    @Test("Slider, click and Đặt lại act on the open photo")
    func panel() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        let id = try #require(model.activeShot?.id)
        await model.findBlemishes()
        #expect(model.blemishSpots.count == 1)
        let section = try #require(
            SliderPanelLayout.section(forKey: SliderPanelLayout.PanelKey.acne))
        #expect(!section.isNeutral(in: model.activeEditState))

        model.setBlemishAmount(0)
        #expect(model.blemishSpots.isEmpty)
        model.setBlemishAmount(80)
        await model.commitEditState()
        #expect(AutoBlemishes.read(try temp.store.loadEditState(for: id))?.amount == 80)

        // Kept by a click, and still kept after searching again.
        await model.toggleBlemishSpot(at: CGPoint(x: 0.5, y: 1.0 / 3), radius: 0.01)
        #expect(model.blemishSpots.isEmpty)
        await model.findBlemishes()
        #expect(model.blemishSpots.isEmpty)
        #expect(model.autoBlemishes?.amount == 80)

        await model.clearAutoBlemishes()
        #expect(section.isNeutral(in: model.activeEditState))
        #expect(try temp.store.loadEditState(for: id).isDefault)
    }

    @Test("Dừng leaves every photo as it was")
    func stop() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        await model.selectAllShots()
        let search = Task { await model.findBlemishes() }
        while model.blemishProgress == nil { await Task.yield() }
        model.stopBlemishSearch()
        await search.value
        #expect(model.blemishMessage?.hasPrefix("Đã dừng") == true)
        #expect(model.blemishProgress == nil && !model.isPastingSettings)
        for shot in temp.project.shots {
            #expect(try temp.store.loadEditState(for: shot.id).isDefault)
        }
    }

    @Test("Says so when no photo has a face, and changes nothing")
    func noFace() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: []) else { return }
        await model.findBlemishes()
        #expect(model.blemishMessage?.hasPrefix("Không nhận ra vùng da") == true)
        #expect(model.activeEditState.isDefault)
    }

    /// docs/ADR-0039
    @Test("Painted-in skin is searched on a photo without a face, also when it is not open")
    func paintedSkin() async throws {
        try await ExportMaskWiringTests.withFlags(manualMask: true) {
            let temp = try project()
            defer { temp.cleanUp() }
            guard let model = try await open(temp, faces: []) else { return }
            let ids = temp.project.shots.map(\.id)
            let dab = BrushStroke(
                radius: 200, hardness: 1, flow: 1, mode: .add,
                points: [BrushPoint(location: CGPoint(x: 1024, y: 683))])
            model.recordBrushStroke(
                dab, maskSize: CGSize(width: 2048, height: 1366), target: .skin)
            #expect(model.hasSkin && model.detectedFaceCount == 0)
            await model.selectNextShot()
            #expect(!model.hasSkin)
            await model.selectAllShots()
            await model.findBlemishes()
            #expect(AutoBlemishes.read(try temp.store.loadEditState(for: ids[0]))?.marks.count == 1)
            #expect(try temp.store.loadEditState(for: ids[1]).isDefault)
            #expect(model.blemishMessage?.contains("Không nhận ra vùng da đủ lớn ở 2 ảnh") == true)
        }
    }
}
