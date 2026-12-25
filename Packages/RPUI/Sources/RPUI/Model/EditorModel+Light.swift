import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// What "Khớp màu" compares between two photos.
public enum ColorAnchor: String, CaseIterable, Hashable, Sendable {
    /// The light on the whole scene, read off whatever is near grey. Safe
    /// between different people, places and framings; leaves exposure alone.
    case frame
    /// The face itself, brightness included. Only right for the **same person
    /// in the same light**: measured across different backdrops it tints white
    /// clothes to make the skin agree (docs/ADR-0029).
    case skin

    public var title: String {
        switch self {
        case .frame: "Toàn ảnh"
        case .skin: "Da mặt"
        }
    }

    public var explanation: String {
        switch self {
        case .frame: "Khớp nhiệt độ và sắc độ, dùng được cho mọi ảnh."
        case .skin: "Khớp cả độ sáng, chỉ dùng khi cùng một người và cùng ánh sáng."
        }
    }
}

/// A colour of the untouched photo and what it should become.
private struct LightGoal: Sendable {
    var from: SIMD3<Double>
    var to: SIMD3<Double>
    var matchesBrightness = false
    /// Not all the way: worth a look.
    var isHeldBack = false
}

public struct LightProgress: Hashable, Sendable {
    public var done = 0
    public var total: Int
    public var isStopping = false
}

/// Auto white balance, As Shot, the white picker and "Khớp màu" (docs/ADR-0029).
///
/// All four only write the ordinary Nhiệt độ / Sắc độ / Phơi sáng sliders, one
/// undo step per photo. Every photo is measured on its **original**, so the
/// result does not depend on what its sliders held and running it twice changes
/// nothing.
extension EditorModel {

    /// The photos the panel's buttons act on: the batch selection.
    public var lightTargetIDs: [ShotID] { pasteTargetIDs }

    public var isLightBusy: Bool { isPastingSettings }

    public var colorReference: Shot? { colorReferenceID.flatMap { project.shot(id: $0) } }

    /// The photos "Khớp màu" would write: the selection without the reference.
    public var colorMatchTargetIDs: [ShotID] {
        lightTargetIDs.filter { $0 != colorReferenceID }
    }

    public func useAsColorReference(_ id: ShotID) {
        guard let shot = project.shot(id: id) else { return }
        colorReferenceID = id
        lightMessage = "Ảnh mẫu màu là \(shot.originalFileName)."
    }

    /// Stops a batch that is still measuring. Nothing has been written yet.
    public func stopLightBatch() { lightProgress?.isStopping = true }

    // MARK: - Actions

    /// "As Shot": the colour the camera wrote. Exposure is not white balance
    /// and stays.
    public func resetWhiteBalance() async {
        let targets = lightTargetIDs
        guard !targets.isEmpty, !isPastingSettings else { return }
        isPastingSettings = true
        defer { isPastingSettings = false }
        let result = await changeEdits(of: targets, label: "Trả màu As Shot") { _, state in
            var plain = LightCorrection(temperature: 0, tint: 0).applied(to: state)
            plain.anchorLook()
            return plain
        }
        lightMessage = Self.lightSummary("Đã trả màu gốc cho", result)
    }

    /// "Tự động": each photo balanced on its own.
    public func autoWhiteBalance() async {
        await applyLight(
            to: lightTargetIDs, label: "Cân bằng trắng", verb: "Đã cân bằng trắng", usesSkin: false
        ) { measured in
            guard let neutral = measured.neutral,
                let goal = AutoAdjustment.balancedNeutral(measured)
            else { return nil }
            return LightGoal(from: neutral, to: goal.color, isHeldBack: goal.isHeldBack)
        }
    }

