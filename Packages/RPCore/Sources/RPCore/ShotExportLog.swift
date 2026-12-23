import Foundation

/// One file this project exported from a shot, and what it was made from.
///
/// It lets a second run of the same batch tell "this photo is already done"
/// from "this photo changed", instead of writing `DSC01234_retouch-1.jpg` next
/// to an identical file. It lives in the project only; the exported file itself
/// still carries no link back (docs/ADR-0025).
public struct ShotExportRecord: Codable, Hashable, Sendable {
    /// Absolute path of the written file.
    public var path: String
    /// Everything that decides the pixels: edits, strokes, source, settings.
    public var contentFingerprint: String
    /// The export settings alone — two records that share it are the same
    /// *kind* of file (same format, size, quality), so one may supersede the
    /// other.
    public var settingsFingerprint: String
    public var byteCount: Int
    /// Modification time as written, seconds since the reference date.
    public var modifiedAt: Double

    public init(
        path: String, contentFingerprint: String, settingsFingerprint: String, byteCount: Int,
        modifiedAt: Double
    ) {
        self.path = path
        self.contentFingerprint = contentFingerprint
        self.settingsFingerprint = settingsFingerprint
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
    }

    /// Whether the file is still there exactly as this app wrote it. A file
    /// the user has since edited, replaced or deleted is no longer ours to
    /// count as done, and never ours to overwrite.
    public func isIntact(fileManager: FileManager = .default) -> Bool {
        guard let found = Self.stamp(ofFileAt: path, fileManager: fileManager) else { return false }
        return found.byteCount == byteCount && abs(found.modifiedAt - modifiedAt) < 0.01
    }

    public static func stamp(
        ofFileAt path: String, fileManager: FileManager = .default
    ) -> (byteCount: Int, modifiedAt: Double)? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
            let size = (attributes[.size] as? NSNumber)?.intValue,
            let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return (size, modified.timeIntervalSinceReferenceDate)
    }
}

/// `edits/<shot id>.exports.json`, oldest first.
public struct ShotExportLog: Hashable, Sendable {
    public static let currentFormatVersion = 1

    public var records: [ShotExportRecord]

    public init(records: [ShotExportRecord] = []) { self.records = records }

    /// Adds `record`, dropping an older one for the same path.
    public mutating func add(_ record: ShotExportRecord) {
        records.removeAll { $0.path == record.path }
        records.append(record)
    }
}

extension ShotExportLog: Codable {
    private enum CodingKeys: String, CodingKey { case formatVersion, records }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .formatVersion)
        guard version <= Self.currentFormatVersion else {
            throw ProjectStoreError.unsupportedFormatVersion(
                found: version, supported: Self.currentFormatVersion)
        }
        records = try container.decodeIfPresent([ShotExportRecord].self, forKey: .records) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(records, forKey: .records)
    }
}

extension ProjectStore {
    public func exportLogURL(for shotID: ShotID) -> URL {
        editsURL.appendingPathComponent("\(shotID.rawValue)\(ProjectBundle.exportLogSuffix)")
    }

    /// Empty when the shot was never exported.
    public func loadExportLog(
        for shotID: ShotID, fileManager: FileManager = .default
    ) throws -> ShotExportLog {
        let url = exportLogURL(for: shotID)
        guard fileManager.fileExists(atPath: url.path) else { return ShotExportLog() }
        return try RPJSON.decoder.decode(ShotExportLog.self, from: try Data(contentsOf: url))
    }

    public func saveExportLog(
        _ log: ShotExportLog, for shotID: ShotID, fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(at: editsURL, withIntermediateDirectories: true)
        try writer.write(
            try RPJSON.compactEncoder.encode(log), to: exportLogURL(for: shotID))
    }
}
