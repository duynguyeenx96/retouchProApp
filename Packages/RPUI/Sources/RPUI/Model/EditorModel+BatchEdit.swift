import Foundation
import RPCore

/// What a write over many photos did.
public struct BatchEditResult: Hashable, Sendable {
    /// Photos whose edits actually changed.
    public var written: Int { changes.count }
    public var changes: [ShotID: EditChange] = [:]
    /// Photos left exactly as they were because their edits could not be read
    /// or saved.
    public var failedFileNames: [String] = []

    public init(changes: [ShotID: EditChange] = [:], failedFileNames: [String] = []) {
        self.changes = changes
        self.failedFileNames = failedFileNames
    }

    /// "Không ghi được 5 ảnh: A.ARW, B.ARW, C.ARW…" — `nil` when all went well.
    public var failureMessage: String? {
        guard !failedFileNames.isEmpty else { return nil }
        let names = failedFileNames.prefix(3).joined(separator: ", ")
        return "Không ghi được \(failedFileNames.count) ảnh: \(names)"
            + (failedFileNames.count > 3 ? "…" : ".")
    }
}

extension EditorModel {
    /// Rewrites the edits of photos that are **not** open, one undo step each
    /// (docs/ADR-0025). One bad photo never stops the rest, but it is reported.
    ///
    /// A document that cannot be read is left alone, not replaced by a fresh
    /// one: it may be damaged but recoverable, or written by a newer build, and
    /// overwriting it would throw that photo's work away without a word.
    private func writeEdits(
        to ids: [ShotID], _ change: @escaping @Sendable (ShotID, EditState) -> EditState
    ) async -> BatchEditResult {
        let store = self.store
        let shots = ids.compactMap { project.shot(id: $0) }
        return await Task.detached {
            var result = BatchEditResult()
            for shot in shots {
                do {
                    let current = try store.loadEditState(for: shot.id)
                    let updated = change(shot.id, current)
                    guard updated != current else { continue }
                    try store.saveEditStateRecordingHistory(
                        updated, replacing: current, for: shot.id)
                    result.changes[shot.id] = EditChange(before: current, after: updated)
                } catch {
                    result.failedFileNames.append(shot.originalFileName)
                }
            }
            return result
        }.value
    }

    /// Rewrites the edits of `targets`, the open photo included: that one goes
    /// through memory so the canvas repaints, the rest through their files.
    /// Changing more than one photo makes one ``BatchEditRecord`` named `label`;
    /// `also` is a change already written that belongs to the same action.
    /// `rawSource` is how the RAW photo the values were copied from applies them:
    /// a copy has to look like it (docs/ADR-0033).
    func changeEdits(
        of targets: [ShotID], label: String, also: [ShotID: EditChange] = [:],
        rawSource: Bool? = nil, showsHidden: Bool = true,
        _ edit: @escaping @Sendable (ShotID, EditState) -> EditState
    ) async -> BatchEditResult {
        let rawIDs = Set(targets.filter(isRAWDeveloped))
        let change: @Sendable (ShotID, EditState) -> EditState = { id, state in
            var edited = edit(id, state)
            if showsHidden { edited = edited.showingGroups(changedSince: state) }
            guard rawIDs.contains(id) else { return edited }
            var marked = edited.markingRAWCorrection(after: state, replacing: true)
            if let rawSource, marked.hasCorrection { marked.correctsInRAW = rawSource }
            return marked
        }
        // The open photo may carry an uncommitted drag; write it before anything
        // reads `edits/` underneath us.
        await commitEditState()

        var result = BatchEditResult()
        let openedID = activeShot?.id
        if let openedID, targets.contains(openedID) {
            let current = activeEditState
            let updated = change(openedID, current)
            if updated != current {
                replaceActiveEditState(updated)
                await commitEditState()
                result.changes[openedID] = EditChange(before: current, after: updated)
            }
        }

        let others = targets.filter { $0 != openedID }
        if !others.isEmpty {
            let batch = await writeEdits(to: others, change)
            result.changes.merge(batch.changes) { $1 }
            result.failedFileNames = batch.failedFileNames
        }

        recordBatch(label, result.changes.merging(also) { $1 })
        await refreshEditedIndex()
        // The user may have moved to another photo while the batch ran; if that
        // photo is one the batch rewrote, what is on screen is now stale.
        if let now = activeShot?.id, now != openedID, others.contains(now) {
            await loadActiveEditState()
        }
        return result
    }
}
