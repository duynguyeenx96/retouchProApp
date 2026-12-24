import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// docs/ADR-0034. The marks are painted, so what is there is known; how it does
/// on real skin is measured in the ADR.
@Suite("Automatic blemishes")
struct BlemishDetectorTests {
    static let size = 700
    static let skin = SIMD3<Double>(205, 160, 135)

    /// Grainy skin with soft dots: `(x, y, sigma, colour factors)`, and hairs.
    static func image(
        dots: [(x: Double, y: Double, sigma: Double, tint: SIMD3<Double>)] = [],
        hairs: [Double] = []
    ) throws -> CGImage {
        var seed: UInt64 = 7
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let grain = 1 + (Double(seed >> 40) / Double(1 << 24) - 0.5) * 0.03
                var c = skin * grain * (1 - 0.25 * Double(x) / Double(size))
                for dot in dots {
                    let dx = Double(x) - dot.x
                    let dy = Double(y) - dot.y
                    let k = exp(-(dx * dx + dy * dy) / (2 * dot.sigma * dot.sigma))
                    c *= SIMD3(repeating: 1) - (SIMD3(repeating: 1) - dot.tint) * k
                }
                for hair in hairs {
                    let d = Double(x) - hair - 0.3 * Double(y)
                    c *= 1 - 0.6 * exp(-d * d / 8)
                }
                for (channel, value) in [c.x, c.y, c.z].enumerated() {
                    bytes[(y * size + x) * 4 + channel] = UInt8(min(255, max(0, value.rounded())))
                }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(
            CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    static func face(extra: [RenderMaskKind: RenderMask] = [:], width: CGFloat = 500)
        -> FaceRenderInput
    {
        var masks = extra
        masks[.skin] = mask { _, _ in true }
        return FaceRenderInput(
            landmarks: [CGPoint(x: 100, y: 80), CGPoint(x: 600, y: 620)], faceWidth: width,
            masks: masks)
    }

    static func mask(_ inside: (Int, Int) -> Bool) -> RenderMask {
        RenderMask(
            width: size, height: size,
            values: (0..<(size * size)).map { inside($0 % size, $0 / size) ? 255 : 0 },
            maskToImage: .identity)
    }

    static let red = SIMD3<Double>(0.95, 0.72, 0.78)
    static let brown = SIMD3<Double>(0.45, 0.42, 0.4)

    @Test("Finds a pimple and a mole where they are and tells them apart")
    func findsMarks() throws {
        let image = try Self.image(dots: [
            (300, 250, 4, Self.red), (420, 400, 4, Self.brown),
        ])
        let found = BlemishDetector.detect(in: image, faces: [Self.face()])
        #expect(found.count == 2)
        let mole = try #require(found.first)
        let pimple = try #require(found.last)
        #expect(mole.isMole)
        #expect(!pimple.isMole)
        for (mark, x, y) in [(mole, 420.0, 400.0), (pimple, 300.0, 250.0)] {
            #expect(hypot(mark.spot.x * 700 - x, mark.spot.y * 700 - y) < 2.5)
            #expect(mark.spot.radius * 700 > 6 && mark.spot.radius * 700 < 20)
        }
    }

    @Test("Two pimples side by side are both found")
    func cluster() throws {
        let image = try Self.image(dots: [
            (300, 300, 4, Self.red), (319, 300, 4, Self.red),
        ])
        let found = BlemishDetector.detect(in: image, faces: [Self.face()])
        for x in [300.0, 319.0] {
            #expect(
                found.contains {
                    hypot($0.spot.x * Double(Self.size) - x, $0.spot.y * Double(Self.size) - 300) < 4
                }, "\(x): \(found)")
        }
    }

    @Test("A nostril outside the place the landmarks give it is no mole")
    func nostril() throws {
        let dark = Self.brown
        let image = try Self.image(dots: [(300, 300, 5.5, dark)])
        let plain = BlemishDetector.detect(in: image, faces: [Self.face()])
        #expect(plain.count == 1 && plain[0].isMole, "\(plain)")
        // Its landmarks 35 px lower: just past what is blocked around them.
        let face = Self.face()
        var landmarks = [CGPoint](repeating: CGPoint(x: 100, y: 80), count: 478)
        landmarks[1] = CGPoint(x: 600, y: 620)
        for i in [97, 98] { landmarks[i] = CGPoint(x: 300, y: 335) }
        for i in [326, 327] { landmarks[i] = CGPoint(x: 400, y: 335) }
        let input = FaceRenderInput(
            landmarks: landmarks, faceWidth: face.faceWidth, masks: face.masks)
        #expect(BlemishDetector.detect(in: image, faces: [input]).isEmpty)
    }

    static func has(_ found: [DetectedBlemish], _ x: Double, _ y: Double) -> Bool {
        found.contains { hypot($0.spot.x * Double(size) - x, $0.spot.y * Double(size) - y) < 6 }
    }

    /// docs/ADR-0039
    @Test("A head of pus, a swollen spot and a tight cluster are found")
    func inflamed() throws {
        let image = try Self.image(dots: [
            (200, 200, 4, SIMD3(1.12, 1.18, 0.75)), (420, 250, 9, SIMD3(0.92, 0.72, 0.8)),
            (300, 450, 4, Self.red), (316, 450, 4, Self.red), (308, 464, 4, Self.red),
        ])
        let found = BlemishDetector.detect(in: image, faces: [Self.face()])
        #expect(Self.has(found, 200, 200) && Self.has(found, 420, 250), "\(found)")
        // One mark over all three would do as well.
        for (x, y) in [(300.0, 450.0), (316, 450), (308, 464)] {
            let point = CGPoint(x: x / Double(Self.size), y: y / Double(Self.size))
            #expect(found.contains { $0.spot.contains(point) }, "\(x), \(y): \(found)")
        }
    }

    @Test("Landmarks outside a cropped photo are no trouble")
    func landmarksOutside() throws {
        let image = try Self.image(dots: [(300, 250, 4, Self.red)])
        var landmarks = [CGPoint](repeating: CGPoint(x: 350, y: 350), count: 478)
        landmarks[0] = CGPoint(x: -300, y: -200)
        landmarks[1] = CGPoint(x: 1100, y: 1400)
        for i in [97, 98] { landmarks[i] = CGPoint(x: -160, y: 300) }
        for i in [326, 327] { landmarks[i] = CGPoint(x: 300, y: 1300) }
        let face = FaceRenderInput(
            landmarks: landmarks, faceWidth: 500, masks: Self.face().masks)
        #expect(Self.has(BlemishDetector.detect(in: image, faces: [face]), 300, 250))
    }

    @Test("Skin without a face is searched; painted skin counts, painted-out skin does not")
    func correctedArea() throws {
        let image = try Self.image(dots: [
            (200, 300, 4, Self.red), (500, 300, 4, Self.red),
        ])
        let left = Self.mask { x, _ in x < 350 }
        let right = Self.mask { x, _ in x >= 350 }
        let none = Self.mask { _, _ in false }
        let cheek = FaceRenderInput(faceWidth: 500, masks: [.skin: left], isSkinOnly: true)
        var found = BlemishDetector.detect(in: image, faces: [cheek])
        #expect(Self.has(found, 200, 300) && !Self.has(found, 500, 300))

        found = BlemishDetector.detect(
            in: image, faces: [cheek],
            correction: SkinCorrection(added: right, removed: left, faceWidth: 500))
        #expect(!Self.has(found, 200, 300) && Self.has(found, 500, 300))

        found = BlemishDetector.detect(
            in: image, faces: [],
            correction: SkinCorrection(added: right, removed: none, faceWidth: 500))
        #expect(found.count == 1 && Self.has(found, 500, 300))
    }

    /// The left half of the picture as a wall of `colour`.
    static func wall(_ colour: SIMD3<Double>, on image: CGImage) throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(
            CGColor(srgbRed: colour.x / 255, green: colour.y / 255, blue: colour.z / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size / 2, height: size))
        return try #require(context.makeImage())
    }

