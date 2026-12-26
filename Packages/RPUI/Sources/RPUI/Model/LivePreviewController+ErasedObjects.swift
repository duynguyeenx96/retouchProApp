import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// What a line drawn on the photo means to "Xoá vật thể" (docs/ADR-0066).
public enum EraseLasso: String, CaseIterable, Hashable, Sendable {
    /// The things it goes round, with their own edges.
    case things
    /// All of what is inside it.
    case area
    /// Nothing inside it.
    case less
}

/// "Xoá vật thể" on the open photo (docs/ADR-0066).
extension LivePreviewController {
    /// The photo without the objects that were deleted before.
    private var things: [RenderMask] {
        guard let foundThings, let erasedArea, sourceSize.width > 0 else { return foundThings ?? [] }
        return foundThings.filter { thing in
            let left = erasedArea.removed(from: thing, imageSize: sourceSize)
            func size(_ mask: RenderMask) -> Int { mask.values.lazy.filter { $0 > 127 }.count }
            return size(left) * 2 > size(thing)
        }
    }

    /// Looks for everything that stands out from the open photo, once.
    public func findThings() async {
        guard foundThings == nil, !isFindingThings, let picture, let hash = openContentHash else {
            return
        }
        isFindingThings = true
        // Seconds the first time, and nobody should wait for them after "Xoá".
        if let eraser { Task.detached(priority: .utility) { await eraser.prepare() } }
        defer { isFindingThings = false }
        var found: [RenderMask] = []
        do {
            found = try await subjectProvider.people(for: picture, contentHash: hash)
            found += try await subjectProvider.things(for: picture, contentHash: hash)
        } catch {
            // A line can still be drawn round anything.
            Self.log.error("things: \(String(describing: error), privacy: .public)")
        }
        guard openContentHash == hash else { return }
        foundThings = found
        Self.log.log("things: \(found.count, privacy: .public) found")
    }

    /// - Parameter line: 0–1 across and down.
    public func pick(inside line: [CGPoint], as lasso: EraseLasso) async {
        guard let hash = openContentHash else { return }
        let size = sourceSize
        if lasso == .things { await waitForThings() }
        guard openContentHash == hash else { return }
        let (things, picked) = (things, pickedArea)
        let (area, isGuess) = await Task.detached(priority: .userInitiated) {
            () -> (RenderMask?, Bool) in
            switch lasso {
            case .things:
                if let found = ObjectPicker.inside(line, of: things, imageSize: size) {
                    return (ObjectPicker.union(picked, found), false)
                }
                return (ObjectPicker.union(picked, ObjectPicker.area(of: line, imageSize: size)), true)
            case .area:
                return (ObjectPicker.union(picked, ObjectPicker.area(of: line, imageSize: size)), false)
            case .less:
                return (ObjectPicker.without(ObjectPicker.area(of: line, imageSize: size), in: picked), false)
            }
        }.value
        guard openContentHash == hash else { return }
        pickedArea = area
        pickMessage = isGuess ? "Không nhận ra vật thể nào trong đó, nên lấy cả vùng bạn khoanh." : nil
    }

    /// A click takes the thing under it, and a second one gives it back.
    public func pick(at point: CGPoint) async {
        guard let hash = openContentHash else { return }
        await waitForThings()
        guard openContentHash == hash else { return }
        let (things, picked, size) = (things, pickedArea, sourceSize)
        let (found, area) = await Task.detached(priority: .userInitiated) {
            () -> (Bool, RenderMask?) in
            guard let thing = ObjectPicker.at(point, of: things, imageSize: size) else {
                return (false, picked)
            }
            let isPicked = picked.map { ObjectPicker.at(point, of: [$0], imageSize: size) != nil }
            return (
                true,
                isPicked == true
                    ? ObjectPicker.without(thing, in: picked) : ObjectPicker.union(picked, thing)
            )
        }.value
        guard openContentHash == hash else { return }
        pickedArea = area
        pickMessage = found ? nil : "Không nhận ra vật thể nào ở đây. Khoanh một vòng quanh nó nhé."
    }

    public func forgetPick() {
        pickedArea = nil
        pickMessage = nil
    }

    /// The edge of what is picked, ready for the document.
    func pickedOutline() async -> [[CGPoint]] {
        guard let pickedArea else { return [] }
        do {
            return try await subjectProvider.outline(of: pickedArea)
        } catch {
            Self.log.error("outline: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    private func waitForThings() async {
        await findThings()
        while isFindingThings, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
    }

    // MARK: - Filling

    /// Works out what stands where objects were deleted, whenever that list changes.
    func refreshErased() {
        let objects = editState.erasedObjects
        guard objects != filledObjects else { return }
        filledObjects = objects
        erasedArea = ErasedArea(editState)
        if let builder = localMaskBuilder {
            localMaskBuilder = LocalMaskBuilder(builder.sources, erased: erasedArea)
            localCoverage = [:]
        }
        eraseFailure = nil
        guard !objects.isEmpty else {
            fills = []
            isErasing = false
            return
        }
        guard let eraser, let photoURL, let hash = openContentHash else {
            eraseFailure = "Thiếu mô hình xoá vật thể trong bản cài này."
            return
        }
        isErasing = true
        Task {
            let start = ContinuousClock.now
            do {
                let made = try await eraser.fills(for: objects, of: photoURL, contentHash: hash)
                guard openContentHash == hash, filledObjects == objects else { return }
                fills = made
                Self.log.log(
                    "erase: \(made.count, privacy: .public) object(s) in \(String(describing: ContinuousClock.now - start), privacy: .public)")
            } catch {
                guard openContentHash == hash, filledObjects == objects else { return }
                Self.log.error("erase failed: \(String(describing: error), privacy: .public)")
                eraseFailure = "Chưa xoá được vật thể này. Bạn thử hoàn tác rồi khoanh lại nhé."
            }
            isErasing = false
            invalidate()
        }
    }

    /// `mask` without what was deleted. The same answer until either changes.
    func kept(_ mask: RenderMask?, _ name: String) -> RenderMask? {
        guard let mask, let erasedArea else { return mask }
        if let known = keptMasks[name], known.area == erasedArea, known.from == mask { return known.kept }
        let kept = erasedArea.removed(from: mask, imageSize: sourceSize)
        keptMasks[name] = KeptMask(area: erasedArea, from: mask, kept: kept)
        return kept
    }

    struct KeptMask {
        var area: ErasedArea
        var from: RenderMask
        var kept: RenderMask
    }

    /// What is picked, in red.
    var pickedLayer: LocalMaskLayer? {
        pickedArea.map {
            LocalMaskLayer(LocalMask(id: "picked object", parts: []), coverage: $0, isTint: true)
        }
    }

    func forgetErased() {
        fills = []
        filledObjects = []
        erasedArea = nil
        keptMasks = [:]
        foundThings = nil
        isErasing = false
        eraseFailure = nil
        forgetPick()
    }
}
