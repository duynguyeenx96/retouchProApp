import CryptoKit
import Foundation
import RPCore
import RPEngine

/// What to do when a photo that was already exported has changed since.
///
/// (An **unchanged** photo is not a question: its file is already right, so it
/// is skipped either way.)
public enum ExportRepeatPolicy: String, CaseIterable, Hashable, Sendable {
    /// Write the new version next to the old one, `…-1.jpg`.
    case keepBoth
    /// Overwrite the old version — only a file this project wrote, with the same
    /// settings, that nobody has touched since.
    case replace

    public var title: String {
        switch self {
        case .keepBoth: "Giữ cả hai"
        case .replace: "Thay bản cũ"
        }
    }
}

/// Reads and writes a shot's ``RPCore/ShotExportLog`` for one export run.
struct ExportLedger: Sendable {
    /// Bump when the renderer changes what the same edits look like, so photos
    /// exported before the change are not taken for finished.
    static let renderVersion = 5

    let store: ProjectStore
    let settings: ExportSettings
    let folder: URL

    /// The file an earlier run wrote for exactly this photo, these edits and
    /// these settings, in this folder — or `nil` when it has to be rendered.
    func finishedFile(
        for shot: Shot, editState: EditState, strokes: [ManualMaskStroke]
    ) -> URL? {
        guard
            let wanted = contentFingerprint(shot: shot, editState: editState, strokes: strokes),
            let record = records(for: shot).last(where: { $0.contentFingerprint == wanted }),
            record.isIntact()
        else { return nil }
        return URL(fileURLWithPath: record.path)
    }

    /// The previous version of this photo that ``ExportRepeatPolicy/replace``
    /// may overwrite.
    func replaceableFile(for shot: Shot) -> URL? {
        guard let wanted = settingsFingerprint,
            let record = records(for: shot).last(where: { $0.settingsFingerprint == wanted }),
            record.isIntact()
        else { return nil }
        return URL(fileURLWithPath: record.path)
    }

    /// Notes a finished file. Built from the job, not from the store: what
    /// matters is what was rendered, even if the document moved on meanwhile.
    func record(_ job: ExportJob, result: ExportResult, for shot: Shot) throws {
        guard let settingsFingerprint,
            let content = contentFingerprint(
                shot: shot, editState: job.editState, strokes: job.masks.brushStrokes),
            let stamp = ShotExportRecord.stamp(ofFileAt: result.url.path)
        else { return }
        // An unreadable log is replaced: it only ever saves work.
        var log = (try? store.loadExportLog(for: shot.id)) ?? ShotExportLog()
        log.add(
            ShotExportRecord(
                path: result.url.path, contentFingerprint: content,
                settingsFingerprint: settingsFingerprint, byteCount: stamp.byteCount,
                modifiedAt: stamp.modifiedAt))
        try store.saveExportLog(log, for: shot.id)
    }

    /// Records whose file sits in this run's folder.
    private func records(for shot: Shot) -> [ShotExportRecord] {
        let directory = folder.resolvingSymlinksInPath().path
        let log = (try? store.loadExportLog(for: shot.id)) ?? ShotExportLog()
        return log.records.filter {
            URL(fileURLWithPath: $0.path).deletingLastPathComponent()
                .resolvingSymlinksInPath().path == directory
        }
    }

    private var settingsFingerprint: String? { Self.digest(settings) }

    private func contentFingerprint(
        shot: Shot, editState: EditState, strokes: [ManualMaskStroke]
    ) -> String? {
        struct Content: Encodable {
            var version: Int
            var source: String
            var edits: EditState
            var strokes: [ManualMaskStroke]
            var settings: ExportSettings
        }
        return Self.digest(
            Content(
                version: Self.renderVersion, source: shot.contentHash ?? shot.id.rawValue,
                edits: editState.inFirstSchema, strokes: strokes, settings: settings))
    }

    private static func digest(_ value: some Encodable) -> String? {
        guard let data = try? RPJSON.compactEncoder.encode(value) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
