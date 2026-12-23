import Foundation
import RPCore

/// The lens tables a Sony camera writes into its RAW files, tags 0x7032,
/// 0x7035 and 0x7037 of the first SubIFD (docs/ADR-0043).
public enum LensProfileReader {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [URL: LensProfile?] = [:]

    /// The profile in the file at `url`, or `nil` when it carries none. Read
    /// once per file, a few hundred bytes of it.
    public static func profile(of url: URL) -> LensProfile? {
        guard url.pathExtension.lowercased() == "arw" else { return nil }
        lock.lock()
        let cached = known[url]
        lock.unlock()
        if let cached { return cached }
        // A file that cannot be opened now may be there later.
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let found = parse { offset, count in
            try? file.seek(toOffset: UInt64(offset))
            return (try? file.read(upToCount: count)) ?? Data()
        }
        lock.lock()
        known[url] = .some(found)
        lock.unlock()
        return found
    }

    /// `read(offset, count)` may return fewer bytes than asked.
    static func parse(_ read: (Int, Int) -> Data) -> LensProfile? {
        let header = [UInt8](read(0, 8))
        guard header.count == 8, header[0] == header[1], [0x49, 0x4D].contains(header[0]) else {
            return nil
        }
        let isLittle = header[0] == 0x49
        func number(_ bytes: ArraySlice<UInt8>) -> Int {
            (isLittle ? Array(bytes.reversed()) : Array(bytes)).reduce(0) { $0 << 8 | Int($1) }
        }
        func values(_ entry: ArraySlice<UInt8>) -> [Int]? {
            let start = entry.startIndex
            let type = number(entry[start + 2..<start + 4])
            let count = number(entry[start + 4..<start + 8])
            // SHORT, LONG, SSHORT, SLONG, IFD.
            guard let size = [3: 2, 4: 4, 8: 2, 9: 4, 13: 4][type], (1...256).contains(count) else {
                return nil
            }
            var bytes = entry[start + 8..<start + 12]
            if count * size > 4 {
                bytes = ArraySlice([UInt8](read(number(bytes), count * size)))
            }
            guard bytes.count >= count * size else { return nil }
            return (0..<count).map { index in
                let at = bytes.startIndex + index * size
                let value = number(bytes[at..<at + size])
                let isSigned = type == 8 || type == 9
                return isSigned && value >= 1 << (size * 8 - 1) ? value - 1 << (size * 8) : value
            }
        }
        func directory(at offset: Int) -> [Int: ArraySlice<UInt8>] {
            let head = [UInt8](read(offset, 2))
            guard offset >= 8, head.count == 2 else { return [:] }
            let count = number(head[...])
            let bytes = [UInt8](read(offset + 2, count * 12))
            guard count <= 512, bytes.count == count * 12 else { return [:] }
            return (0..<count).reduce(into: [:]) { entries, index in
                let entry = bytes[index * 12..<(index + 1) * 12]
                entries[number(entry.prefix(2))] = entry
            }
        }
        /// A table with its own length written in front.
        func table(_ entry: ArraySlice<UInt8>?) -> [Int] {
            guard let all = entry.flatMap(values), let count = all.first, count >= 2,
                all.count > count
            else { return [] }
            return Array(all[1...count])
        }

        let first = directory(at: number(header[4..<8]))
        guard let sub = first[0x14A].flatMap(values)?.first else { return nil }
        let tags = directory(at: sub)
        let distortion = table(tags[0x7037]).map { Double($0) / 16384 + 1 }
        let falloff = table(tags[0x7032]).map {
            pow(2, 0.5 - pow(2, Double($0) / 8192 - 1))
        }
        // Red, then blue.
        let fringes = table(tags[0x7035]).map { Double($0) / 2_097_152 + 1 }
        // A table that says something no lens does is a table read wrongly.
        guard distortion.allSatisfy({ (0.5...1.5).contains($0) }),
            falloff.allSatisfy({ (0.05...1.5).contains($0) }),
            fringes.allSatisfy({ (0.98...1.02).contains($0) }), fringes.count % 2 == 0,
            !(distortion.isEmpty && falloff.isEmpty && fringes.isEmpty)
        else { return nil }
        return LensProfile(
            distortion: distortion, red: Array(fringes.prefix(fringes.count / 2)),
            blue: Array(fringes.suffix(fringes.count / 2)), falloff: falloff)
    }
}
