import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// "Tự động" (docs/ADR-0051): light, white balance, lens profile, marks and skin in
/// one press, each worked out from the photo itself.
extension EditorModel {
    /// The photos the button acts on: the batch selection.
    public var autoTargetIDs: [ShotID] { pasteTargetIDs }

    private struct AutoResult: Sendable {
        var values: AutoAdjustment.Values
        /// `nil` when there was no skin to search.
        var blemishes: [DetectedBlemish]?
    }

    /// Photos worked on side by side; each decodes a RAW at full size.
    private static let autoWidth = ProcessInfo.processInfo.physicalMemory >= 16 << 30 ? 3 : 2

    /// Stops a run. Nothing has been written yet.
    public func stopAuto() { autoProgress?.isStopping = true }

    /// Measures every selected photo on its original, then writes them all at once:
    /// one undo step per photo, and "Hoàn tác cả lượt" for a selection. Pressing it
    /// again gives the same answer.
    public func autoAdjust() async {
        let targets = autoTargetIDs
        guard !targets.isEmpty, !isPastingSettings else { return }
        isPastingSettings = true
        lastSettingsMessage = nil
        autoProgress = LightProgress(total: targets.count)
        defer {
            isPastingSettings = false
            autoProgress = nil
        }

        // The search for marks reads other photos' strokes from disk.
        await flushPendingWrites()
        var found: [ShotID: AutoResult] = [:]
        await withTaskGroup(of: (ShotID, AutoResult?).self) { group in
            var waiting = targets.compactMap { project.shot(id: $0) }.makeIterator()
            for _ in 0..<Self.autoWidth {
                guard let shot = waiting.next() else { break }
                group.addTask { (shot.id, await self.autoResult(for: shot)) }
            }
            for await (id, result) in group {
                found[id] = result
                autoProgress?.done += 1
                guard autoProgress?.isStopping != true, let shot = waiting.next() else { continue }
                group.addTask { (shot.id, await self.autoResult(for: shot)) }
            }
        }
        guard autoProgress?.isStopping != true else {
            lastSettingsMessage = "Đã dừng, chưa ảnh nào bị thay đổi."
            return
        }

        let answers = found
        let result = await changeEdits(
            of: targets.filter { answers[$0] != nil }, label: "Tự động"
        ) { id, state in
            guard let answer = answers[id] else { return state }
            var edited = answer.values.applied(to: state)
            if let blemishes = answer.blemishes {
                let before = AutoBlemishes.read(state) ?? AutoBlemishes(marks: [])
                AutoBlemishes.write(before.updated(with: blemishes), into: &edited)
            }
            return edited
        }

        var parts = [result.failureMessage].compactMap { $0 }
        let unread = targets.filter { answers[$0] == nil }.compactMap { project.shot(id: $0) }
        if !unread.isEmpty {
            let names = unread.prefix(3).map(\.originalFileName).joined(separator: ", ")
            parts.append(
                "Không mở được \(unread.count) ảnh: \(names)" + (unread.count > 3 ? "…" : "."))
        }
        let faceless = answers.values.filter { $0.values.skin == nil }.count
        if faceless > 0 {
            parts.append(
                targets.count == 1
                    ? "Không thấy mặt đủ rõ nên chỉ chỉnh màu và ống kính."
                    : "Có \(faceless) ảnh không thấy mặt đủ rõ nên chỉ được chỉnh màu và ống kính.")
        }
        if targets.count > 1 {
            parts.append("Đã tự động chỉnh \(result.written) ảnh.")
        }
        lastSettingsMessage = parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// `nil` when the file cannot be opened.
    private func autoResult(for shot: Shot) async -> AutoResult? {
        let url = originalURL(for: shot)
        let provider = live?.faceProvider ?? NoFaceInputProvider()
        let hash = shot.contentHash ?? shot.id.rawValue
        let context = MetalContext.shared
        let isRAW = isRAWDeveloped(shot.id)
        let values = await Task.detached(priority: .userInitiated) {
            () -> AutoAdjustment.Values? in
            let longEdge = RenderQuality.preview.preferredLongEdge ?? 2048
            guard
                let image = autoreleasepool(invoking: {
                    try? ImageDecoder.decode(contentsOf: url, maxPixelSize: longEdge)
                })
            else { return nil }
            let faces =
                (try? await provider.faceInputs(
                    for: image, contentHash: hash, kinds: AutoAdjustment.maskKinds)) ?? []
            return autoreleasepool {
                var response: RAWColorResponse?
                if isRAW, let context, let size = ImageDecoder.pixelSize(ofImageAt: url) {
                    response = try? RAWColorResponse(url: url, imageSize: size, context: context)
                }
                return AutoAdjustment.values(
                    for: image.cgImage, faces: faces.filter { !$0.isSkinOnly }, response: response,
                    lensProfile: LensProfileReader.profile(of: url), context: context)
            }
        }.value
        guard let values else { return nil }
        return AutoResult(
            values: values, blemishes: values.skin == nil ? nil : await searchBlemishes(on: shot))
    }
}