    /// "Khớp màu": each selected photo brought to the look of the reference's
    /// light — as the reference looks **now**, with its own three sliders.
    public func matchColorToReference() async {
        guard let reference = colorReference, !isPastingSettings else { return }
        let targets = colorMatchTargetIDs
        guard !targets.isEmpty else { return }

        let state: EditState
        if reference.id == activeShot?.id {
            state = activeEditState.visible
        } else {
            let store = self.store
            let id = reference.id
            guard let saved = await Task.detached(operation: { try? store.loadEditState(for: id) }).value
            else {
                lightMessage = "Không đọc được chỉnh sửa của ảnh mẫu \(reference.originalFileName)."
                return
            }
            state = saved.visible
        }
        let anchor = colorAnchor
        isPastingSettings = true
        let measured = await measureLight(of: reference)
        isPastingSettings = false
        guard let measured else {
            lightMessage = "Không mở được ảnh mẫu \(reference.originalFileName)."
            return
        }
        guard let raw = anchor == .skin ? measured.skin : measured.neutral else {
            lightMessage =
                anchor == .skin
                ? "Ảnh mẫu không có mặt đủ rõ để lấy màu da, hãy chọn Toàn ảnh."
                : "Ảnh mẫu không có vùng nào để đo màu."
            return
        }
        let goal = await shownColor(
            raw, of: reference, state: state, withExposure: anchor == .skin)

        await applyLight(
            to: targets, label: "Khớp màu", verb: "Đã khớp màu", usesSkin: anchor == .skin,
            reference: state
        ) { measured in
            (anchor == .skin ? measured.skin : measured.neutral).map {
                LightGoal(from: $0, to: goal, matchesBrightness: anchor == .skin)
            }
        }
    }

    /// The white picker: the spot at `point` (pixels of `image`, the untouched
    /// original) becomes neutral. Returns `false` when the spot is no use.
    @discardableResult
    public func pickWhite(at point: CGPoint, in image: CGImage) async -> Bool {
        guard let shot = activeShot, !isPastingSettings else { return false }
        isPastingSettings = true
        defer { isPastingSettings = false }
        guard let color = ColorMeasurement.spot(in: image, at: point),
            let correction = await correction(
                for: LightGoal(from: color, to: SIMD3(1, 1, 1)), on: shot)
        else {
            lightMessage = "Chỗ này cháy sáng hoặc quá tối nên không đo được, hãy chọn chỗ khác."
            return false
        }
        // Another photo may have been opened while the RAW was read.
        guard activeShot?.id == shot.id else { return false }
        replaceActiveEditState(correction.applied(to: activeEditState))
        markRAWCorrection(replacing: true)
        live?.update(editState: activeEditState)
        await commitEditState()
        lightMessage =
            correction.isLimited
            ? "Điểm này lệch màu quá tầm thanh trượt nên chỉ kéo được một phần."
            : "Đã cân bằng trắng theo điểm vừa chọn."
        return true
    }

    // MARK: - Batch

    /// Measures every photo first and writes at the end, so stopping halfway
    /// leaves the project exactly as it was.
    private func applyLight(
        to targets: [ShotID], label: String, verb: String, usesSkin: Bool,
        reference: EditState? = nil, _ goal: @escaping @Sendable (ColorMeasurement) -> LightGoal?
    ) async {
        guard !targets.isEmpty, !isPastingSettings else { return }
        isPastingSettings = true
        lightMessage = nil
        lightProgress = LightProgress(total: targets.count)
        defer {
            isPastingSettings = false
            lightProgress = nil
        }

        var corrections: [ShotID: LightCorrection] = [:]
        var unmeasured: [String] = []
        var unsure = 0
        for id in targets {
            guard lightProgress?.isStopping != true else {
                lightMessage = "Đã dừng, chưa ảnh nào bị thay đổi."
                return
            }
            if let shot = project.shot(id: id) {
                if let measured = await measureLight(of: shot), let wanted = goal(measured),
                    let answer = await correction(for: wanted, on: shot)
                {
                    corrections[id] = answer
                    if answer.isLimited || wanted.isHeldBack
                        || (!usesSkin && measured.neutralTrust < 0.5)
                    {
                        unsure += 1
                    }
                } else {
                    unmeasured.append(shot.originalFileName)
                }
            }
            lightProgress?.done += 1
        }

        let answers = corrections
        let moved = reference?.correctionAfterLook
        let result = await changeEdits(
            of: targets.filter { answers[$0] != nil }, label: label
        ) { id, state in
            guard var matched = answers[id]?.applied(to: state) else { return state }
            if let moved { matched.anchorLook(moved: moved) }
            return matched
        }
        var parts = [Self.lightSummary(verb, result)]
        if !unmeasured.isEmpty {
            let names = unmeasured.prefix(3).joined(separator: ", ")
            parts.append(
                (usesSkin ? "Không thấy mặt đủ rõ ở" : "Không đo được")
                    + " \(unmeasured.count) ảnh: \(names)" + (unmeasured.count > 3 ? "…" : "."))
        }
        if unsure > 0 {
            parts.append("Có \(unsure) ảnh nên xem lại vì ít vùng trắng, xám hoặc lệch màu quá nhiều.")
        }
        lightMessage = parts.joined(separator: " ")
    }

