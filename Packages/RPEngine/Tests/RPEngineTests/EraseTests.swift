import CoreGraphics
import Foundation
import ImageIO
import RPCore
import Testing
import simd

@testable import RPEngine

/// "Xoá vật thể" (docs/ADR-0066): what is asked of the model, and what is laid on the photo.
@Suite("Deleted objects", .serialized)
struct EraseTests {
    /// Paints every hole one colour, and counts how often it was asked.
    actor Painter: ObjectInpainting {
        nonisolated let side = 200
        private(set) var calls = 0
        private(set) var last: (picture: [UInt8], hole: [UInt8]) = ([], [])

        func fill(_ picture: [UInt8], hole: [UInt8]) -> [UInt8] {
            calls += 1
            last = (picture, hole)
            return (0..<picture.count).map { [200, 100, 50, 255][$0 % 4] }
        }
    }

    static let size = CGSize(width: 1500, height: 1000)
    static let file = URL(fileURLWithPath: "/nowhere/photo.jpg")

    static func square(_ id: String, _ x: Double, _ y: Double, _ side: Double = 0.1) -> ErasedObject {
        ErasedObject(
            id: id,
            outline: [[
                CGPoint(x: x, y: y), CGPoint(x: x + side, y: y),
                CGPoint(x: x + side, y: y + side), CGPoint(x: x, y: y + side),
            ]])
    }

    static func picture(_ red: CGFloat = 0.2, _ green: CGFloat = 0.4, _ blue: CGFloat = 0.6) -> CGImage {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        return context.makeImage()!
    }

    static func eraser(_ painter: Painter, store: EraseFillStore? = nil) -> ObjectEraser {
        let picture = picture()
        return ObjectEraser(model: painter, decode: { _, _ in picture }, store: store)
    }

    // MARK: - Where

