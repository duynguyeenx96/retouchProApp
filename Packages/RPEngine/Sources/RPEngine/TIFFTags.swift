import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// The tags of a TIFF file, which is what most RAW files are, read without ImageIO.
struct TIFFTags {
    typealias Entry = ArraySlice<UInt8>

    private let read: (Int, Int) -> Data
    private let isLittle: Bool
    /// The first directory.
    private(set) var first: [Int: Entry] = [:]

    /// `read(offset, count)` may return fewer bytes than asked.
    init?(_ read: @escaping (Int, Int) -> Data) {
        let header = [UInt8](read(0, 8))
        guard header.count == 8, header[0] == header[1], [0x49, 0x4D].contains(header[0]) else {
            return nil
        }
        self.read = read
        isLittle = header[0] == 0x49
        first = directory(at: number(header[4..<8]))
    }

    /// `nil` when the file cannot be opened.
    static func reading<T>(_ url: URL, _ body: (@escaping (Int, Int) -> Data) -> T) -> T? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return body { offset, count in
            try? file.seek(toOffset: UInt64(offset))
            return (try? file.read(upToCount: count)) ?? Data()
        }
    }

    private func number(_ bytes: Entry) -> Int {
        (isLittle ? Array(bytes.reversed()) : Array(bytes)).reduce(0) { $0 << 8 | Int($1) }
    }

    func values(_ entry: Entry) -> [Int]? {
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

    func directory(at offset: Int) -> [Int: Entry] {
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
}

/// The camera's own JPEG inside a RAW file, taken out by hand.
///
/// ImageIO gives it too, but on iOS the first RAW file touched after a launch, by ImageIO or
/// Core Image and for whatever purpose, blocks for 5 to 10 s (docs/ADR-0055). This does not.
enum CameraJPEG {
    /// The file's bytes, and which way the camera was held.
    private static func jpeg(_ read: @escaping (Int, Int) -> Data) -> (Data, Int)? {
        guard let tags = TIFFTags(read),
            let offset = tags.first[0x201].flatMap(tags.values)?.first,
            let length = tags.first[0x202].flatMap(tags.values)?.first,
            offset > 0, (1000...20_000_000).contains(length)
        else { return nil }
        let data = read(offset, length)
        guard data.count == length, data.prefix(2) == Data([0xFF, 0xD8]) else { return nil }
        return (data, tags.first[0x112].flatMap(tags.values)?.first ?? 1)
    }

    /// Upright, its longest edge `longEdge`, enlarged if need be. `nil` when the file has
    /// none of at least `least` pixels where Sony puts it.
    static func image(in url: URL, longEdge: Int, least: Int) -> CGImage? {
        guard ExportRenderer.isRawExtension(url.pathExtension),
            let found = TIFFTags.reading(url, jpeg) ?? nil,
            let source = CGImageSourceCreateWithData(found.0 as CFData, nil),
            let stored = CGImageSourceCreateImageAtIndex(source, 0, nil),
            max(stored.width, stored.height) >= least
        else { return nil }
        let isTurned = (5...8).contains(found.1)
        let scale = Double(longEdge) / Double(max(stored.width, stored.height))
        let width = max(1, Int((Double(stored.width) * scale).rounded()))
        let height = max(1, Int((Double(stored.height) * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: isTurned ? height : width, height: isTurned ? width : height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        context.concatenate(
            CIImage(color: .black).cropped(to: area).orientationTransform(
                for: CGImagePropertyOrientation(rawValue: UInt32(found.1)) ?? .up))
        context.draw(stored, in: area)
        return context.makeImage()
    }
}
