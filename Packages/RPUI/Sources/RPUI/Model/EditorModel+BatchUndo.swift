import Foundation
import RPCore

/// One photo's edits before and after a batch write.
public struct EditChange: Hashable, Sendable {
    public var before: EditState
    public var after: EditState
}

/// One action that rewrote several photos: a paste, a preset, a colour match.
public struct BatchEditRecord: Hashable, Sendable {
    /// What it did, for the button's tooltip: "Dán thiết lập".
    public var label: String
    public var changes: [ShotID: EditChange]
}

/// "Hoàn tác cả lượt": takes one batch action back on every photo it changed.
///
/// The records live in memory only. Each photo's own history already holds the
/// same step on disk (docs/ADR-0025), so after reopening the project the batch
/// can still be undone photo by photo.
extension EditorModel {
    /// How many batch actions can be taken back.
    static let maximumBatchRecords = 20

    public var lastBatchEdit: BatchEditRecord? { batchUndoStack.last }
    public var nextBatchRedo: BatchEditRecord? { batchRedoStack.last }

    /// A change to the open photo alone is what the ordinary "Hoàn tác" is for.
    func recordBatch(_ label: String, _ changes: [ShotID: EditChange]) {
        guard changes.keys.contains(where: { $0 != activeShot?.id }) else { return }
        batchUndoStack.append(BatchEditRecord(label: label, changes: changes))
        batchUndoStack.removeFirst(max(0, batchUndoStack.count - Self.maximumBatchRecords))
        batchRedoStack = []
    }

    public func undoLastBatch() async {
        guard !isPastingSettings, let record = batchUndoStack.popLast() else { return }
        await step(record, forward: false)
        batchRedoStack.append(record)
    }

    public func redoLastBatch() async {
        guard !isPastingSettings, let record = batchRedoStack.popLast() else { return }
        await step(record, forward: true)
        batchUndoStack.append(record)
    }

    /// Moves every photo of `record` to the other side of its change. A photo
    /// edited since then is left alone: putting the old document back would
    /// throw that later work away.
    private func step(_ record: BatchEditRecord, forward: Bool) async {
        isPastingSettings = true
        defer { isPastingSettings = false }
        await commitEditState()
        await flushPendingWrites()

        let openedID = activeShot?.id
        var moved = 0
        var keptBack = 0
        var failed: [String] = []

        if let openedID, let change = record.changes[openedID] {
            let (from, to) = forward ? (change.before, change.after) : (change.after, change.before)
            if activeEditState == from {
                await stepOpenShot(to: to, forward: forward)
                moved += 1
            } else if activeEditState != to {
                keptBack += 1
            }
        }

        let store = self.store
        let others = record.changes.compactMap { id, change in
            id == openedID ? nil : project.shot(id: id).map { ($0, change) }
        }
        let outcome = await Task.detached { () -> (moved: Int, keptBack: Int, failed: [String]) in
            var outcome = (moved: 0, keptBack: 0, failed: [String]())
            for (shot, change) in others {
                let (from, to) =
                    forward ? (change.before, change.after) : (change.after, change.before)
                do {
                    let current = try store.loadEditState(for: shot.id)
                    if current == to { continue }
                    guard current == from else {
                        outcome.keptBack += 1
                        continue
                    }
                    try store.stepEditState(from: from, to: to, forward: forward, for: shot.id)
                    outcome.moved += 1
                } catch {
                    outcome.failed.append(shot.originalFileName)
                }
            }
            return outcome
        }.value
        moved += outcome.moved
        keptBack += outcome.keptBack
        failed += outcome.failed.sorted()

        await refreshEditedIndex()
        if let now = activeShot?.id, now != openedID, record.changes[now] != nil {
            await loadActiveEditState()
        }

        var parts = [
            BatchEditResult(failedFileNames: failed).failureMessage,
            "\(forward ? "Đã làm lại" : "Đã hoàn tác") \(moved) ảnh.",
        ].compactMap { $0 }
        if keptBack > 0 {
            parts.append("Có \(keptBack) ảnh được giữ nguyên vì đã chỉnh thêm sau đó.")
        }
        lastSettingsMessage = parts.joined(separator: " ")
    }
}

extension ProjectStore {
    /// Moves a shot that is not open from `from` to `to`. When that is exactly
    /// the shot's own next undo (or redo) step, the step is consumed, so its
    /// "Làm lại" keeps working; otherwise (a stroke was painted since) it is
    /// recorded as a new edit.
    func stepEditState(
        from: EditState, to: EditState, forward: Bool, for id: ShotID
    ) throws {
        var history = (try? loadShotHistory(for: id)) ?? ShotHistory()
        let next = forward ? history.redoSteps.last : history.undoSteps.last
        guard next == .edit(to) else {
            return try saveEditStateRecordingHistory(to, replacing: from, for: id)
        }
        // An `.edit` step only ever touches the edits, so the strokes are not read.
        var snapshot = ShotSnapshot(editState: from, strokes: [])
        _ = forward ? history.redo(&snapshot) : history.undo(&snapshot)
        try saveShotHistory(history, for: id)
        try saveEditState(to, for: id)
    }
}
