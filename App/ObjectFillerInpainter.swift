import Foundation
import RPEngine
import RPVision

/// `RPEngine.ObjectInpainting` on top of RPVision's ``ObjectFiller`` (docs/ADR-0066). The
/// model is large and seldom needed, so it is loaded for the first deletion.
actor ObjectFillerInpainter: ObjectInpainting {
    nonisolated let side = ObjectFiller.side
    private let url: URL
    private var filler: ObjectFiller?

    init(url: URL) { self.url = url }

    func prepare() {
        do {
            _ = try loaded()
        } catch {
            // The deletion itself will fail the same way and say so.
            AppLog.write("object filler did not load: \(error)")
        }
    }

    func fill(_ picture: [UInt8], hole: [UInt8]) throws -> [UInt8] {
        let filler = try loaded()
        let start = ContinuousClock.now
        let drawn = try filler.fill(picture, hole: hole)
        log("object fill", since: start)
        return drawn
    }

    private func loaded() throws -> ObjectFiller {
        if let filler { return filler }
        let start = ContinuousClock.now
        let made = try ObjectFiller(url: url)
        // The first run is much slower than the rest.
        let count = side * side
        _ = try? made.fill(
            [UInt8](repeating: 128, count: count * 4), hole: [UInt8](repeating: 0, count: count))
        filler = made
        log("object filler ready", since: start)
        return made
    }

    private func log(_ what: String, since start: ContinuousClock.Instant) {
        AppLog.write(
            "\(what): "
                + String(
                    format: "%.0f ms",
                    PersonSegmenterSubjectMaskProvider.milliseconds(since: start)))
    }
}