    @Test("The piece around an object stays inside the photo and holds all of it")
    func pieces() throws {
        for object in [Self.square("a", 0, 0), Self.square("b", 0.9, 0.9), Self.square("c", 0.05, 0.05, 0.9)] {
            let geometry = try #require(EraseGeometry(object, size: Self.size))
            #expect(CGRect(origin: .zero, size: Self.size).contains(geometry.piece))
            let box = try #require(EraseGeometry.box(object.outline))
            #expect(
                geometry.piece.contains(
                    CGRect(
                        x: box.minX * 1500, y: box.minY * 1000, width: box.width * 1500,
                        height: box.height * 1000)))
        }
        #expect(EraseGeometry(ErasedObject(id: "x", outline: [[.zero]]), size: Self.size) == nil)
    }

    @Test("The hole reaches a little past the object, and the right way up")
    func holes() throws {
        let geometry = try #require(EraseGeometry(Self.square("a", 0.1, 0.1), size: Self.size))
        let side = 200
        let hole = geometry.hole(side: side, size: Self.size)
        func at(_ x: Double, _ y: Double) -> UInt8 {
            let u = Int((x * 1500 - geometry.piece.minX) / geometry.piece.width * Double(side))
            let v = Int((y * 1000 - geometry.piece.minY) / geometry.piece.height * Double(side))
            return hole[v * side + u]
        }
        #expect(at(0.15, 0.15) == 255 && at(0.105, 0.105) == 255)
        #expect(at(0.097, 0.15) == 255)
        #expect(at(0.24, 0.15) == 0 && at(0.15, 0.27) == 0)
    }

    // MARK: - Making fills

    @Test("Each object is filled once, and again only when what was under it changes")
    func remembers() async throws {
        let painter = Painter()
        let eraser = Self.eraser(painter)
        let (a, near, far) = (Self.square("a", 0.1, 0.1), Self.square("b", 0.22, 0.1), Self.square("c", 0.8, 0.8))
        func fills(_ objects: [ErasedObject]) async throws -> [EraseFill] {
            try await eraser.fills(for: objects, of: Self.file, contentHash: "h")
        }
        #expect(try await fills([a, near, far]).count == 3)
        #expect(try await fills([a, near, far]).count == 3)
        #expect(await painter.calls == 3)
        // The one next to it was made from its fill; the one far away was not.
        _ = try await fills([near, far])
        #expect(await painter.calls == 4)
        _ = try await fills([a, near, far])
        #expect(await painter.calls == 4)
    }

    @Test("What was filled before is what the next object is filled from")
    func builds() async throws {
        let painter = Painter()
        _ = try await Self.eraser(painter).fills(
            for: [Self.square("a", 0.4, 0.4), Self.square("b", 0.52, 0.4)], of: Self.file, contentHash: "h")
        let picture = await painter.last.picture
        let geometry = try #require(EraseGeometry(Self.square("b", 0.52, 0.4), size: Self.size))
        let u = Int((0.45 * 1500 - geometry.piece.minX) / geometry.piece.width * 200)
        let v = Int((0.45 * 1000 - geometry.piece.minY) / geometry.piece.height * 200)
        #expect(abs(Int(picture[4 * (v * 200 + u)]) - 200) < 3)
    }

    @Test("Fills are found again on disk, and a broken file is made anew")
    func disk() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("erase-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = EraseFillStore(folder: folder)
        let objects = [Self.square("a", 0.1, 0.1)]
        let first = try await Self.eraser(Painter(), store: store)
            .fills(for: objects, of: Self.file, contentHash: "h")
        let painter = Painter()
        let again = try await Self.eraser(painter, store: store)
            .fills(for: objects, of: Self.file, contentHash: "h")
        #expect(await painter.calls == 0)
        #expect(again == first && again[0].pixels == first[0].pixels && again[0].grain == first[0].grain)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try Data("broken".utf8).write(to: file)
        }
        let other = Painter()
        _ = try await Self.eraser(other, store: store).fills(for: objects, of: Self.file, contentHash: "h")
        #expect(await other.calls == 1)
    }

    // MARK: - Drawing

    static let (width, height) = (150, 100)

    static func render(_ fills: [EraseFill], grey: [Float], developed: Bool = false) throws -> [Float] {
        let context = try #require(MetalContext.shared)
        var request = RenderRequest()
        request.fills = fills
        request.isDeveloped = developed
        let pixels = (0..<width * height * 4).map { $0 % 4 == 3 ? 1 : grey[$0 % 4] }
        return try RenderGraph(context: context, nodes: [try EraseRenderNode(context: context)])
            .renderPixels(pixels, width: width, height: height, request: request).pixels
    }

    static func pixel(_ pixels: [Float], _ x: Int, _ y: Int) -> [Float] {
        Array(pixels[4 * (y * width + x)..<4 * (y * width + x) + 3])
    }

    @Test("The fill stands where the object was, and nothing else is touched")
    func draws() async throws {
        guard MetalContext.shared != nil else { return }
        let fills = try await Self.eraser(Painter()).fills(
            for: [Self.square("a", 0.4, 0.4, 0.2)], of: Self.file, contentHash: "h")
        let out = try Self.render(fills, grey: [0.2, 0.4, 0.6])
        let inside = Self.pixel(out, 75, 50)
        #expect(abs(inside[0] - 200 / 255) < 0.02 && abs(inside[2] - 50 / 255) < 0.02)
        for (x, y) in [(5, 5), (54, 50), (96, 50), (75, 35), (75, 66)] {
            let outside = Self.pixel(out, x, y)
            #expect(abs(outside[0] - 0.2) < 0.001 && abs(outside[2] - 0.6) < 0.001)
        }
        let nothing = try Self.render([], grey: [0.2, 0.4, 0.6])
        #expect(abs(Self.pixel(nothing, 75, 50)[0] - 0.2) < 0.001)
    }

    @Test("On a RAW photo the fill takes the exposure and white balance of its surroundings")
    func matches() async throws {
        guard MetalContext.shared != nil else { return }
        let fills = try await Self.eraser(Painter()).fills(
            for: [Self.square("a", 0.4, 0.4, 0.2)], of: Self.file, contentHash: "h")
        // The surroundings were (0.2, 0.4, 0.6) when the fill was made: red up, blue down.
        let out = try Self.render(fills, grey: [0.3, 0.4, 0.5], developed: true)
        let inside = Self.pixel(out, 75, 50)
        #expect(inside[0] > 200 / 255 + 0.1)
        #expect(abs(inside[1] - 100 / 255) < 0.03)
        #expect(inside[2] < 50 / 255 - 0.02)
    }

    @Test("A change of colours is read back from its effect")
    func change() {
        let truth = simd_float3x3(
            SIMD3(1.4, 0.05, 0), SIMD3(0.1, 1.2, 0.04), SIMD3(0, 0.02, 0.8))
        var before: [SIMD3<Float>] = []
        for r in 0..<4 { for g in 0..<4 { for b in 0..<4 {
            before.append(SIMD3(Float(r), Float(g), Float(b)) * 0.12 + 0.02)
        } } }
        let found = EraseRenderNode.change(from: before, to: before.map { truth * $0 })
        for c in before { #expect(simd_distance(found * c, truth * c) < 0.02) }
        #expect(EraseRenderNode.change(from: [], to: []) == matrix_identity_float3x3)
    }

    // MARK: - Everything else

    @Test("Faces and masks leave a deleted person alone")
    func gone() throws {
        var state = EditState()
        state.erasedObjects = [Self.square("a", 0.5, 0, 0.5)]
        let area = try #require(ErasedArea(state))
        #expect(area.covers(CGPoint(x: 0.75, y: 0.25)) == 1 && area.covers(CGPoint(x: 0.2, y: 0.25)) == 0)
        #expect(ErasedArea(EditState()) == nil)
        func face(_ x: CGFloat) -> FaceRenderInput {
            FaceRenderInput(
                landmarks: [CGPoint(x: x, y: 20), CGPoint(x: x + 10, y: 32)], faceWidth: 10)
        }
        var request = RenderRequest(faces: [face(20), face(110)])
        request.forgetErased(area, imageSize: CGSize(width: 150, height: 100))
        #expect(request.faces.count == 1 && request.faces[0].landmarks[0].x == 20)
        let mask = RenderMask(
            width: 15, height: 10, values: [UInt8](repeating: 255, count: 150),
            maskToImage: CGAffineTransform(scaleX: 10, y: 10))
        let kept = area.removed(from: mask, imageSize: CGSize(width: 150, height: 100))
        #expect(kept.values[2 * 15 + 11] == 0 && kept.values[2 * 15 + 2] == 255)
    }

    @Test("A line takes the things inside it, a click the smallest one under it")
    func picking() throws {
        let size = CGSize(width: 120, height: 80)
        func block(_ rect: CGRect) -> RenderMask { LocalMaskEngineTests.block(rect) }
        let small = block(CGRect(x: 60, y: 20, width: 10, height: 10))
        let tall = block(CGRect(x: 55, y: 10, width: 20, height: 60))
        let things = [block(CGRect(x: 0, y: 0, width: 40, height: 80)), tall, small]
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [CGPoint] {
            [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)]
        }
        func count(_ mask: RenderMask?) -> Int { mask?.values.filter { $0 > 127 }.count ?? 0 }
        // Careless, but most of it is inside.
        let found = ObjectPicker.inside(line(0.44, 0.1, 0.65, 0.75), of: things, imageSize: size)
        #expect(count(found) == 20 * 60)
        #expect(ObjectPicker.inside(line(0.8, 0.1, 0.95, 0.9), of: things, imageSize: size) == nil)
        let clicked = ObjectPicker.at(CGPoint(x: 65.0 / 120, y: 25.0 / 80), of: things, imageSize: size)
        #expect(count(clicked) == 100)
        #expect(ObjectPicker.at(CGPoint(x: 0.95, y: 0.5), of: things, imageSize: size) == nil)
        #expect(count(ObjectPicker.without(clicked, in: found)) == 1100)
        #expect(ObjectPicker.without(found, in: clicked) == nil)
    }

    @Test("A photo is not exported with a deleted object back in it")
    func export() async throws {
        guard let context = MetalContext.shared else { return }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("erase-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("a.png")
        let destination = try #require(
            CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, Self.picture(), nil)
        #expect(CGImageDestinationFinalize(destination))
        var state = EditState()
        state.erasedObjects = [Self.square("a", 0.4, 0.4, 0.2)]
        func run(_ fills: [EraseFill]) throws -> ExportResult {
            try ExportRenderer(context: context).export(
                ExportJob(
                    sourceURL: source, editState: state,
                    masks: ExportMasks(referenceSize: .zero, fills: fills),
                    destinationDirectory: folder))
        }
        #expect(throws: (any Error).self) { try run([]) }
        let fills = try await ObjectEraser(model: Painter(), decode: {
            try ImageDecoder.decode(contentsOf: $0, maxPixelSize: $1).cgImage
        }, store: nil).fills(for: state.erasedObjects, of: source, contentHash: "h")
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let written = try ImageDecoder.decode(contentsOf: try run(fills).url, maxPixelSize: 1500).cgImage
        let bytes = try ObjectEraser.piece(
            CGRect(x: 740, y: 490, width: 20, height: 20), of: written, side: 20, with: [])
        #expect(abs(Int(bytes[4 * 210]) - 200) < 8 && abs(Int(bytes[4 * 210 + 2]) - 50) < 8)
    }
}
