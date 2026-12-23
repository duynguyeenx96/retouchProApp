import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// The shapes the crop panel offers.
enum CropAspect: String, CaseIterable, Hashable, Sendable {
    case free, original, square, r4x5, r5x7, r2x3, r3x4, r16x9

    var title: String {
        switch self {
        case .free: "Tự do"
        case .original: "Gốc"
        case .square: "1:1"
        case .r4x5: "4:5"
        case .r5x7: "5:7"
        case .r2x3: "2:3"
        case .r3x4: "3:4"
        case .r16x9: "16:9"
        }
    }

    /// Long side over short side; `whole` is the turned photo.
    private func longOverShort(_ whole: CGSize) -> CGFloat? {
        switch self {
        case .free: nil
        case .original:
            max(whole.width, whole.height) / max(1, min(whole.width, whole.height))
        case .square: 1
        case .r4x5: 5.0 / 4
        case .r5x7: 7.0 / 5
        case .r2x3: 3.0 / 2
        case .r3x4: 4.0 / 3
        case .r16x9: 16.0 / 9
        }
    }

    /// Width over height, lying or standing as asked. `nil` for "Tự do".
    func ratio(landscape: Bool, whole: CGSize) -> CGFloat? {
        longOverShort(whole).map { landscape ? $0 : 1 / $0 }
    }

    /// Whether a crop of `size` still has this shape.
    func fits(_ size: CGSize, whole: CGSize) -> Bool {
        guard let ratio = longOverShort(whole) else { return true }
        guard size.width > 0, size.height > 0 else { return false }
        let shape = max(size.width, size.height) / min(size.width, size.height)
        return abs(ratio / shape - 1) < 0.004
    }

    /// The shape a crop already has, so the panel opens on it.
    static func matching(_ size: CGSize, whole: CGSize) -> CropAspect {
        guard size.width > 0, size.height > 0 else { return .original }
        return allCases.first { $0 != .free && $0.fits(size, whole: whole) } ?? .free
    }
}

/// Crop, straighten and turn (docs/ADR-0031).
extension EditorModel {
    var crop: PhotoCrop { activeEditState.crop }

    /// Pixel size of the open photo's preview, or `nil` before it is decoded.
    var cropImageSize: CGSize? {
        guard activeShot != nil, let size = live?.sourceSize, size.width > 0, size.height > 0
        else { return nil }
        return size
    }

    /// Memory only, like ``setSlider(_:in:to:)``; ``commitEditState()`` writes.
    func setCrop(_ crop: PhotoCrop) {
        guard activeShot != nil else { return }
        var state = activeEditState
        state.replaceCrop(crop)
        guard state != activeEditState else { return }
        replaceActiveEditState(state)
    }

    func commitCrop(_ crop: PhotoCrop) {
        setCrop(crop)
        Task { await commitEditState() }
    }

    /// Gives every selected photo the open photo's crop and angle, and nothing
    /// else. A photo standing where this one lies only takes the shape
    /// (``RPCore/PhotoCrop/adapted(from:to:)``).
    func applyCropToSelection() async {
        guard let shot = activeShot, let size = cropImageSize else { return }
        let crop = self.crop
        let targets = pasteTargetIDs.filter { $0 != shot.id }
        guard !targets.isEmpty else { return }
        let urls = Dictionary(
            uniqueKeysWithValues: project.shots.map { ($0.id, originalURL(for: $0)) })
        let result = await changeEdits(of: targets, label: "Cắt \(targets.count) ảnh") { id, state in
            guard let url = urls[id], let other = ImageDecoder.pixelSize(ofImageAt: url) else {
                return state
            }
            var state = state
            state.replaceCrop(crop.adapted(from: size, to: other))
            return state
        }
        lastSettingsMessage =
            result.failedFileNames.isEmpty
            ? "Đã cắt \(targets.count) ảnh theo \(shot.originalFileName)."
            : "Không ghi được: \(result.failedFileNames.joined(separator: ", "))"
    }
}
