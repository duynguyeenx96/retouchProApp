import CoreGraphics
import Foundation
import ImageIO

/// DNGs that macOS opens without an error and develops to black: Lightroom's
/// "lossy" ones, 8-bit JPEG data behind a linearisation table (docs/ADR-0037).
/// The preview Lightroom put in the file is what can be shown of them.
public enum UnreadableDNG {
    private struct Key: Hashable {
        var path: String
        var size: Int
        var modified: Date?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [Key: Bool] = [:]

    /// Whether only the embedded preview of the file at `url` can be read.
    /// Remembered, and quick for every file that is not such a DNG.
    public static func contains(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "dng" else { return false }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = Key(
            path: url.path, size: values?.fileSize ?? 0, modified: values?.contentModificationDate)
        lock.lock()
        let cached = known[key]
        lock.unlock()
        if let cached { return cached }
        // The system may learn to read them, so the picture has the last word.
        let answer = isLossy(url) && developsToBlack(url)
        lock.lock()
        known[key] = answer
        lock.unlock()
        return answer
    }

    /// The embedded preview, at most `maxPixelSize` on its long side.
    static func preview(of source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func developsToBlack(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        #if os(macOS)
            let small = autoreleasepool { ImageDecoder.develop(url, longEdge: 256) }
        #else
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
            ]
            let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        #endif
        guard let developed = small,
            let preview = preview(of: source, maxPixelSize: 256)
        else { return false }
        return brightest(developed) <= 2 && brightest(preview) > 16
    }

    private static func brightest(_ image: CGImage) -> Int {
        let side = 64
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return bytes.indices.lazy.filter { $0 % 4 != 0 }.map { Int(bytes[$0]) }.max() ?? 0
    }

    /// Whether the main picture (NewSubfileType 0) has compression 34892.
    static func isLossy(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 8
        else { return false }
        let little = data[0] == 0x49
        func number(_ at: Int, _ bytes: Int) -> Int? {
            guard at >= 0, at + bytes <= data.count else { return nil }
            return (0..<bytes).reduce(0) { sum, i in
                sum | Int(data[at + i]) << (8 * (little ? i : bytes - 1 - i))
            }
        }
        guard number(2, 2) == 42, let first = number(4, 4) else { return false }
        var waiting = [first]
        var seen = Set<Int>()
        while let offset = waiting.popLast(), seen.count < 32 {
            guard seen.insert(offset).inserted, let count = number(offset, 2) else { continue }
            var isMain = false
            var compression = 0
            for entry in 0..<count {
                let at = offset + 2 + 12 * entry
                guard let tag = number(at, 2), let type = number(at + 2, 2),
                    let values = number(at + 4, 4)
                else { break }
                let value = number(at + 8, type == 3 ? 2 : 4) ?? 0
                switch tag {
                case 254: isMain = value == 0
                case 259: compression = value
                case 330:
                    waiting += values == 1
                        ? [value] : (0..<min(values, 16)).compactMap { number(value + 4 * $0, 4) }
                default: break
                }
            }
            if isMain, compression == 34892 { return true }
        }
        return false
    }
}
