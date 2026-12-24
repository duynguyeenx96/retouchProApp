import CoreGraphics
import Foundation
import RPCore
import RPEngine

extension RetouchMode {
    var title: String {
        switch self {
        case .remove: "Xoá"
        case .heal: "Vá"
        case .clone: "Sao chép"
        }
    }

    var systemImage: String {
        switch self {
        case .remove: "eraser"
        case .heal: "bandage"
        case .clone: "square.on.square"
        }
    }

    var help: String {
        switch self {
        case .remove:
            "Bấm hoặc tô trùm lên vết, máy tự tìm chỗ lành gần đó để che rồi hoà màu cho khớp. Cục lồi ở mép da cũng làm vậy."
        case .heal:
            "Giữ ⌥ và bấm vào chỗ da đẹp, rồi tô lên vết. Vân lấy từ mẫu, còn màu và sáng thì theo chỗ được vá."
        case .clone:
            "Giữ ⌥ và bấm vào chỗ muốn chép, rồi tô sang chỗ cần che. Chép y nguyên, không hoà màu, nên hợp với viền áo, sợi tóc và các đường thẳng."
        }
    }
}

/// The strokes of the "Tẩy vết" tool (docs/ADR-0053). Points are fractions of the
/// photo's long side, as in ``RPEngine/RetouchStroke``. Every change goes the way
/// of a slider: canvas now, ``commitEditState()`` for the file and one undo step.
extension EditorModel {
    public var retouchStrokes: [RetouchStroke] { RetouchStrokes.read(activeEditState) }

    /// Whether the open photo has anything the tool put there by hand.
    public var hasRetouching: Bool {
        !retouchStrokes.isEmpty || !BlemishSpots.read(activeEditState).isEmpty
    }

    enum RetouchResult: Equatable {
        case added(Int)
        /// No place on the photo can cover it.
        case noSource
        case full
        /// Another photo was opened meanwhile.
        case gone
    }

    /// Covers `points` with a place the app looks for.
    func addRetouchStroke(
        _ points: [CGPoint], mode: RetouchMode, radius: Double, feather: Double, opacity: Double,
        picture: CGImage? = nil
    ) async -> RetouchResult {
        guard let shot = activeShot?.id, !points.isEmpty else { return .gone }
        guard retouchStrokes.count < RetouchStrokes.maximumCount else { return .full }
        let shape = RetouchStroke.simplified(points, radius: radius)
        guard
            let source = await retouchSource(
                for: shape, radius: radius, mayGrow: mode == .remove, picture: picture)
        else { return .noSource }
        guard activeShot?.id == shot else { return .gone }
        var strokes = retouchStrokes
        guard strokes.count < RetouchStrokes.maximumCount else { return .full }
        strokes.append(
            RetouchStroke(
                mode: mode, points: shape, radius: source.radius ?? radius, offset: source.offset,
                feather: feather,
                opacity: opacity, keepsOutline: source.keepsOutline))
        writeRetouchStrokes(strokes)
        await commitEditState()
        return .added(strokes.count - 1)
    }

    /// Another source for a stroke, none of `tried`. `false` when there is none left.
    func findAnotherRetouchSource(
        for index: Int, tried: [CGVector], picture: CGImage? = nil
    ) async -> Bool {
        let strokes = retouchStrokes
        guard let shot = activeShot?.id, strokes.indices.contains(index) else { return false }
        let stroke = strokes[index]
        guard
            let source = await retouchSource(
                for: stroke.points, radius: stroke.radius, tried: tried,
                mayGrow: stroke.mode == .remove, picture: picture),
            activeShot?.id == shot, retouchStrokes == strokes
        else { return false }
        changeRetouchStroke(at: index) {
            $0.offset = source.offset
            $0.keepsOutline = source.keepsOutline
            $0.radius = source.radius ?? $0.radius
        }
        await commitEditState()
        return true
    }

    private func retouchSource(
        for points: [CGPoint], radius: Double, tried: [CGVector] = [], mayGrow: Bool,
        picture: CGImage?
    ) async -> RetouchSource.Choice? {
        guard let picture = picture ?? live?.picture?.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) {
            RetouchSource.choose(for: points, radius: radius, in: picture, tried: tried,
                widest: mayGrow ? RetouchSource.widestGrown : 0)
        }.value
    }

    /// Puts a stroke on the canvas while it is still being painted. Memory only, like
    /// ``changeRetouchStroke(at:_:)``. `nil` when the photo has no room for more.
    func beginRetouchStroke(_ stroke: RetouchStroke) -> Int? {
        let strokes = retouchStrokes
        guard activeShot != nil, strokes.count < RetouchStrokes.maximumCount else { return nil }
        writeRetouchStrokes(strokes + [stroke])
        return strokes.count
    }

    /// Takes away a stroke that was not finished.
    func dropRetouchStroke(at index: Int) {
        var strokes = retouchStrokes
        guard strokes.indices.contains(index) else { return }
        strokes.remove(at: index)
        writeRetouchStrokes(strokes)
    }

    /// Takes away what covers `point`: the newest stroke, or else a dot. One that
    /// "Mụn" found is left on the photo from then on. `false` when nothing is there.
    func removeRetouching(at point: CGPoint) async -> Bool {
        if let index = RetouchStrokes.index(at: point, in: retouchStrokes) {
            await removeRetouchStroke(at: index)
            return true
        }
        guard BlemishSpots.index(at: point, in: blemishSpots) != nil else { return false }
        await toggleBlemishSpot(at: point, radius: 0)
        return true
    }

    /// Memory and canvas only, for a drag; ``commitEditState()`` on release.
    func changeRetouchStroke(at index: Int, _ change: (inout RetouchStroke) -> Void) {
        var strokes = retouchStrokes
        guard strokes.indices.contains(index) else { return }
        change(&strokes[index])
        writeRetouchStrokes(strokes)
    }

    /// Moves the source, which stays on a photo of `size` (long-side fractions).
    func moveRetouchSource(at index: Int, to offset: CGVector, in size: CGSize) {
        changeRetouchStroke(at: index) { stroke in
            let box = stroke.bounds
            stroke.offset = CGVector(
                dx: min(max(0, size.width - box.maxX), max(min(0, -box.minX), offset.dx)),
                dy: min(max(0, size.height - box.maxY), max(min(0, -box.minY), offset.dy)))
        }
    }

    func removeRetouchStroke(at index: Int) async {
        var strokes = retouchStrokes
        guard strokes.indices.contains(index) else { return }
        strokes.remove(at: index)
        writeRetouchStrokes(strokes)
        await commitEditState()
    }

    /// Everything the tool put on the photo by hand. What "Mụn" found stays.
    func clearRetouching() async {
        guard hasRetouching else { return }
        var state = activeEditState
        RetouchStrokes.write([], into: &state)
        BlemishSpots.write([], into: &state)
        replaceActiveEditState(state)
        await commitEditState()
    }

    private func writeRetouchStrokes(_ strokes: [RetouchStroke]) {
        var state = activeEditState
        RetouchStrokes.write(strokes, into: &state)
        replaceActiveEditState(state)
    }
}
