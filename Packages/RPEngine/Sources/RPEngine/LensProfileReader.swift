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
        guard let found = TIFFTags.reading(url, parse) else { return nil }
        lock.lock()
        known[url] = .some(found)
        lock.unlock()
        return found
    }

    /// `read(offset, count)` may return fewer bytes than asked.
    static func parse(_ read: @escaping (Int, Int) -> Data) -> LensProfile? {
        guard let file = TIFFTags(read) else { return nil }
        /// A table with its own length written in front.
        func table(_ entry: ArraySlice<UInt8>?) -> [Int] {
            guard let all = entry.flatMap(file.values), let count = all.first, count >= 2,
                all.count > count
            else { return [] }
            return Array(all[1...count])
        }

        guard let sub = file.first[0x14A].flatMap(file.values)?.first else { return nil }
        let tags = file.directory(at: sub)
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
