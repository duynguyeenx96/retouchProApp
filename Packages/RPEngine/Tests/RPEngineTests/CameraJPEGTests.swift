import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import RPEngine

@Suite("The camera's JPEG in a RAW file")
struct CameraJPEGTests {
    /// Red on the left half, blue on the right.
    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let writer = try #require(
            CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        #expect(CGImageDestinationFinalize(writer))
        return data as Data
    }

    /// A little-endian TIFF whose first directory points at `jpeg`, as Sony's do.
    private func file(_ jpeg: Data, orientation: Int, length: Int? = nil) throws -> URL {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        }
        let tags = [(0x112, orientation), (0x201, 64), (0x202, length ?? jpeg.count)]
        var out: [UInt8] = [0x49, 0x49] + bytes(42, 2) + bytes(8, 4) + bytes(tags.count, 2)
        for (tag, value) in tags {
            out += bytes(tag, 2) + bytes(4, 2) + bytes(1, 4) + bytes(value, 4)
        }
        out += [UInt8](repeating: 0, count: 64 - out.count)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).arw")
        try (Data(out) + jpeg).write(to: url)
        return url
    }

    @Test("comes out upright, at the size asked for")
    func upright() throws {
        let url = try file(jpeg(width: 1200, height: 800), orientation: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try #require(CameraJPEG.image(in: url, longEdge: 300, least: 1000))
        #expect(image.width == 200 && image.height == 300)
        let pixels = try SpikeTextureIO.floatPixels(of: image, space: .sRGBEncoded).pixels
        // Held upright, the stored left side is the top.
        let top = (40 * 200 + 100) * 4
        let bottom = (260 * 200 + 100) * 4
        #expect(pixels[top] > 0.9 && pixels[top + 2] < 0.1)
        #expect(pixels[bottom] < 0.1 && pixels[bottom + 2] > 0.9)
    }

    @Test("is not taken when too small, cut short, or not a JPEG")
    func refused() throws {
        let picture = try jpeg(width: 1200, height: 800)
        let whole = try file(picture, orientation: 1)
        let short = try file(picture, orientation: 1, length: picture.count + 500)
        let other = try file(Data(repeating: 7, count: 5000), orientation: 1)
        defer { for url in [whole, short, other] { try? FileManager.default.removeItem(at: url) } }
        #expect(CameraJPEG.image(in: whole, longEdge: 300, least: 1201) == nil)
        #expect(CameraJPEG.image(in: short, longEdge: 300, least: 1000) == nil)
        #expect(CameraJPEG.image(in: other, longEdge: 300, least: 1000) == nil)
    }
}
