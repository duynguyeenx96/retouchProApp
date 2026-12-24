import CoreGraphics
import Foundation
import Testing

@testable import RPEngine

/// docs/ADR-0049, ADR-0050: a drawn person, so that the right answer is known.
@Suite("Body skin finder")
struct BodySkinFinderTests {
    static let width = 240
    static let height = 320
    static let head = CGRect(x: 90, y: 40, width: 60, height: 70)
    static let crop = CGRect(x: 60, y: 10, width: 120, height: 120)
    static let arm = CGRect(x: 40, y: 170, width: 26, height: 120)
    static let body = CGRect(x: 70, y: 130, width: 100, height: 190)

    /// The six skin tones of docs/ADR-0021 §5.
    static let tones: [[Double]] = [
        [255, 219, 172], [241, 194, 125], [224, 172, 105], [198, 134, 66], [141, 85, 36],
        [91, 60, 17],
    ]

    static func scene(
        skin: [Double], shirt: [Double] = [40, 60, 130], shade: Double = 1
    ) -> (rgba: [UInt8], face: FaceRenderInput, subject: RenderMask) {
        var noise = SystemlessNoise()
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = CGPoint(x: x, y: y)
                var colour: [Double] = [196, 150, 96]  // a wooden wall
                if crop.insetBy(dx: 15, dy: 0).contains(p), p.y < 110 { colour = [38, 26, 22] }
                if body.contains(p) { colour = shirt }
                if head.contains(p) || arm.contains(p) {
                    colour = skin.map { $0 * (arm.contains(p) ? shade : 1) }
                }
                for k in 0..<3 {
                    rgba[(y * width + x) * 4 + k] = UInt8(
                        clamping: Int(colour[k] + noise.next() * 6 - 3))
                }
            }
        }
        func mask(_ inside: (CGPoint) -> Bool, over area: CGRect) -> RenderMask {
            let w = Int(area.width)
            let h = Int(area.height)
            return RenderMask(
                width: w, height: h,
                values: (0..<(w * h)).map {
                    inside(CGPoint(x: $0 % w + Int(area.minX), y: $0 / w + Int(area.minY)))
                        ? 255 : 0
                },
                maskToImage: CGAffineTransform(translationX: area.minX, y: area.minY))
        }
        let hair = { (p: CGPoint) in
            crop.insetBy(dx: 15, dy: 0).contains(p) && p.y < 110 && !head.contains(p)
        }
        let face = FaceRenderInput(
            landmarks: [], faceWidth: head.width,
            masks: [
                .skin: mask({ head.contains($0) }, over: crop),
                .bareSkin: mask({ head.contains($0) }, over: crop),
                .hair: mask(hair, over: crop),
            ])
        let subject = mask(
            { head.contains($0) || hair($0) || body.contains($0) || arm.contains($0) },
            over: CGRect(x: 0, y: 0, width: width, height: height))
        return (rgba, face, subject)
    }

    struct SystemlessNoise {
        var state: UInt64 = 7
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 40) / Double(1 << 24)
        }
    }

    /// What the model would say, on a grid eight times coarser than the photo.
    static func parts(sure: Double = 0.95) -> BodyParts {
        func mask(_ likely: (CGPoint) -> Double) -> RenderMask {
            RenderMask(
                width: width / 8, height: height / 8,
                values: (0..<(width / 8 * (height / 8))).map {
                    UInt8(255 * likely(
                        CGPoint(x: $0 % (width / 8) * 8 + 4, y: $0 / (width / 8) * 8 + 4)))
                },
                maskToImage: CGAffineTransform(scaleX: 8, y: 8))
        }
        return BodyParts(
            skin: mask { arm.contains($0) ? sure : body.contains($0) ? 1 - sure : 0 },
            hair: mask { crop.contains($0) && $0.y < 110 && !head.contains($0) ? 0.95 : 0 },
            covering: mask { body.contains($0) ? sure : arm.contains($0) ? 1 - sure : 0 })
    }

    static func find(
        _ scene: (rgba: [UInt8], face: FaceRenderInput, subject: RenderMask),
        faces: [FaceRenderInput]? = nil, subject: Bool = true, parts: BodyParts? = Self.parts()
    ) -> [UInt8] {
        BodySkinFinder.find(
            rgba: scene.rgba, width: width, height: height, gridToImage: .identity,
            faces: faces ?? [scene.face], subject: subject ? scene.subject : nil, parts: parts)
    }

    /// Outside the face crop, two cells either side of the arm's edge left open:
    /// the share of the arm that was found, and how many cells beside it were.
    static func score(_ found: [UInt8]) -> (share: Double, wrong: Int) {
        var hit = 0
        var all = 0
        var wrong = 0
        for i in found.indices {
            let p = CGPoint(x: i % width, y: i / width)
            guard !crop.contains(p) else { continue }
            if arm.insetBy(dx: 2, dy: 2).contains(p) {
                all += 1
                if found[i] > 127 { hit += 1 }
            } else if found[i] > 127, !arm.insetBy(dx: -2, dy: -2).contains(p) {
                wrong += 1
            }
        }
        return (Double(hit) / Double(all), wrong)
    }

    @Test("The arm is found in every skin tone, the wood and the shirt are not", arguments: 0..<6)
    func everyTone(_ index: Int) {
        let score = Self.score(Self.find(Self.scene(skin: Self.tones[index])))
        #expect(score.share > 0.98, "tone \(index): \(score.share)")
        #expect(score.wrong == 0)
    }

    @Test("An arm in the shade still counts")
    func shade() {
        #expect(Self.score(Self.find(Self.scene(skin: Self.tones[2], shade: 0.6))).share > 0.98)
    }

    @Test("A shirt of the very colour of the skin is not taken", arguments: 0..<6)
    func skinColouredShirt(_ index: Int) {
        let score = Self.score(
            Self.find(Self.scene(skin: Self.tones[index], shirt: Self.tones[index])))
        // Colour is no help at the edge of the arm here.
        #expect(score.share > 0.9, "tone \(index): \(score.share)")
        #expect(score.wrong == 0)
    }

    @Test("Where the model is only half sure, the colours of the photo settle it")
    func colourSettles() {
        let score = Self.score(
            Self.find(Self.scene(skin: Self.tones[2]), parts: Self.parts(sure: 0.5)))
        #expect(score.share > 0.85, "\(score.share)")
        #expect(score.wrong == 0)
    }

    @Test("Someone the person mask leaves out is found by their face")
    func missedPerson() {
        let scene = Self.scene(skin: Self.tones[2])
        #expect(BodySkinFinder.missedPeople(faces: [scene.face], subject: scene.subject).isEmpty)
        let nobody = RenderMask(
            width: 4, height: 4, values: [UInt8](repeating: 0, count: 16),
            maskToImage: CGAffineTransform(scaleX: 60, y: 80))
        let boxes = BodySkinFinder.missedPeople(faces: [scene.face], subject: nobody)
        #expect(boxes.count == 1)
        #expect(boxes[0].contains(Self.arm))
        #expect(Self.score(Self.find((scene.rgba, scene.face, nobody))).share > 0.9)
    }

    @Test("Nothing is found without a face to learn from, a person, or the parts")
    func nothingToGoBy() {
        let scene = Self.scene(skin: Self.tones[2])
        #expect(Self.find(scene, faces: []).allSatisfy { $0 == 0 })
        #expect(Self.find(scene, subject: false).allSatisfy { $0 == 0 })
        #expect(Self.find(scene, parts: nil).allSatisfy { $0 == 0 })
    }

    @Test("An arm in light so different that its colour is not the face's still counts")
    func otherLight() {
        let one = Self.scene(skin: Self.tones[1])
        let other = Self.scene(skin: Self.tones[5])
        var rgba = one.rgba
        for y in Int(Self.arm.minY)..<Int(Self.arm.maxY) {
            for x in Int(Self.arm.minX)..<Int(Self.arm.maxX) {
                for k in 0..<3 {
                    let i = (y * Self.width + x) * 4 + k
                    rgba[i] = other.rgba[i]
                }
            }
        }
        #expect(Self.score(Self.find((rgba, one.face, one.subject))).share > 0.65)
    }
}
