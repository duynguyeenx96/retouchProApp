import CoreGraphics
import Foundation
import Testing

@testable import RPVision

/// docs/ADR-0050.
@Suite("Body parts", .serialized)
struct BodyPartSegmenterTests {
    static let photo = CGSize(width: 1000, height: 1500)

    @Test("The view is square, holds everyone, and stays inside the photo where it can")
    func view() {
        let middle = CGRect(x: 300, y: 500, width: 200, height: 400)
        let round = BodyPartSegmenter.view(round: middle, in: Self.photo)
        #expect(round.width == round.height)
        #expect(round.contains(middle))
        #expect(CGRect(origin: .zero, size: Self.photo).contains(round))

        let corner = BodyPartSegmenter.view(
            round: CGRect(x: 0, y: 1100, width: 300, height: 400), in: Self.photo)
        #expect(corner.minX == 0)
        #expect(corner.maxY == 1500)

        // Wider than the photo: the photo is centred and the sides are left grey.
        let tall = BodyPartSegmenter.view(
            round: CGRect(x: 0, y: 0, width: 1000, height: 1500), in: Self.photo)
        #expect(tall == CGRect(x: -250, y: 0, width: 1500, height: 1500))
    }

    @Test("Small faces are looked at in parts, large ones in one go")
    func parts() {
        let view = CGRect(x: 0, y: 0, width: 2560, height: 2560)
        #expect(BodyPartSegmenter.parts(faceWidth: 400, view: view) == 1)
        #expect(BodyPartSegmenter.parts(faceWidth: 150, view: view) == 2)
        #expect(BodyPartSegmenter.parts(faceWidth: 40, view: view) == 3)
        #expect(BodyPartSegmenter.parts(faceWidth: 0, view: view) == 1)
    }

    @Test("What it finds lies where it is in the photo, seen whole or in parts")
    func position() throws {
        // `RP_BODYPARTS_MODEL` points it at the compiled copy inside a built app.
        let model =
            ProcessInfo.processInfo.environment["RP_BODYPARTS_MODEL"].map(URL.init(fileURLWithPath:))
            ?? Phase2Resources.repoRoot.appendingPathComponent(
                "Research/spikes/S7-body-parts/models/BodyParts6.mlpackage")
        guard FileManager.default.fileExists(atPath: model.path),
            let url = SpikeS2Resources.face, let face = Phase2Resources.image(at: url)
        else { return }
        try RPVisionTestFlags.exclusive {
            RPVisionFeatureFlags.personSegmentation = true
            let segmenter = try BodyPartSegmenter(url: model)
            // The portrait in the lower right corner of a larger grey picture.
            let size = CGSize(width: 1400, height: 1000)
            let place = CGRect(x: 860, y: 460, width: 512, height: 512)
            let context = try #require(
                CGContext(
                    data: nil, width: 1400, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            context.draw(
                face, in: CGRect(x: place.minX, y: size.height - place.maxY, width: 512, height: 512))
            let photo = try #require(context.makeImage())

            for faceWidth in [260.0, 20.0] {
                let map = try segmenter.parts(
                    of: photo, people: CGRect(origin: .zero, size: size), faceWidth: faceWidth)
                #expect(map.side == (faceWidth > 100 ? 256 : 512))
                var inside = 0
                var outside = 0
                var middle = CGPoint.zero
                for y in 0..<map.side {
                    for x in 0..<map.side where map.hair[y * map.side + x] > 127 {
                        let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                            .applying(map.mapToImage)
                        if place.contains(p) { inside += 1 } else { outside += 1 }
                        middle.x += p.x
                        middle.y += p.y
                    }
                }
                #expect(inside > 200, "\(inside)")
                #expect(outside < inside / 20, "\(outside) of \(inside)")
                // Hair is on the upper half of the portrait; upside down it would not be.
                #expect(middle.y / Double(max(1, inside + outside)) < place.midY)
            }
        }
    }
}
