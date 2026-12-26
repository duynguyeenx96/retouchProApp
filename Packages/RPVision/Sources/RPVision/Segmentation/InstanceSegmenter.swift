import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// One person or object, 0…255 per pixel, over the whole image.
public struct InstanceMask: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var values: [UInt8]

    public init(width: Int, height: Int, values: [UInt8]) {
        precondition(values.count == width * height, "mask buffer size mismatch")
        self.width = width
        self.height = height
        self.values = values
    }

    public var share: Double {
        Double(values.reduce(0) { $0 + Int($1) }) / Double(max(1, values.count) * 255)
    }
}

/// Tells people, and things that stand out, from one another (docs/ADR-0065, 0066).
public enum InstanceSegmenter {
    /// Vision tells at most four people apart; in a larger group several share a mask.
    public static func people(in image: CGImage) throws -> [InstanceMask] {
        let request = VNGeneratePersonInstanceMaskRequest()
        return try masks(request, in: image) { request.results?.first }
    }

    public static func things(in image: CGImage) throws -> [InstanceMask] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        return try masks(request, in: image) { request.results?.first }
    }

    private static func masks(
        _ request: VNRequest, in image: CGImage, result: () -> VNInstanceMaskObservation?
    ) throws -> [InstanceMask] {
        guard RPVisionFeatureFlags.personSegmentation else {
            throw RPVisionFeatureDisabled(feature: "personSegmentation")
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let found = result() else { return [] }
        return try found.allInstances.compactMap { instance in
            bytes(
                of: try found.generateScaledMaskForImage(
                    forInstances: IndexSet(integer: instance), from: handler))
        }
    }

    static func bytes(of buffer: CVPixelBuffer) -> InstanceMask? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer),
            CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float
        else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var values = [UInt8](repeating: 0, count: width * height)
        values.withUnsafeMutableBufferPointer { out in
            for y in 0..<height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    out[y * width + x] = UInt8(min(max(row[x], 0), 1) * 255 + 0.5)
                }
            }
        }
        return InstanceMask(width: width, height: height, values: values)
    }

    /// The edges of a mask as closed lines, 0–1 across and down.
    public static func outline(of mask: InstanceMask) throws -> [[CGPoint]] {
        var values = mask.values
        let picture: CGImage? = values.withUnsafeMutableBytes { raw in
            CGContext(
                data: raw.baseAddress, width: mask.width, height: mask.height, bitsPerComponent: 8,
                bytesPerRow: mask.width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
        }
        guard let picture else { return [] }
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1
        request.detectsDarkOnLight = false
        request.maximumImageDimension = 1024
        try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        guard let found = request.results?.first else { return [] }
        return (0..<found.contourCount).compactMap { index in
            guard let line = try? found.contour(at: index).polygonApproximation(epsilon: 0.0006),
                line.pointCount > 3
            else { return nil }
            let points = line.normalizedPoints.map { CGPoint(x: Double($0.x), y: 1 - Double($0.y)) }
            // A speck, or a pinhole.
            return abs(area(points)) > 0.00002 ? points : nil
        }
    }

    static func area(_ points: [CGPoint]) -> Double {
        zip(points, points.dropFirst() + points.prefix(1))
            .reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y } / 2
    }
}
