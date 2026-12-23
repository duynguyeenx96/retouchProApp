import CoreGraphics
import CoreVideo
import Foundation

/// Skin on a photo that shows no whole face: a cheek, half a face, the chin and
/// neck (docs/ADR-0039).
///
/// The face detector needs two eyes and a mouth, the parsing model does not. It is
/// run on the whole picture at two framings, because it is only sure of skin it
/// sees at both: on a landscape or a page of text the two answers disagree.
enum SkinOnlyParser {
    /// Long side of the photo as a fraction of the model's input.
    static let framings: [CGFloat] = [1, 0.7]
    /// Of the framed square, measured in ADR-0039: the largest false area on
    /// pictures without people was 0.17, but at an agreement of 0.23.
    static let minimumShare = 0.08
    static let minimumAgreement = 0.3
    /// How far the red-to-green ratio of skin may lie from the commonest one, as a
    /// natural logarithm. A white cuff under a chin lies 0.4 away.
    static let colourTolerance: Float = 0.27

    private static let skin: Set<UInt8> = labels([.skin, .nose, .neck, .leftEar, .rightEar])
    private static let parts: Set<UInt8> = labels([
        .leftBrow, .rightBrow, .leftEye, .rightEye, .eyeglasses, .mouth, .upperLip, .lowerLip,
    ])

    static func regions(for size: CGSize) -> [CropRegion] {
        framings.map {
            CropRegion(
                center: CGPoint(x: size.width / 2, y: size.height / 2),
                side: max(size.width, size.height) / $0, rotation: 0,
                outputSide: FaceParsingModel.inputSide)
        }
    }

    /// Both framings as one map on the first one's grid, or `nil` when they do not
    /// show skin. Neck and ears become `skin`: there is no face to keep them from.
    ///
    /// - Parameter ratios: ``redness(of:)`` of what the first framing showed the
    ///   model. Cloth and wall the model took for skin are told by it.
    static func merge(
        _ near: ParsedFace, _ far: ParsedFace, ratios: [Float]? = nil
    ) -> ParsedFace? {
        let width = near.mask.width
        let height = near.mask.height
        var other = [UInt8](repeating: 0, count: width * height)
        let toFar = near.region.outputToImage.concatenating(far.region.imageToOutput)
        for y in 0..<height {
            for x in 0..<width {
                let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(toFar)
                guard p.x >= 0, p.y >= 0, Int(p.x) < far.mask.width, Int(p.y) < far.mask.height
                else { continue }
                other[y * width + x] = far.mask.labels[Int(p.y) * far.mask.width + Int(p.x)]
            }
        }
        var both = 0
        var either = 0
        var first = 0
        var merged = near.mask.labels
        for i in merged.indices {
            let a = skin.contains(near.mask.labels[i])
            let b = skin.contains(other[i])
            if a { first += 1 }
            if a && b { both += 1 }
            guard a || b, !parts.contains(near.mask.labels[i]) else { continue }
            either += 1
            merged[i] =
                near.mask.labels[i] == FaceParsingClass.nose.rawValue
                ? FaceParsingClass.nose.rawValue : FaceParsingClass.skin.rawValue
        }
        guard Double(first) / Double(merged.count) > minimumShare,
            Double(both) / Double(max(1, either)) > minimumAgreement
        else { return nil }
        if let ratios {
            let sure = merged.indices.filter {
                skin.contains(near.mask.labels[$0]) && skin.contains(other[$0])
            }.map { ratios[$0] }.sorted()
            let usual = sure[sure.count / 2]
            for i in merged.indices
            where skin.contains(merged[i]) && abs(ratios[i] - usual) > colourTolerance {
                merged[i] = FaceParsingClass.background.rawValue
            }
        }
        return ParsedFace(
            mask: FaceParsingMask(width: width, height: height, labels: merged),
            region: near.region)
    }

    /// log(red / green) of every pixel of a BGRA buffer.
    static func redness(of buffer: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var out: [Float] = []
        out.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let p = bytes + y * row + x * 4
                out.append(log((Float(p[2]) + 2.5) / (Float(p[1]) + 2.5)))
            }
        }
        return out
    }

    private static func labels(_ classes: [FaceParsingClass]) -> Set<UInt8> {
        Set(classes.map { UInt8($0.rawValue) })
    }
}

extension ParsedFace {
    /// How wide the face would be, in image pixels, from the skin in sight: 1.33
    /// times the square root of its area is the median over the photos of
    /// ADR-0039. A tight crop comes out too narrow, which makes every radius that
    /// is a fraction of it more careful.
    public var estimatedFaceWidth: CGFloat {
        let histogram = mask.histogram()
        let count =
            histogram[Int(FaceParsingClass.skin.rawValue)]
            + histogram[Int(FaceParsingClass.nose.rawValue)]
        return 1.33 * CGFloat(count).squareRoot() * region.pixelsPerOutputPixel
    }
}
