import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// How sure the model is of bare skin, hair, and clothes or things worn and held, 0…255.
public struct BodyPartMap: Sendable, Equatable {
    /// The map is `side` x `side`.
    public var side: Int
    /// The body only: the face is a class of its own, and is in none of these.
    public var skin: [UInt8]
    public var hair: [UInt8]
    public var covering: [UInt8]
    /// Map pixels to image pixels, both y down.
    public var mapToImage: CGAffineTransform
}

/// Tells skin from clothes by what they are, not by their colour (docs/ADR-0050):
/// MediaPipe's multiclass segmenter, converted by `Research/spikes/S7-body-parts`.
public final class BodyPartSegmenter: @unchecked Sendable {
    static let inputSide = 256
    /// The model misses hands and necks of people whose face is narrower than this in
    /// its 256 px view, so a group is looked at in up to 3 x 3 overlapping parts.
    static let enoughFace: CGFloat = 22
    static let mostParts = 3

    // `MLModel.prediction` may be called from several threads; nothing else is kept.
    private let model: MLModel

    public init(url: URL, computeUnits: MLComputeUnits = .all) throws {
        guard RPVisionFeatureFlags.personSegmentation else {
            throw RPVisionFeatureDisabled(feature: "personSegmentation")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(
            contentsOf: CompiledModelCache.compiledURL(for: url), configuration: configuration)
    }

    /// - Parameters:
    ///   - people: the box round everyone in the photo, in its pixels.
    ///   - faceWidth: of a typical face in the photo, in its pixels.
    public func parts(of image: CGImage, people: CGRect, faceWidth: CGFloat) throws -> BodyPartMap {
        let size = CGSize(width: image.width, height: image.height)
        let view = Self.view(round: people, in: size)
        let count = Self.parts(faceWidth: faceWidth, view: view)
        guard count > 1 else {
            return Self.map(try classes(of: image, in: view), side: Self.inputSide, view: view)
        }

        // Overlapping squares, each counting most in its middle.
        let side = Self.inputSide * 2
        let part = view.width * (1 / CGFloat(count) + 0.12)
        let step = (view.width - part) / CGFloat(count - 1)
        let cell = view.width / CGFloat(side)
        var sum = [Float](repeating: 0, count: side * side * 6)
        var weight = [Float](repeating: 0, count: side * side)
        for row in 0..<count {
            for column in 0..<count {
                let square = CGRect(
                    x: view.minX + CGFloat(column) * step, y: view.minY + CGFloat(row) * step,
                    width: part, height: part)
                guard square.intersects(people) else { continue }
                let seen = try classes(of: image, in: square)
                for y in 0..<side {
                    let v = (view.minY + (CGFloat(y) + 0.5) * cell - square.minY) / part
                    guard v > 0, v < 1 else { continue }
                    for x in 0..<side {
                        let u = (view.minX + (CGFloat(x) + 0.5) * cell - square.minX) / part
                        guard u > 0, u < 1 else { continue }
                        let w = Float(min(u, 1 - u, v, 1 - v)) + 0.001
                        weight[y * side + x] += w
                        for k in 0..<6 {
                            sum[k * side * side + y * side + x] +=
                                w * Self.sample(seen, class: k, u: Float(u), v: Float(v))
                        }
                    }
                }
            }
        }
        for k in 0..<6 {
            for i in 0..<(side * side) where weight[i] > 0 {
                sum[k * side * side + i] /= weight[i]
            }
        }
        return Self.map(sum, side: side, view: view)
    }

    /// The square the model is shown: everyone, with a little room, kept inside the
    /// photo where the photo is large enough.
    static func view(round people: CGRect, in size: CGSize) -> CGRect {
        let side = min(max(people.width, people.height, 1) * 1.12, max(size.width, size.height))
        func start(_ middle: CGFloat, _ length: CGFloat) -> CGFloat {
            side >= length ? (length - side) / 2 : min(max(middle - side / 2, 0), length - side)
        }
        return CGRect(
            x: start(people.midX, size.width), y: start(people.midY, size.height),
            width: side, height: side)
    }

    static func parts(faceWidth: CGFloat, view: CGRect) -> Int {
        let seen = faceWidth / view.width * CGFloat(inputSide)
        guard seen > 0 else { return 1 }
        return min(max(Int((enoughFace / seen).rounded(.up)), 1), mostParts)
    }

    /// The six class planes, one after another, for one square of the photo.
    private func classes(of image: CGImage, in square: CGRect) throws -> [Float] {
        let input = try Self.buffer(of: image, in: square)
        let features = try MLDictionaryFeatureProvider(
            dictionary: ["image": MLFeatureValue(pixelBuffer: input)])
        let side = Self.inputSide
        guard
            let parts = try model.prediction(from: features)
                .featureValue(for: "parts")?.multiArrayValue,
            parts.shape.map(\.intValue) == [1, 6, side, side]
        else { throw BodyPartSegmenterError.unexpectedOutput }
        // Rows may be padded in the array; `MLShapedArray` lays them out densely.
        return MLShapedArray<Float>(converting: parts).scalars
    }

    private static func buffer(of image: CGImage, in square: CGRect) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, inputSide, inputSide, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &made)
        guard let made else { throw BodyPartSegmenterError.noBuffer }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(made), width: inputSide, height: inputSide,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw BodyPartSegmenterError.noBuffer }
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: inputSide, height: inputSide))
        context.interpolationQuality = .high
        let scale = CGFloat(inputSide) / square.width
        let height = CGFloat(image.height) * scale
        context.draw(
            image,
            in: CGRect(
                x: -square.minX * scale,
                // Core Graphics counts from the bottom.
                y: CGFloat(inputSide) + square.minY * scale - height,
                width: CGFloat(image.width) * scale, height: height))
        return made
    }

    private static func sample(_ planes: [Float], class k: Int, u: Float, v: Float) -> Float {
        let last = inputSide - 1
        let x = min(max(u * Float(inputSide) - 0.5, 0), Float(last))
        let y = min(max(v * Float(inputSide) - 0.5, 0), Float(last))
        let i = min(Int(x), last - 1)
        let j = min(Int(y), last - 1)
        let fx = x - Float(i)
        let fy = y - Float(j)
        let at = k * inputSide * inputSide + j * inputSide + i
        return (planes[at] * (1 - fx) + planes[at + 1] * fx) * (1 - fy)
            + (planes[at + inputSide] * (1 - fx) + planes[at + inputSide + 1] * fx) * fy
    }

    private static func map(_ planes: [Float], side: Int, view: CGRect) -> BodyPartMap {
        // 0 background, 1 hair, 2 body skin, 3 face skin, 4 clothes, 5 other things.
        func bytes(_ classes: Int...) -> [UInt8] {
            (0..<(side * side)).map { i in
                let sure = classes.reduce(Float(0)) { $0 + planes[$1 * side * side + i] }
                return UInt8(min(max(sure, 0), 1) * 255 + 0.5)
            }
        }
        let cell = view.width / CGFloat(side)
        return BodyPartMap(
            side: side, skin: bytes(2), hair: bytes(1), covering: bytes(4, 5),
            mapToImage: CGAffineTransform(
                a: cell, b: 0, c: 0, d: cell, tx: view.minX, ty: view.minY))
    }
}

public enum BodyPartSegmenterError: Error {
    case unexpectedOutput
    case noBuffer
}
