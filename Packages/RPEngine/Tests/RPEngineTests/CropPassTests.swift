import CoreGraphics
import Foundation
import Metal
import RPCore
import Testing

@testable import RPEngine

/// The crop in pixels (docs/ADR-0031): the file, the canvas and the thumbnail.
@Suite("Crop pass", .serialized)
struct CropPassTests {
    private func crop(turns: Int = 0, angle: Double = 0) -> PhotoCrop {
        var crop = PhotoCrop()
        crop.quarterTurns = turns
        crop.angle = angle
        crop.centre = CGPoint(x: 0.45, y: 0.55)
        crop.size = CGSize(width: 0.5, height: 0.6)
        return crop
    }

    /// A picture whose value at any fractional position is known.
    private func smooth(_ x: Double, _ y: Double) -> [Float] {
        [Float(0.5 + 0.4 * sin(x / 11)), Float(0.5 + 0.4 * cos(y / 9)), Float((x + 2 * y) / 700)]
    }

    private func smoothTexture(_ size: CGSize, _ context: MetalContext) throws -> any MTLTexture {
        let (w, h) = (Int(size.width), Int(size.height))
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                pixels.replaceSubrange(
                    (y * w + x) * 4..<(y * w + x) * 4 + 3, with: smooth(Double(x) + 0.5, Double(y) + 0.5))
            }
        }
        return try SpikeTextureIO.makeTexture(
            fromFloatPixels: pixels, width: w, height: h, device: context.device,
            usage: [.shaderRead, .shaderWrite])
    }

    @Test("Every output pixel is the photo's value where the crop says it comes from",
        arguments: [(0, 0.0), (1, 0), (2, 0), (3, 0), (0, 3.7), (1, 3.7), (3, -20)],
        [nil, -1, 0.6, -2, 2] as [Double?])
    func values(placed: (turns: Int, angle: Double), distortion: Double?) throws {
        let context = try #require(SpikeS3Support.context)
        let size = CGSize(width: 240, height: 160)
        let crop = crop(turns: placed.turns, angle: placed.angle)
        let lens = distortion.flatMap {
            // Beyond ±1: that distortion with a perspective.
            LensWarp(
                profile: [], manual: abs($0) > 1 ? 0.5 : $0,
                perspective: abs($0) > 1
                    ? LensPerspective(vertical: $0 / 2, horizontal: 0.5, aspect: 0.4)
                    : LensPerspective(), imageSize: size)
        }
        #expect((lens == nil) == (distortion == nil))
        let out = try CropPass.render(
            try smoothTexture(size, context), crop: crop, lens: lens, context: context)
        let frame = CropFrame.cropped(crop, imageSize: size, lens: lens)
        #expect(CGSize(width: out.width, height: out.height) == frame.size)
        let pixels = try SpikeTextureIO.floatPixels(of: out, queue: context.commandQueue)
        var worst: Float = 0
        for y in 0..<out.height {
            for x in 0..<out.width {
                let at = frame.imagePoint(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                // The photo's own border is clamped, not extrapolated.
                guard at.x > 2, at.y > 2, at.x < 238, at.y < 158 else { continue }
                let wanted = smooth(at.x, at.y)
                for c in 0..<3 { worst = max(worst, abs(pixels[(y * out.width + x) * 4 + c] - wanted[c])) }
            }
        }
        #expect(worst < 0.002, "worst \(worst)")
    }

    @Test("A straight crop copies pixels without touching them")
    func exact() throws {
        let context = try #require(SpikeS3Support.context)
        let photo = SpikeS3Support.syntheticImage(width: 100, height: 80)
        let source = try SpikeTextureIO.makeTexture(
            fromFloatPixels: photo, width: 100, height: 80, device: context.device,
            usage: [.shaderRead, .shaderWrite])
        let stored = try SpikeTextureIO.floatPixels(of: source, queue: context.commandQueue)
        let out = try CropPass.render(source, crop: crop(), context: context)
        let pixels = try SpikeTextureIO.floatPixels(of: out, queue: context.commandQueue)
        #expect(out.width == 50 && out.height == 48)
        // centre (45, 44), size 50×48 → starts at (20, 20).
        for (x, y) in [(0, 0), (49, 47), (13, 31)] {
            for c in 0..<3 {
                #expect(pixels[(y * 50 + x) * 4 + c] == stored[((y + 20) * 100 + x + 20) * 4 + c])
            }
        }
    }

    @Test("The canvas shows what the file will hold",
        arguments: [(0, 0.0), (1, 0), (3, 6.5)], [nil, -1, 1, -2] as [Double?])
    func canvasMatchesFile(placed: (turns: Int, angle: Double), distortion: Double?) throws {
        let context = try #require(SpikeS3Support.context)
        let size = CGSize(width: 240, height: 160)
        let crop = crop(turns: placed.turns, angle: placed.angle)
        let lens = distortion.flatMap {
            // Beyond ±1: that distortion with a perspective.
            LensWarp(
                profile: [], manual: abs($0) > 1 ? 0.5 : $0,
                perspective: abs($0) > 1
                    ? LensPerspective(vertical: $0 / 2, horizontal: 0.5, aspect: 0.4)
                    : LensPerspective(), imageSize: size)
        }
        let source = try smoothTexture(size, context)
        let file = try CropPass.render(source, crop: crop, lens: lens, context: context)
        let frame = CropFrame.cropped(crop, imageSize: size, lens: lens)

        let flags = RPEngineTestFlags.enter {}  // LivePreviewRenderer reads the flags
        defer { flags.leave {} }
        let renderer = try LivePreviewRenderer(context: context)
        let canvas = try SpikeTextureIO.makeTexture(
            width: file.width + 20, height: file.height + 10, device: context.device,
            pixelFormat: .rgba16Float, usage: [.shaderRead, .shaderWrite, .renderTarget])
        var placement = PreviewPlacement(
            destinationSize: CGSize(width: canvas.width, height: canvas.height),
            imageRect: CGRect(origin: CGPoint(x: 10, y: 5), size: frame.size))
        placement.crop = frame
        let commands = try #require(context.commandQueue.makeCommandBuffer())
        try renderer.encodePresent(
            into: commands, source: source, destination: canvas, placement: placement)
        commands.commit()
        commands.waitUntilCompleted()

        let shown = try SpikeTextureIO.floatPixels(of: canvas, queue: context.commandQueue)
        let written = try SpikeTextureIO.floatPixels(of: file, queue: context.commandQueue)
        var worst: Float = 0
        for y in 0..<file.height {
            for x in 0..<file.width {
                for c in 0..<3 {
                    worst = max(
                        worst,
                        abs(shown[((y + 5) * canvas.width + x + 10) * 4 + c]
                            - written[(y * file.width + x) * 4 + c]))
                }
            }
        }
        #expect(worst < 0.004, "worst \(worst)")
        #expect(abs(shown[0] - 0.08) < 0.001, "outside is background")
    }

    @Test("An export is cropped after the graph and before the resize")
    func export() throws {
        let context = try #require(SpikeS3Support.context)
        let fixture = try ExportRendererTests.Fixture(width: 240, height: 160, context: context)
        defer { fixture.cleanUp() }
        var state = EditState()
        state.crop = crop(turns: 1)
        let flags = RPEngineTestFlags.enter {}  // ExportRenderer reads the flags
        defer { flags.leave {} }
        let renderer = try ExportRenderer(context: context)
        func export(_ settings: ExportSettings) throws -> ExportResult {
            try renderer.export(
                ExportJob(
                    sourceURL: fixture.sourceURL, editState: state, settings: settings,
                    destinationDirectory: fixture.directory))
        }
        // Turned: 160×240, of which 0.5 × 0.6.
        let full = try export(ExportSettings(format: .tiff))
        #expect(full.pixelSize == CGSize(width: 80, height: 144))
        #expect(full.renderedSize == CGSize(width: 240, height: 160))
        #expect(full.stages == [.decode, .upload, .graph, .crop, .encode, .write])
        #expect(try ExportRendererTests.decodeSize(full.url) == full.pixelSize)

        let small = try export(ExportSettings(format: .jpeg, resize: .longestEdge(72)))
        #expect(small.pixelSize == CGSize(width: 40, height: 72))
        #expect(try ExportRendererTests.decodeSize(small.url) == small.pixelSize)

        // A lens correction alone runs the pass too, and keeps the size.
        state = EditState()
        state.setSlider(LensSettings.Key.distortion, in: EditState.SectionKey.lens, to: 40)
        let straight = try export(ExportSettings(format: .tiff))
        #expect(straight.stages.contains(.crop))
        #expect(straight.pixelSize == CGSize(width: 240, height: 160))
    }

    @Test("A thumbnail shows the crop, even with no colour edit")
    func thumbnail() throws {
        try #require(MetalContext.shared != nil)
        var state = EditState()
        state.crop = PhotoCrop().fitted(to: 1, imageSize: CGSize(width: 6000, height: 4000))
        let image = LivePreviewFixture.sRGBImage(width: 240, height: 160, seed: 3)
        let request = PreviewRequest(
            originalURL: URL(fileURLWithPath: "/x/a.png"), editState: state, maxPixelSize: 256)
        let shown = EditedThumbnailRenderer().coloured(
            PreviewImage(cgImage: image, sourcePixelSize: CGSize(width: 6000, height: 4000)),
            for: request)
        #expect(shown.cgImage.width == 160 && shown.cgImage.height == 160)
    }
}
