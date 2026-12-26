import CoreGraphics
import Foundation
import RPCore
import simd

/// The model that imagines what was behind something. Lives outside RPEngine, like every
/// other model (docs/ADR-0009).
public protocol ObjectInpainting: Sendable {
    /// Pictures go in and come out this many pixels square.
    var side: Int { get }
    /// `picture` is RGBA, `hole` one byte a pixel: 255 where to fill. Both `side` square.
    func fill(_ picture: [UInt8], hole: [UInt8]) async throws -> [UInt8]
    /// Loads what it needs, ahead of the first fill.
    func prepare() async
}

extension ObjectInpainting {
    public func prepare() async {}
}

/// What stands in the place of one deleted object, at whatever size the photo is drawn.
public struct EraseFill: Sendable, Equatable {
    /// Same key, same pixels.
    public var key: String
    /// 0–1 across and down.
    public var frame: CGRect
    public var side: Int
    /// sRGB; the last byte says how much of the photo it covers. Where that is 0 the photo's
    /// own pixels are, before any development.
    public var pixels: [UInt8]
    /// The noise the photo has here and the fill lacks, per pixel of the file.
    public var grain: Double
    /// Pixels the photo's file has across.
    public var fileWidth: Double

    public static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.frame == b.frame }
}

/// Fills the places of deleted objects, one after another, and remembers what it made.
public actor ObjectEraser {
    public enum Failure: Error { case nothingToFill }

    /// The longest side the file is read at.
    #if os(iOS)
        static let longestSide = 6144
    #else
        static let longestSide = 16384
    #endif
    static let mostKept = 64

    private let model: any ObjectInpainting
    private let decode: @Sendable (URL, Int) throws -> CGImage
    private var made: [(key: String, fill: EraseFill)] = []
    private var last: Task<[EraseFill], any Error>?
    private let store: EraseFillStore?

    public init(
        model: any ObjectInpainting,
        decode: @escaping @Sendable (URL, Int) throws -> CGImage = {
            try ImageDecoder.decode(contentsOf: $0, maxPixelSize: $1).cgImage
        }
    ) {
        self.init(model: model, decode: decode, store: .standard)
    }

    init(
        model: any ObjectInpainting, decode: @escaping @Sendable (URL, Int) throws -> CGImage,
        store: EraseFillStore?
    ) {
        self.store = store
        self.model = model
        self.decode = decode
    }

    /// Somebody is about to delete something.
    public nonisolated func prepare() async { await model.prepare() }

    /// One fill for every object that is on the photo, in the order they are laid down.
    public func fills(
        for objects: [ErasedObject], of photo: URL, contentHash: String
    ) async throws -> [EraseFill] {
        let keys = Self.keys(objects, contentHash: contentHash)
        let known = known(keys)
        if known.count == keys.count { return known }
        // One at a time: the file and the model are both large.
        let before = last
        let task = Task {
            _ = try? await before?.value
            return try await make(objects, keys: keys, photo: photo)
        }
        last = task
        return try await task.value
    }

    private func known(_ keys: [String]) -> [EraseFill] {
        keys.compactMap { key in
            if let fill = made.first(where: { $0.key == key })?.fill { return fill }
            guard let fill = store?.read(key) else { return nil }
            keep(fill)
            return fill
        }
    }

    private func keep(_ fill: EraseFill) {
        made.append((fill.key, fill))
        if made.count > Self.mostKept { made.removeFirst() }
    }

    /// An object is filled from what is around it, so its key names the ones before it that
    /// were there; deleting something elsewhere changes nothing.
    static func keys(_ objects: [ErasedObject], contentHash: String) -> [String] {
        let boxes = objects.map { EraseGeometry.box($0.outline) ?? .null }
        // The piece around an object in a photo of any shape is well inside this.
        let reach = boxes.map { $0.insetBy(dx: -max($0.width, 0.1) * 2, dy: -max($0.height, 0.1) * 2) }
        return objects.indices.map { index in
            let near = objects.indices.prefix(index).filter { reach[index].intersects(boxes[$0]) }
            return "\(contentHash) \(objects[index].id) after " + near.map { objects[$0].id }.joined(separator: ",")
        }
    }

    private func make(
        _ objects: [ErasedObject], keys: [String], photo: URL
    ) async throws -> [EraseFill] {
        let done = known(keys)
        if done.count == keys.count { return done }
        let image = try decode(photo, Self.longestSide)
        let size = CGSize(width: image.width, height: image.height)
        var fills: [EraseFill] = []
        for (object, key) in zip(objects, keys) {
            try Task.checkCancellation()
            if let fill = known([key]).first {
                fills.append(fill)
                continue
            }
            guard let geometry = EraseGeometry(object, size: size) else { continue }
            let fill = try await self.fill(geometry, key: key, in: image, after: fills)
            fills.append(fill)
            keep(fill)
            store?.write(fill)
        }
        return fills
    }

    private func fill(
        _ geometry: EraseGeometry, key: String, in image: CGImage, after earlier: [EraseFill]
    ) async throws -> EraseFill {
        let side = model.side
        let size = CGSize(width: image.width, height: image.height)
        let frame = CGRect(
            x: geometry.piece.minX / size.width, y: geometry.piece.minY / size.height,
            width: geometry.piece.width / size.width, height: geometry.piece.height / size.height)
        let picture = try Self.piece(geometry.piece, of: image, side: side, with: earlier)
        let hole = geometry.hole(side: side, size: size)
        let drawn = try await model.fill(picture, hole: hole)
        guard drawn.count == picture.count else { throw Failure.nothingToFill }
        // Full where the object was, gone before the hole ends.
        let cover = Self.blurred(geometry.hole(side: side, size: size, grown: 0.55), side: side)
        var pixels = picture
        for i in hole.indices {
            if hole[i] > 0 {
                pixels[4 * i] = drawn[4 * i]
                pixels[4 * i + 1] = drawn[4 * i + 1]
                pixels[4 * i + 2] = drawn[4 * i + 2]
            }
            pixels[4 * i + 3] = hole[i] > 0 ? cover[i] : 0
        }
        // Measured in the file's own pixels: the piece shrinks noise away.
        let ratio = geometry.piece.width / CGFloat(side)
        let inFile = try Self.piece(
            geometry.piece, of: image, side: min(2048, Int(geometry.piece.width)), with: [])
        let fileSide = min(2048, Int(geometry.piece.width))
        let around = Self.noise(inFile, side: fileSide) { x, y in
            hole[y * side / fileSide * side + x * side / fileSide] == 0
        }
        let within = Self.noise(drawn, side: side) { x, y in hole[y * side + x] > 0 }
        let left = within / max(1, Double(ratio))
        return EraseFill(
            key: key, frame: frame, side: side, pixels: pixels,
            grain: min(0.06, max(0, around * around - left * left).squareRoot()),
            fileWidth: size.width)
    }

    // MARK: - Pixels

    /// A piece of the photo, `side` pixels square, with what was filled before in it.
    static func piece(
        _ piece: CGRect, of image: CGImage, side: Int, with fills: [EraseFill]
    ) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let crop = image.cropping(to: piece) else { throw Failure.nothingToFill }
        let size = CGSize(width: image.width, height: image.height)
        try bytes.withUnsafeMutableBytes { raw in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw SpikeTextureIO.Failure.cannotMakeBitmapContext }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
            for fill in fills {
                guard let picture = fill.picture else { continue }
                let scale = CGFloat(side)
                context.draw(
                    picture,
                    in: CGRect(
                        x: (fill.frame.minX * size.width - piece.minX) / piece.width * scale,
                        y: (1 - (fill.frame.maxY * size.height - piece.minY) / piece.height) * scale,
                        width: fill.frame.width * size.width / piece.width * scale,
                        height: fill.frame.height * size.height / piece.height * scale))
            }
        }
        return bytes
    }

    static func blurred(_ plane: [UInt8], side: Int, radius: Int = 2) -> [UInt8] {
        func pass(_ input: [UInt8], _ step: Int, _ next: Int) -> [UInt8] {
            var out = input
            let count = 2 * radius + 1
            for line in 0..<side {
                var sum = 0
                for i in -radius...radius { sum += Int(input[line * next + min(max(i, 0), side - 1) * step]) }
                for i in 0..<side {
                    out[line * next + i * step] = UInt8(sum / count)
                    sum += Int(input[line * next + min(i + radius + 1, side - 1) * step])
                    sum -= Int(input[line * next + max(i - radius, 0) * step])
                }
            }
            return out
        }
        return pass(pass(plane, 1, side), side, 1)
    }

    /// How much neighbouring pixels differ without there being anything to see, 0…1: the
    /// middle of all differences, which edges and leaves do not move much.
    static func noise(_ pixels: [UInt8], side: Int, where counts: (Int, Int) -> Bool) -> Double {
        guard side > 4 else { return 0 }
        func light(_ i: Int) -> Double {
            0.2126 * Double(pixels[4 * i]) + 0.7152 * Double(pixels[4 * i + 1])
                + 0.0722 * Double(pixels[4 * i + 2])
        }
        var found: [Double] = []
        for y in stride(from: 1, to: side - 1, by: 3) {
            for x in stride(from: 1, to: side - 1, by: 3) where counts(x, y) {
                let i = y * side + x
                found.append(
                    abs(light(i) - (light(i - 1) + light(i + 1) + light(i - side) + light(i + side)) / 4))
            }
        }
        guard found.count > 100 else { return 0 }
        found.sort()
        // The flattest quarter, as a share of a normal spread: grass is no noise.
        return found[found.count / 4] / 0.3186 / 1.118 / 255
    }
}

extension EraseFill {
    /// The fill as a picture with see-through surroundings.
    var picture: CGImage? {
        var bytes = pixels
        for i in 0..<side * side {
            let cover = Int(bytes[4 * i + 3])
            for c in 0..<3 { bytes[4 * i + c] = UInt8(Int(bytes[4 * i + c]) * cover / 255) }
        }
        return bytes.withUnsafeMutableBytes { raw in
            CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}
