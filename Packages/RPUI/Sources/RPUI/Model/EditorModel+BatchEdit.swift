import Foundation
import RPCore

/// What a write over many photos did.
public struct BatchEditResult: Hashable, Sendable {
    /// Photos whose edits actually changed.
    public var written = 0
    /// Photos left exactly as they were because their edits could not be read
    /// or saved.
    public var failedFileNames: [String] = []

    public init(written: Int = 0, failedFileNames: [String] = []) {
        self.written = written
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
    func writeEdits(
        to ids: [ShotID], _ change: @escaping @Sendable (EditState) -> EditState
    ) async -> BatchEditResult {
        let store = self.store
        let shots = ids.compactMap { project.shot(id: $0) }
        return await Task.detached {
            var result = BatchEditResult()
            for shot in shots {
                do {
                    let current = try store.loadEditState(for: shot.id)
                    let updated = change(current)
                    guard updated != current else { continue }
                    try store.saveEditStateRecordingHistory(
                        updated, replacing: current, for: shot.id)
                    result.written += 1
                } catch {
                    result.failedFileNames.append(shot.originalFileName)
                }
            }
            return result
        }.value
    }
}
