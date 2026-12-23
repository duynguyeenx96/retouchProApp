import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// A small in-memory cache in front of ``RPEngine/PreviewRendering``.
///
/// Two reasons it exists rather than each view calling the renderer:
///
/// - a filmstrip scrolling over 400 shots would otherwise re-decode the same
///   JPEG on every appearance;
/// - the before/after control asks for the same image twice (once with the
///   edits, once without) and, while the Phase 1 renderer ignores `EditState`,
///   those are literally the same request.
///
/// Bounded by **bytes**, in two pools. A 256 px thumbnail is about 0.2 MB and a
/// 2048 px canvas image about 11 MB; one count for both meant 120 previews could
/// hold 1.3 GB, while a 300-photo grid pushed its own thumbnails out. Separate
/// budgets also mean that stepping through photos in the editor never empties
/// the grid.
public actor PreviewImageCache {
    public struct Key: Hashable, Sendable {
        var path: String
        var maxPixelSize: Int
        var editStateFingerprint: String
    }

    private let renderer: any PreviewRendering
    private var thumbnails: Pool
    private var previews: Pool
    /// In-flight loads, so two views asking for the same image decode once.
    private var inFlight: [Key: Task<PreviewImage, any Error>] = [:]

    /// The defaults hold roughly 500 thumbnails and a dozen canvas previews.
    public init(
        renderer: any PreviewRendering = PassthroughPreviewRenderer(),
        thumbnailByteLimit: Int = 96 << 20, previewByteLimit: Int = 144 << 20
    ) {
        self.renderer = renderer
        self.thumbnails = Pool(byteLimit: thumbnailByteLimit)
        self.previews = Pool(byteLimit: previewByteLimit)
    }

    public func image(for request: PreviewRequest) async throws -> PreviewImage {
        let key = Self.key(for: request, renderer: renderer)
        if let cached = lookUp(key) { return cached }
        if let running = inFlight[key] {
            return try await running.value
        }
        let renderer = self.renderer
        let task = Task<PreviewImage, any Error> {
            try await renderer.renderPreview(request)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let image = try await task.value
        store(image, for: key)
        return image
    }

    public func cachedImage(for request: PreviewRequest) -> PreviewImage? {
        lookUp(Self.key(for: request, renderer: renderer))
    }

    public func removeAll() {
        thumbnails.removeAll()
        previews.removeAll()
    }

    // MARK: - Private

    /// The cache key folds in the `EditState` only when the renderer actually
    /// honours it. With the Phase 1 passthrough renderer the fingerprint is
    /// constant, so the "before" and "after" requests share one entry — the
    /// same fact the before/after UI states out loud.
    private static func key(for request: PreviewRequest, renderer: any PreviewRendering) -> Key {
        Key(
            path: request.originalURL.standardizedFileURL.path,
            maxPixelSize: request.maxPixelSize,
            editStateFingerprint: renderer.appliesEditState
                ? fingerprint(of: request.editState)
                : "passthrough"
        )
    }

    private static func fingerprint(of state: EditState) -> String {
        guard let data = try? RPJSON.encoder.encode(state) else { return "?" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func isThumbnail(_ key: Key) -> Bool {
        key.maxPixelSize <= PassthroughPreviewRenderer.thumbnailPixelLimit
    }

    private func lookUp(_ key: Key) -> PreviewImage? {
        Self.isThumbnail(key) ? thumbnails.image(for: key) : previews.image(for: key)
    }

    private func store(_ image: PreviewImage, for key: Key) {
        if Self.isThumbnail(key) {
            thumbnails.store(image, for: key)
        } else {
            previews.store(image, for: key)
        }
    }

    /// Least-recently-used images under a byte budget. Always keeps the newest
    /// one, however large.
    private struct Pool {
        let byteLimit: Int
        private var entries: [Key: (image: PreviewImage, bytes: Int, lastUse: UInt64)] = [:]
        private var totalBytes = 0
        private var clock: UInt64 = 0

        init(byteLimit: Int) { self.byteLimit = byteLimit }

        mutating func image(for key: Key) -> PreviewImage? {
            guard let entry = entries[key] else { return nil }
            clock += 1
            entries[key]?.lastUse = clock
            return entry.image
        }

        mutating func store(_ image: PreviewImage, for key: Key) {
            clock += 1
            let bytes = image.cgImage.bytesPerRow * image.cgImage.height
            totalBytes += bytes - (entries[key]?.bytes ?? 0)
            entries[key] = (image, bytes, clock)
            while totalBytes > byteLimit, entries.count > 1,
                let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })
            {
                entries[oldest.key] = nil
                totalBytes -= oldest.value.bytes
            }
        }

        mutating func removeAll() {
            entries.removeAll()
            totalBytes = 0
        }
    }
}