    /// docs/ADR-0052
    @Test("A red spot on the outline is found, and a clean outline gives nothing")
    func outline() throws {
        // The mask is a few pixels off, as it is in life.
        let face = FaceRenderInput(
            landmarks: Self.face().landmarks, faceWidth: 500,
            masks: [.skin: Self.mask { x, _ in x >= 346 }])
        for wall in [SIMD3<Double>(155, 222, 238), SIMD3(25, 25, 28)] {
            let spotted = try Self.wall(
                wall, on: Self.image(dots: [(354, 300, 4, SIMD3(0.97, 0.86, 0.92))]))
            #expect(
                Self.has(BlemishDetector.detect(in: spotted, faces: [face]), 354, 300), "\(wall)")
            let clean = try Self.wall(wall, on: Self.image())
            #expect(BlemishDetector.detect(in: clean, faces: [face]).isEmpty, "\(wall)")
        }
    }

    /// docs/ADR-0052
    @Test("A pale fleck counts beside an inflamed spot, and not on its own")
    func fleck() throws {
        let fleck = (x: 330.0, y: 300.0, sigma: 5.0, tint: SIMD3(1.24, 1.55, 1.8))
        let patch = (x: 320.0, y: 300.0, sigma: 45.0, tint: SIMD3(0.8, 0.6, 0.65))
        let spot = (x: 300.0, y: 300.0, sigma: 6.0, tint: SIMD3(0.92, 0.72, 0.8))
        let together = BlemishDetector.detect(
            in: try Self.image(dots: [patch, spot, fleck]), faces: [Self.face()])
        #expect(Self.has(together, 330, 300), "\(together)")
        let alone = BlemishDetector.detect(in: try Self.image(dots: [fleck]), faces: [Self.face()])
        #expect(!Self.has(alone, 330, 300), "\(alone)")
    }

    @Test("Clean skin and hairs across it give nothing")
    func ignoresHair() throws {
        #expect(BlemishDetector.detect(in: try Self.image(), faces: [Self.face()]).isEmpty)
        let hairy = try Self.image(hairs: [150, 260])
        #expect(BlemishDetector.detect(in: hairy, faces: [Self.face()]).isEmpty)
    }

    @Test("Eyes are left alone, and so is a face too small to have pimples")
    func respectsMasks() throws {
        let image = try Self.image(dots: [(300, 250, 4, Self.red)])
        let eye = Self.mask { x, y in abs(x - 310) < 12 && abs(y - 250) < 12 }
        #expect(
            BlemishDetector.detect(in: image, faces: [Self.face(extra: [.eyes: eye])]).isEmpty)
        #expect(BlemishDetector.detect(in: image, faces: [Self.face(width: 90)]).isEmpty)
    }

    private func mark(_ x: Double, _ contrast: Double, mole: Bool = false) -> DetectedBlemish {
        DetectedBlemish(
            spot: BlemishSpot(x: x, y: 0.5, radius: 0.01), contrast: contrast, isMole: mole)
    }

    @Test("The slider goes from nothing to everything, moles only on request")
    func amount() {
        var auto = AutoBlemishes(
            marks: [mark(0.1, 0.9, mole: true), mark(0.2, 0.3), mark(0.3, 0.06)].map {
                AutoBlemishes.Mark($0)
            })
        auto.amount = 0
        #expect(auto.spots.isEmpty)
        auto.amount = AutoBlemishes.defaultAmount
        #expect(auto.spots.map(\.x) == [0.2])
        auto.amount = 100
        #expect(auto.spots.map(\.x) == [0.2, 0.3])
        auto.healsMoles = true
        #expect(auto.spots.count == 3)
    }

    @Test("Stored with the photo, never in a preset, and a kept mark survives a new search")
    func document() throws {
        var state = EditState()
        AutoBlemishes.write(
            AutoBlemishes(marks: [.init(mark(0.2, 0.3)), .init(mark(0.4, 0.4, mole: true))]),
            into: &state)
        let decoded = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(state))
        #expect(AutoBlemishes.read(decoded) == AutoBlemishes.read(state))
        #expect(BlemishSpots.active(state).map(\.x) == [0.2])
        let preset = try JSONEncoder().encode(Preset(name: "x", from: state))
        #expect(!String(decoding: preset, as: UTF8.self).contains(AutoBlemishes.key))

        // A click on it leaves it on the photo; the next click heals it by hand.
        let point = CGPoint(x: 0.2, y: 0.5)
        let kept = try #require(BlemishSpots.toggling(at: point, radius: 0.01, in: state))
        #expect(BlemishSpots.active(kept).isEmpty)
        let again = try #require(AutoBlemishes.read(kept)).updated(with: [mark(0.201, 0.31)])
        #expect(again.spots.isEmpty)
        let byHand = try #require(BlemishSpots.toggling(at: point, radius: 0.01, in: kept))
        #expect(BlemishSpots.active(byHand).count == 1)

        AutoBlemishes.write(nil, into: &state)
        #expect(state.isDefault)
    }

    @Test("A spot of the user's own over a found mark is healed once and removed in one click")
    func overlap() throws {
        var state = EditState()
        AutoBlemishes.write(AutoBlemishes(marks: [.init(mark(0.2, 0.3))]), into: &state)
        BlemishSpots.write([BlemishSpot(x: 0.203, y: 0.5, radius: 0.02)], into: &state)
        #expect(BlemishSpots.active(state).count == 1)
        let cleared = try #require(
            BlemishSpots.toggling(at: CGPoint(x: 0.2, y: 0.5), radius: 0.01, in: state))
        #expect(BlemishSpots.active(cleared).isEmpty)
    }
}
