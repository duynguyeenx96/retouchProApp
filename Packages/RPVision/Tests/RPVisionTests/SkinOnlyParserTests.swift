import CoreGraphics
import Foundation
import Testing

@testable import RPVision

/// docs/ADR-0039. How it does on real photos is measured there.
@Suite("Skin without a face")
struct SkinOnlyParserTests {
    static let size = CGSize(width: 512, height: 512)

    /// What the model says at one framing, for labels given in picture points.
    static func parsed(_ framing: Int, _ label: (CGPoint) -> FaceParsingClass) -> ParsedFace {
        let region = SkinOnlyParser.regions(for: size)[framing]
        let side = 64
        let step = CGFloat(FaceParsingModel.inputSide) / CGFloat(side)
        var labels: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                let p = CGPoint(x: (CGFloat(x) + 0.5) * step, y: (CGFloat(y) + 0.5) * step)
                labels.append(label(p.applying(region.outputToImage)).rawValue)
            }
        }
        return ParsedFace(
            mask: FaceParsingMask(width: side, height: side, labels: labels),
            region: CropRegion(
                center: region.center, side: region.side, rotation: 0, outputSide: side))
    }

    static func cheek(_ p: CGPoint) -> FaceParsingClass {
        guard CGRect(origin: .zero, size: size).contains(p) else { return .background }
        if p.y > 450 { return .neck }
        if p.x > 440, p.y < 60 { return .leftEye }
        return p.x > 200 ? .skin : .background
    }

    @Test("Skin seen at both framings counts, neck included, an eye does not")
    func merges() throws {
        let merged = try #require(
            SkinOnlyParser.merge(Self.parsed(0, Self.cheek), Self.parsed(1, Self.cheek)))
        func label(_ x: Int, _ y: Int) -> UInt8 { merged.mask.labels[y / 8 * 64 + x / 8] }
        #expect(label(300, 300) == FaceParsingClass.skin.rawValue)
        #expect(label(300, 490) == FaceParsingClass.skin.rawValue)
        #expect(label(480, 20) == FaceParsingClass.leftEye.rawValue)
        #expect(label(100, 200) == FaceParsingClass.background.rawValue)
        // 1.33 times the root of about 0.6 of the picture.
        #expect(abs(merged.estimatedFaceWidth - 527) < 30, "\(merged.estimatedFaceWidth)")
    }

    @Test("Framings that disagree, or hardly any skin, are no skin")
    func refuses() {
        let other = Self.parsed(1) { $0.x < 180 && $0.x > 0 ? .skin : .background }
        #expect(SkinOnlyParser.merge(Self.parsed(0, Self.cheek), other) == nil)
        let speck: (CGPoint) -> FaceParsingClass = {
            hypot($0.x - 250, $0.y - 250) < 40 ? .skin : .background
        }
        #expect(SkinOnlyParser.merge(Self.parsed(0, speck), Self.parsed(1, speck)) == nil)
    }

    @Test("What has another colour than the skin is taken out")
    func colour() throws {
        // A white cuff in the lower half of what the model called skin.
        let ratios: [Float] = (0..<(64 * 64)).map { $0 / 64 > 44 ? 0.0 : 0.4 }
        let merged = try #require(
            SkinOnlyParser.merge(
                Self.parsed(0, Self.cheek), Self.parsed(1, Self.cheek), ratios: ratios))
        #expect(merged.mask.labels[20 * 64 + 40] == FaceParsingClass.skin.rawValue)
        #expect(merged.mask.labels[50 * 64 + 40] == FaceParsingClass.background.rawValue)
    }
}
