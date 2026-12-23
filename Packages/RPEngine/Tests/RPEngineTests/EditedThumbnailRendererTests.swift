import CoreGraphics
import Foundation
import Testing

import RPCore
@testable import RPEngine

@Suite("Edited thumbnails", .serialized)
struct EditedThumbnailRendererTests {
    private struct Grey: PreviewRendering {
        var appliesEditState: Bool { false }
        func renderPreview(_ request: PreviewRequest) async throws -> PreviewImage {
            Self.image(for: request)
        }

        static func image(for request: PreviewRequest) -> PreviewImage {
            let side = min(request.maxPixelSize, 600)
            let context = CGContext(
                data: nil, width: side, height: side / 2, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
            return PreviewImage(
                cgImage: context.makeImage()!, sourcePixelSize: CGSize(width: 6000, height: 3000))
        }
    }

    private func red(_ image: CGImage) -> Int {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0])
    }

    private func request(_ size: Int, exposure: Double) -> PreviewRequest {
        var state = EditState()
        state.setSlider("exposure", in: EditState.SectionKey.color, to: exposure)
        return PreviewRequest(
            originalURL: URL(fileURLWithPath: "/x/a.png"), editState: state, maxPixelSize: size)
    }

    @Test("Exposure shows at grid size; canvas-size requests stay the original")
    func colour() throws {
        try #require(MetalContext.shared != nil)
        let renderer = EditedThumbnailRenderer(original: Grey())
        // Synchronous under the flag lock: awaiting here deadlocks the suites
        // waiting for it.
        let images = try RPEngineTestFlags.exclusive { () throws -> [PreviewImage] in
            RPEngineFeatureFlags.enableColorRenderGraph()
            defer { RPEngineFeatureFlags.disableColorRenderGraph() }
            return [(256, 0.0), (256, 20), (2048, 20)].map { size, exposure in
                let request = request(size, exposure: exposure)
                return renderer.coloured(Grey.image(for: request), for: request)
            }
        }
        let (plain, bright, canvas) = (images[0], images[1], images[2])

        #expect(abs(red(plain.cgImage) - 102) <= 1)
        // +20 is +1 EV: 0.4 sRGB → 0.1329 linear → doubled → 0.553 sRGB.
        #expect(abs(red(bright.cgImage) - 141) <= 2)
        #expect(abs(red(canvas.cgImage) - 102) <= 1)
        #expect(bright.cgImage.width == 256 && bright.cgImage.height == 128)
        #expect(bright.sourcePixelSize == CGSize(width: 6000, height: 3000))
    }
}
