import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

@Suite("Preview cache budget")
struct PreviewImageCacheBudgetTests {
    /// Returns an image as large as asked and counts how often it is asked.
    actor Counter {
        var renders: [String: Int] = [:]
        func add(_ name: String) { renders[name, default: 0] += 1 }
    }

    struct CountingRenderer: PreviewRendering {
        let counter = Counter()
        var appliesEditState: Bool { false }
        var preferredPreviewPixelSize: Int { 2048 }

        func renderPreview(_ request: PreviewRequest) async throws -> PreviewImage {
            await counter.add(request.originalURL.lastPathComponent)
            let side = request.maxPixelSize
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return PreviewImage(
                cgImage: context.makeImage()!, sourcePixelSize: CGSize(width: side, height: side))
        }
    }

    private func request(_ name: String, _ size: Int) -> PreviewRequest {
        PreviewRequest(originalURL: URL(fileURLWithPath: "/x/\(name)"), maxPixelSize: size)
    }

    @Test("Canvas previews stay under their budget, oldest out first, and never evict thumbnails")
    func budgets() async throws {
        let renderer = CountingRenderer()
        let big = 1024 * 1024 * 4
        let cache = PreviewImageCache(
            renderer: renderer, thumbnailByteLimit: 1 << 20, previewByteLimit: 2 * big)
        _ = try await cache.image(for: request("thumb", 256))
        for name in ["a", "b"] { _ = try await cache.image(for: request(name, 1024)) }
        _ = try await cache.image(for: request("a", 1024))  // a is now the newer one
        _ = try await cache.image(for: request("c", 1024))  // pushes b out

        #expect(await cache.cachedImage(for: request("a", 1024)) != nil)
        #expect(await cache.cachedImage(for: request("b", 1024)) == nil)
        #expect(await cache.cachedImage(for: request("c", 1024)) != nil)
        #expect(await cache.cachedImage(for: request("thumb", 256)) != nil)
        #expect(await renderer.counter.renders == ["thumb": 1, "a": 1, "b": 1, "c": 1])
    }
}
