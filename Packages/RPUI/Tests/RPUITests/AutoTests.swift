import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

import RPCore
import RPEngine
@testable import RPUI

/// The "Tự động" button on real files in a real project (docs/ADR-0051).
@MainActor
@Suite("Tự động")
struct AutoTests {
    private let color = EditState.SectionKey.color
    private let skin = EditState.SectionKey.skin

    /// Dark skin tones with bumps, each photo with one red mark.
    private func project(shots: Int = 2) throws -> TempProject {
        var temp = try TempProject(shots: 0)
        for index in 0..<shots {
            let url = temp.root.appendingPathComponent("AUTO\(index).png")
            let context = try #require(
                CGContext(
                    data: nil, width: 1500, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: 0.6, green: 0.45, blue: 0.37, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
            context.setFillColor(CGColor(srgbRed: 0.55, green: 0.33, blue: 0.29, alpha: 1))
            context.fillEllipse(in: CGRect(x: 744, y: 494, width: 12, height: 12))
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(destination))
            try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
        }
        return temp
    }

    private static func face() -> FaceRenderInput {
        FaceRenderInput(
            landmarks: [CGPoint(x: 500, y: 300), CGPoint(x: 1000, y: 750)], faceWidth: 600,
            masks: [
                .skin: RenderMask(
                    width: 1500, height: 1000,
                    values: [UInt8](repeating: 255, count: 1500 * 1000), maskToImage: .identity)
            ])
    }

    private func open(_ temp: TempProject, faces: [FaceRenderInput]) async throws -> EditorModel? {
        guard let context = MetalContext.shared else { return nil }
        let live = LivePreviewController(
            renderer: try LivePreviewRenderer(context: context),
            faceProvider: LivePreviewWiringTests.CountingFaceProvider(faces: faces))
        return try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
    }

    @Test("Sets every selected photo in one batch, spares other sliders, and undoes in one go")
    func batch() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let ids = temp.project.shots.map(\.id)
        var before = EditState()
        before.setSlider("contrast", in: color, to: 25)
        before.setSlider(SkinSliders.Key.brighten, in: skin, to: 10)
        try temp.store.saveEditState(before, for: ids[1])
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        await model.selectAllShots()
        await model.autoAdjust()

        for id in ids {
            let state = try temp.store.loadEditState(for: id)
            #expect(state.slider(ColorSliders.Key.exposure, in: color) > 0)
            #expect(AutoBlemishes.read(state)?.spots.count == 1)
        }
        let after = try temp.store.loadEditState(for: ids[1])
        #expect(after.slider("contrast", in: color) == 25)
        #expect(after.slider(SkinSliders.Key.brighten, in: skin) == 10)
        #expect(model.lastSettingsMessage == "Đã tự động chỉnh 2 ảnh.")
        #expect(model.autoProgress == nil && !model.isPastingSettings)

        // Measured on the original, so pressing it again changes nothing.
        await model.autoAdjust()
        #expect(try temp.store.loadEditState(for: ids[1]) == after)
    }

    @Test("Hoàn tác cả lượt brings every photo back")
    func undo() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        await model.selectAllShots()
        await model.autoAdjust()
        await model.undoLastBatch()
        for shot in temp.project.shots {
            #expect(try temp.store.loadEditState(for: shot.id).isDefault)
        }
    }

    @Test("Without a face only the light is set, and it says so")
    func noFace() async throws {
        let temp = try project(shots: 1)
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: []) else { return }
        await model.autoAdjust()
        #expect(model.lastSettingsMessage?.hasPrefix("Không thấy mặt đủ rõ") == true)
        #expect(model.activeEditState.sections[skin] == nil)
        #expect(AutoBlemishes.read(model.activeEditState) == nil)
    }

    @Test("Dừng leaves every photo as it was")
    func stop() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        guard let model = try await open(temp, faces: [Self.face()]) else { return }
        await model.selectAllShots()
        let run = Task { await model.autoAdjust() }
        while model.autoProgress == nil { await Task.yield() }
        model.stopAuto()
        await run.value
        #expect(model.lastSettingsMessage?.hasPrefix("Đã dừng") == true)
        #expect(model.autoProgress == nil && !model.isPastingSettings)
        for shot in temp.project.shots {
            #expect(try temp.store.loadEditState(for: shot.id).isDefault)
        }
    }
}
