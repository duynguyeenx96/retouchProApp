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
            "Bấm hoặc tô lên vết, máy tự tìm chỗ lành gần đó để che rồi hoà màu cho khớp."
        case .heal:
            "Tô lên vết rồi kéo vòng lấy mẫu tới chỗ mình muốn. Vân lấy từ mẫu, còn màu và sáng thì theo chỗ được vá."
        case .clone:
            "Chép y nguyên chỗ lấy mẫu sang chỗ được tô, không hoà màu. Hợp với viền áo, sợi tóc và các đường thẳng."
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

    /// Covers `points`. The source starts at `anchor` when there is one and is
    /// looked for otherwise.
    func addRetouchStroke(
        _ points: [CGPoint], mode: RetouchMode, radius: Double, feather: Double, opacity: Double,
        anchor: CGPoint? = nil, picture: CGImage? = nil
    ) async -> RetouchResult {
        guard let shot = activeShot?.id, let first = points.first else { return .gone }
        guard retouchStrokes.count < RetouchStrokes.maximumCount else { return .full }
        let shape = RetouchStroke.simplified(points, radius: radius)
        let source: RetouchSource.Choice
        if let anchor {
            source = RetouchSource.Choice(
                offset: CGVector(dx: anchor.x - first.x, dy: anchor.y - first.y),
                keepsOutline: false)
        } else {
            guard
                let found = await retouchSource(for: shape, radius: radius, picture: picture)
            else { return .noSource }
            source = found
        }
        guard activeShot?.id == shot else { return .gone }
        var strokes = retouchStrokes
        guard strokes.count < RetouchStrokes.maximumCount else { return .full }
        strokes.append(
            RetouchStroke(
                mode: mode, points: shape, radius: radius, offset: source.offset, feather: feather,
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
                for: stroke.points, radius: stroke.radius, tried: tried, picture: picture),
            activeShot?.id == shot, retouchStrokes == strokes
        else { return false }
        changeRetouchStroke(at: index) {
            $0.offset = source.offset
            $0.keepsOutline = source.keepsOutline
        }
        await commitEditState()
        return true
    }

    private func retouchSource(
        for points: [CGPoint], radius: Double, tried: [CGVector] = [], picture: CGImage?
    ) async -> RetouchSource.Choice? {
        guard let picture = picture ?? live?.picture?.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) {
            RetouchSource.choose(for: points, radius: radius, in: picture, tried: tried)
        }.value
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
