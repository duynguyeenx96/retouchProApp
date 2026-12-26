import CoreGraphics
import Foundation
import RPCore
import RPEngine
import Testing

@testable import RPUI

/// "Xoá vật thể" (docs/ADR-0066): from a line on the photo to the document and the canvas.
@Suite("Deleting objects (panel)", .serialized)
@MainActor
struct ErasePanelTests {
    struct Painter: ObjectInpainting {
        let side = 64
        func fill(_ picture: [UInt8], hole: [UInt8]) async throws -> [UInt8] {
            (0..<picture.count).map { [250, 0, 0, 255][$0 % 4] }
        }
    }

    /// One thing in the middle of a square photo.
    struct Finder: SubjectMaskProviding {
        static let box = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        func subjectMask(for image: PreviewImage, contentHash: String, quality: SubjectMaskQuality)
            async throws -> RenderMask?
        { nil }
        func things(for image: PreviewImage, contentHash: String) async throws -> [RenderMask] {
            let side = 64
            let scale = image.pixelSize.width / CGFloat(side)
            return [
                RenderMask(
                    width: side, height: side,
                    values: (0..<side * side).map {
                        Self.box.contains(
                            CGPoint(x: Double($0 % side) / 64, y: Double($0 / side) / 64)) ? 255 : 0
                    }, maskToImage: CGAffineTransform(scaleX: scale, y: scale))
            ]
        }
        func outline(of mask: RenderMask) async throws -> [[CGPoint]] { [ErasePanelTests.line(Self.box)] }
    }

    nonisolated static func line(_ box: CGRect) -> [CGPoint] {
        [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
        ]
    }

    static func area(_ mask: RenderMask?) -> Double {
        guard let mask else { return 0 }
        return Double(mask.values.filter { $0 > 127 }.count) / Double(mask.values.count)
    }

    static func settle(_ live: LivePreviewController) async throws {
        for _ in 0..<400 where live.isErasing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!live.isErasing)
    }

    @Test("Round it, delete it, undo it, and find it deleted after reopening")
    func whole() async throws {
        guard let context = MetalContext.shared else { return }
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let live = LivePreviewController(
            renderer: try LivePreviewRenderer(context: context), subjectProvider: Finder())
        live.eraser = ObjectEraser(model: Painter())
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
        let shot = try #require(model.activeShot)
        let file = temp.store.originalURL(for: shot)
        let image = try ImageDecoder.decode(contentsOf: file, maxPixelSize: 2048)
        let hash = UUID().uuidString
        await live.open(image, contentHash: hash, editState: model.activeEditState, photoURL: file)

        await live.pick(inside: Self.line(CGRect(x: 0.35, y: 0.35, width: 0.4, height: 0.4)), as: .things)
        #expect(abs(Self.area(live.pickedArea) - 0.04) < 0.02 && live.pickMessage == nil)
        #expect(live.renderRequest.localMasks.last?.isTint == true)
        await model.erasePicked()
        #expect(live.pickedArea == nil && model.erasedObjects.count == 1)
        try await Self.settle(live)
        #expect(live.renderRequest.fills.count == 1 && live.eraseFailure == nil)
        await model.flushPendingWrites()
        #expect(try temp.store.loadEditState(for: shot.id).erasedObjects == model.erasedObjects)

        await model.undo()
        #expect(model.erasedObjects.isEmpty && live.renderRequest.fills.isEmpty)
        await model.redo()
        try await Self.settle(live)
        #expect(live.renderRequest.fills.count == 1)
        model.restoreErased(try #require(model.erasedObjects.first).id)
        #expect(live.renderRequest.fills.isEmpty)
    }

    @Test("What is picked can be added to, taken from, and given back")
    func picking() async throws {
        guard let context = MetalContext.shared else { return }
        let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let live = LivePreviewController(
            renderer: try LivePreviewRenderer(context: context), subjectProvider: Finder())
        await live.open(image, contentHash: "a", editState: EditState(), photoURL: url)
        await live.pick(at: CGPoint(x: 0.5, y: 0.5))
        let thing = Self.area(live.pickedArea)
        #expect(thing > 0.02)
        await live.pick(at: CGPoint(x: 0.5, y: 0.5))
        #expect(live.pickedArea == nil)
        await live.pick(at: CGPoint(x: 0.1, y: 0.1))
        #expect(live.pickedArea == nil && live.pickMessage != nil)
        // Nothing known is in there, so it is all of it, and that is said.
        let corner = CGRect(x: 0, y: 0, width: 0.2, height: 0.2)
        await live.pick(inside: Self.line(corner), as: .things)
        #expect(abs(Self.area(live.pickedArea) - 0.04) < 0.005 && live.pickMessage != nil)
        await live.pick(at: CGPoint(x: 0.5, y: 0.5))
        #expect(Self.area(live.pickedArea) > 0.06)
        await live.pick(inside: Self.line(corner), as: .less)
        #expect(abs(Self.area(live.pickedArea) - thing) < 0.005)
        live.forgetPick()
        #expect(live.renderRequest.localMasks.isEmpty)
    }

    @Test("Without the model the tool says so instead of showing the object as deleted")
    func noModel() async throws {
        guard let context = MetalContext.shared else { return }
        let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
        var state = EditState()
        state.erasedObjects = [ErasedObject(id: "a", outline: [Self.line(Finder.box)])]
        await live.open(image, contentHash: "b", editState: state, photoURL: url)
        #expect(live.eraseFailure != nil && !live.isErasing)
    }

    @Test("The tool has the panel and the photo to itself, and E is its key")
    func tool() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.skinBrush = .add
        chrome.macTool = .erase
        #expect(chrome.macTool.hasPanel && chrome.macTool.takesClicks && !chrome.isPainting)
        chrome.tab = .library
        #expect(chrome.macTool == .pan)
        #if os(macOS)
            #expect(EditorKey(characters: "e", modifiers: []) == .erase)
        #endif
    }
}
