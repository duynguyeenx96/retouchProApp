import CoreGraphics
import Foundation
import RPCore
import RPEngine
import Testing

@testable import RPUI

/// A photo imported on an iPhone carried the size of the small JPEG in its RAW file.
@Suite("RAW size repair", .serialized)
@MainActor
struct RAWSizeRepairTests {
    /// The user's own photos, in no repository.
    nonisolated static let raw: URL? = {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Research/data/acne").standardizedFileURL
        return try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "arw" }
    }()

    @Test("The size in the project becomes the photo's own", .enabled(if: raw != nil))
    func repaired() async throws {
        let url = try #require(Self.raw)
        let size = try #require(ImageDecoder.rawSize(of: url))
        #expect(size.width > size.height, "as the sensor lies, like ImageIO on the Mac")
        var temp = try TempProject(shots: 0)
        defer { temp.cleanUp() }
        let shot = try temp.store.addShot(
            copyingOriginalAt: url, into: &temp.project,
            capture: CaptureMetadata(pixelWidth: 1616, pixelHeight: 1080, orientation: 6))
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        await model.repairRAWSizes()
        for project in [model.project, try temp.store.load().project] {
            let capture = try #require(project.shot(id: shot.id)).capture
            #expect(capture.pixelWidth == Int(size.width))
            #expect(capture.pixelHeight == Int(size.height))
            #expect(capture.orientation == 6)
        }
    }

    @Test("A small JPEG and a RAW file that will not open keep what they have")
    func leftAlone() async throws {
        var temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let broken = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).arw")
        try Data("not a photo".utf8).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        let shot = try temp.store.addShot(
            copyingOriginalAt: broken, into: &temp.project,
            capture: CaptureMetadata(pixelWidth: 1616, pixelHeight: 1080))
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let before = model.project
        await model.repairRAWSizes()
        #expect(model.project == before)
        #expect(model.project.shot(id: shot.id)?.capture.pixelWidth == 1616)
    }
}
