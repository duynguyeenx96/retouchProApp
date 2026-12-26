import CoreGraphics
import CryptoKit
import Foundation

/// Fills on disk, so that a photo opens and exports without the model having to load. Only a
/// shortcut: whatever is missing or unreadable is made again from the photo.
struct EraseFillStore: Sendable {
    /// Changes with the model or with how a fill is made.
    static let version = "lama8-1"
    static let mostFiles = 200

    let folder: URL

    static let standard = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        .map { EraseFillStore(folder: $0.appendingPathComponent("ErasedObjects", isDirectory: true)) }

    private struct Header: Codable {
        var frame: CGRect
        var side: Int
        var grain: Double
        var fileWidth: Double
    }

    private func url(_ key: String) -> URL {
        let name = SHA256.hash(data: Data("\(Self.version) \(key)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension("fill")
    }

    func read(_ key: String) -> EraseFill? {
        guard let data = try? Data(contentsOf: url(key)), let line = data.firstIndex(of: 10),
            let header = try? JSONDecoder().decode(Header.self, from: data[..<line]),
            let pixels = try? (Data(data[(line + 1)...]) as NSData).decompressed(using: .lzfse),
            header.side > 0, pixels.length == header.side * header.side * 4
        else { return nil }
        return EraseFill(
            key: key, frame: header.frame, side: header.side, pixels: [UInt8](pixels as Data),
            grain: header.grain, fileWidth: header.fileWidth)
    }

    func write(_ fill: EraseFill) {
        let header = Header(
            frame: fill.frame, side: fill.side, grain: fill.grain, fileWidth: fill.fileWidth)
        guard var data = try? JSONEncoder().encode(header),
            let pixels = try? (Data(fill.pixels) as NSData).compressed(using: .lzfse)
        else { return }
        data.append(10)
        data.append(pixels as Data)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: url(fill.key), options: .atomic)
        prune()
    }

    private func prune() {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > Self.mostFiles else { return }
        let dated = files.map {
            ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 < $1.1 }
        for (file, _) in dated.prefix(files.count - Self.mostFiles) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