    private static func lightSummary(_ verb: String, _ result: BatchEditResult) -> String {
        let done =
            result.written == 0 ? "Không có ảnh nào thay đổi." : "\(verb) \(result.written) ảnh."
        return [result.failureMessage, done].compactMap { $0 }.joined(separator: " ")
    }

    /// The slider values that reach `goal` on this photo: worked out for a JPEG,
    /// checked against the development itself for a RAW.
    private func correction(for goal: LightGoal, on shot: Shot) async -> LightCorrection? {
        guard
            let guess = ColorMatch.correction(
                from: goal.from, to: goal.to, matchesBrightness: goal.matchesBrightness)
        else { return nil }
        guard isRAWDeveloped(shot.id), let context = MetalContext.shared else { return guess }
        let url = originalURL(for: shot)
        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard let size = ImageDecoder.pixelSize(ofImageAt: url),
                    let response = try? RAWColorResponse(url: url, imageSize: size, context: context)
                else { return guess }
                return
                    (try? response.refined(
                        guess, from: goal.from, to: goal.to,
                        matchesBrightness: goal.matchesBrightness)) ?? guess
            }
        }.value
    }

    /// What `color` of the untouched reference looks like with the reference's
    /// own three sliders.
    private func shownColor(
        _ color: SIMD3<Double>, of shot: Shot, state: EditState, withExposure: Bool
    ) async -> SIMD3<Double> {
        let sliders = ColorSliders(state)
        let predicted = ColorMatch.apply(
            temperature: sliders.wbTemperature, tint: sliders.wbTint,
            exposure: withExposure ? sliders.exposure : 0, to: color)
        let url = originalURL(for: shot)
        guard var settings = RAWDevelopment(state, url: url), let context = MetalContext.shared
        else { return predicted }
        if !withExposure { settings.exposure = 0 }
        let wanted = settings
        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard let size = ImageDecoder.pixelSize(ofImageAt: url),
                    let response = try? RAWColorResponse(url: url, imageSize: size, context: context)
                else { return predicted }
                return (try? response.color(color, under: wanted, anyBrightness: !withExposure))
                    ?? predicted
            }
        }.value
    }

    /// Decodes and analyses at the canvas's own size, so a photo already looked
    /// at reuses its cached face analysis. `nil` when the file cannot be opened.
    private func measureLight(of shot: Shot) async -> ColorMeasurement? {
        let url = originalURL(for: shot)
        let provider = live?.faceProvider ?? NoFaceInputProvider()
        let hash = shot.contentHash ?? shot.id.rawValue
        return await Task.detached(priority: .userInitiated) { () -> ColorMeasurement? in
            let longEdge = RenderQuality.preview.preferredLongEdge ?? 2048
            guard
                let image = autoreleasepool(invoking: {
                    try? ImageDecoder.decode(contentsOf: url, maxPixelSize: longEdge)
                })
            else { return nil }
            let faces =
                (try? await provider.faceInputs(
                    for: image, contentHash: hash, kinds: ColorMeasurement.maskKinds)) ?? []
            return autoreleasepool { ColorMeasurement.measure(image.cgImage, faces: faces) }
        }.value
    }
}
