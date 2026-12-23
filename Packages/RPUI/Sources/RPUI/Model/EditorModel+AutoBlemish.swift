import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// "Mụn" (docs/ADR-0034): finds the marks on the selected photos' faces and lets
/// the slider decide how many of them to heal.
extension EditorModel {

    /// The photos "Tìm mụn" searches: the batch selection.
    public var blemishTargetIDs: [ShotID] { pasteTargetIDs }

    public var autoBlemishes: AutoBlemishes? { AutoBlemishes.read(activeEditState) }

    /// Photos searched side by side. Each one decodes a RAW at full size, about
    /// 1 GB while it lasts, and that decoding is where the time goes
    /// (docs/ADR-0034).
    private static let blemishSearchWidth =
        ProcessInfo.processInfo.physicalMemory >= 16 << 30 ? 3 : 2

    /// Stops a search. Nothing has been written yet.
    public func stopBlemishSearch() { blemishProgress?.isStopping = true }

    /// Searches every selected photo, then writes them all at once, so stopping
    /// halfway leaves the project as it was. One undo step per photo.
    public func findBlemishes() async {
        let targets = blemishTargetIDs
        guard !targets.isEmpty, !isPastingSettings else { return }
        isPastingSettings = true
        blemishMessage = nil
        blemishProgress = LightProgress(total: targets.count)
        defer {
            isPastingSettings = false
            blemishProgress = nil
        }

        // The search reads other photos' strokes from disk.
        await flushPendingWrites()
        var found: [ShotID: [DetectedBlemish]] = [:]
        var clean = 0
        var unread: [String] = []
        await withTaskGroup(of: (ShotID, [DetectedBlemish]?).self) { group in
            var waiting = targets.compactMap { project.shot(id: $0) }.makeIterator()
            for _ in 0..<Self.blemishSearchWidth {
                guard let shot = waiting.next() else { break }
                group.addTask { (shot.id, await self.searchBlemishes(on: shot)) }
            }
            for await (id, blemishes) in group {
                found[id] = blemishes
                if blemishes?.isEmpty == true { clean += 1 }
                blemishProgress?.done += 1
                guard blemishProgress?.isStopping != true, let shot = waiting.next() else { continue }
                group.addTask { (shot.id, await self.searchBlemishes(on: shot)) }
            }
        }
        guard blemishProgress?.isStopping != true else {
            blemishMessage = "Đã dừng, chưa ảnh nào bị thay đổi."
            return
        }
        for id in targets where found[id] == nil {
            if let shot = project.shot(id: id) { unread.append(shot.originalFileName) }
        }

        let answers = found
        let result = await changeEdits(
            of: targets.filter { answers[$0] != nil }, label: "Tìm mụn"
        ) { id, state in
            var edited = state
            let before = AutoBlemishes.read(state) ?? AutoBlemishes(marks: [])
            AutoBlemishes.write(before.updated(with: answers[id] ?? []), into: &edited)
            return edited
        }

        let marks = found.values.reduce(0) { $0 + $1.count }
        var parts = [result.failureMessage].compactMap { $0 }
        if marks > 0 {
            parts.append(
                targets.count == 1
                    ? "Tìm thấy \(marks) nốt."
                    : "Tìm thấy \(marks) nốt trên \(found.count - clean) ảnh.")
        }
        if clean > 0 {
            parts.append(
                targets.count == 1
                    ? "Không thấy nốt nào trên vùng da." : "Có \(clean) ảnh không thấy nốt nào.")
        }
        if !unread.isEmpty {
            let names = unread.prefix(3).joined(separator: ", ")
            parts.append(
                "Không nhận ra vùng da đủ lớn ở \(unread.count) ảnh: \(names)"
                    + (unread.count > 3 ? "…" : ".")
                    + " Mở ảnh đó, bấm Thêm vùng da để tô rồi tìm lại.")
        }
        blemishMessage = parts.joined(separator: " ")
    }

