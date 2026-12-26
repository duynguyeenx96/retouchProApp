import CoreML
import CoreVideo
import Foundation

/// Imagines what is behind something that was taken out of a photo: LaMa, made ready by
/// `Research/spikes/S8-object-removal` (docs/ADR-0066).
public final class ObjectFiller: @unchecked Sendable {
    public static let side = 800
    public enum Failure: Error { case wrongSize, noBuffer, unexpectedOutput }

    // `MLModel.prediction` may be called from several threads; nothing else is kept.
    private let model: MLModel

    /// - Parameter computeUnits: the network was made for 32-bit numbers, which the Neural
    ///   Engine does not have.
    public init(url: URL, computeUnits: MLComputeUnits = .cpuAndGPU) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(
            contentsOf: CompiledModelCache.compiledURL(for: url), configuration: configuration)
    }

    /// `picture` is RGBA and `hole` one byte a pixel, 255 where to fill; both ``side`` square.
    public func fill(_ picture: [UInt8], hole: [UInt8]) throws -> [UInt8] {
        let side = Self.side
        guard picture.count == side * side * 4, hole.count == side * side else { throw Failure.wrongSize }
        let image = try Self.buffer(kCVPixelFormatType_32BGRA) { row, y in
            for x in 0..<side {
                let i = 4 * (y * side + x)
                row[4 * x] = picture[i + 2]
                row[4 * x + 1] = picture[i + 1]
                row[4 * x + 2] = picture[i]
                row[4 * x + 3] = 255
            }
        }
        let mask = try Self.buffer(kCVPixelFormatType_OneComponent8) { row, y in
            for x in 0..<side { row[x] = hole[y * side + x] }
        }
        let output = try model.prediction(
            from: MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(pixelBuffer: image), "mask": MLFeatureValue(pixelBuffer: mask),
            ]))
        guard let drawn = output.featureValue(for: "output")?.imageBufferValue,
            CVPixelBufferGetWidth(drawn) == side, CVPixelBufferGetHeight(drawn) == side
        else { throw Failure.unexpectedOutput }
        // Core ML names the order of the bytes itself.
        let order: [Int]
        switch CVPixelBufferGetPixelFormatType(drawn) {
        case kCVPixelFormatType_32BGRA: order = [2, 1, 0]
        case kCVPixelFormatType_32ARGB: order = [1, 2, 3]
        case kCVPixelFormatType_32RGBA: order = [0, 1, 2]
        default: throw Failure.unexpectedOutput
        }
        CVPixelBufferLockBaseAddress(drawn, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(drawn, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(drawn) else { throw Failure.unexpectedOutput }
        let stride = CVPixelBufferGetBytesPerRow(drawn)
        var pixels = [UInt8](repeating: 255, count: picture.count)
        for y in 0..<side {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<side {
                for c in 0..<3 { pixels[4 * (y * side + x) + c] = row[4 * x + order[c]] }
            }
        }
        return pixels
    }

    private static func buffer(
        _ format: OSType, _ write: (UnsafeMutablePointer<UInt8>, Int) -> Void
    ) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, side, side, format,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &made)
        guard let made else { throw Failure.noBuffer }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let base = CVPixelBufferGetBaseAddress(made) else { throw Failure.noBuffer }
        let stride = CVPixelBufferGetBytesPerRow(made)
        for y in 0..<side { write(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), y) }
        return made
    }
}