    /// A slider drag: memory and canvas only, ``commitEditState()`` on release.
    public func setBlemishAmount(_ amount: Double) {
        guard var auto = autoBlemishes else { return }
        auto.amount = min(Slider.range.upperBound, max(Slider.range.lowerBound, amount))
        writeAutoBlemishes(auto)
    }

    public func setHealsMoles(_ isOn: Bool) async {
        guard var auto = autoBlemishes else { return }
        auto.healsMoles = isOn
        writeAutoBlemishes(auto)
        await commitEditState()
    }

    /// "Đặt lại": forgets what was found; "Tẩy vết" spots stay.
    public func clearAutoBlemishes() async {
        guard autoBlemishes != nil else { return }
        blemishMessage = nil
        writeAutoBlemishes(nil)
        await commitEditState()
    }

    private func writeAutoBlemishes(_ auto: AutoBlemishes?) {
        var state = activeEditState
        AutoBlemishes.write(auto, into: &state)
        replaceActiveEditState(state)
    }

    /// `nil` when the file cannot be read or shows no skin large enough, found or
    /// painted in.
    ///
    /// The faces come from the canvas-sized picture, whose analysis is usually
    /// cached; the marks are looked for on the full-size one, because at canvas
    /// size a pimple is a pixel or two.
    private func searchBlemishes(on shot: Shot) async -> [DetectedBlemish]? {
        let url = originalURL(for: shot)
        let provider = live?.faceProvider ?? NoFaceInputProvider()
        let hash = shot.contentHash ?? shot.id.rawValue
        let painted = shot.id == activeShot?.id ? activeStrokes : nil
        let store = self.store
        let context = live?.renderer.context
        return await Task.detached(priority: .userInitiated) { () -> [DetectedBlemish]? in
            let longEdge = RenderQuality.preview.preferredLongEdge ?? 2048
            guard
                let small = autoreleasepool(invoking: {
                    try? ImageDecoder.decode(contentsOf: url, maxPixelSize: longEdge)
                }),
                let faces = try? await provider.faceInputs(
                    for: small, contentHash: hash, kinds: BlemishDetector.maskKinds)
            else { return nil }
            return autoreleasepool { () -> [DetectedBlemish]? in
                guard let size = ImageDecoder.pixelSize(ofImageAt: url),
                    let full = try? ImageDecoder.decode(
                        contentsOf: url, maxPixelSize: Int(max(size.width, size.height)))
                else { return nil }
                let scale = full.pixelSize.width / small.pixelSize.width
                let strokes = painted ?? (try? store.loadManualMaskStrokes(for: shot.id)) ?? []
                let correction = context.flatMap {
                    Self.correction(
                        strokes.painting(.skin), size: small.pixelSize, scale: scale, context: $0)
                }
                let usable = faces.map { $0.scaled(by: scale) }
                    .filter { BlemishDetector.canSearch($0) }
                let isPaintedIn = strokes.contains { $0.target == .skin && $0.mode == .add }
                guard !usable.isEmpty || (isPaintedIn && correction != nil) else { return nil }
                return BlemishDetector.detect(
                    in: full.cgImage, faces: usable, correction: correction)
            }
        }.value
    }

    /// The painted skin area in the pixels of a picture `scale` times `size`.
    private nonisolated static func correction(
        _ strokes: [ManualMaskStroke], size: CGSize, scale: CGFloat, context: MetalContext
    ) -> SkinCorrection? {
        guard !strokes.isEmpty else { return nil }
        do {
            guard
                let region = try SkinRegionSession.rasterize(
                    strokes, width: Int(size.width), height: Int(size.height), context: context)
            else { return nil }
            let masks = try region.masks(scale: scale)
            return SkinCorrection(
                added: masks.added, removed: masks.removed, faceWidth: region.faceWidth * scale)
        } catch {
            log.error("skin area for search failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
