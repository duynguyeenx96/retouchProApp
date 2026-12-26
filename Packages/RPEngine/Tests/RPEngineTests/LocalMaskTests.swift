import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// "Mask" (docs/ADR-0065): who is who, what is covered, and what is drawn through it.
@Suite("Local masks", .serialized)
struct LocalMaskEngineTests {
    static let width = 120
    static let height = 80

    /// 255 inside `rect` of a 120×80 photo.
    static func block(_ rect: CGRect) -> RenderMask {
        RenderMask(
            width: width, height: height,
            values: (0..<width * height).map {
                rect.contains(CGPoint(x: $0 % width, y: $0 / width)) ? 255 : 0
            }, maskToImage: .identity)
    }

    static let image: CGImage = {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }()

    static let left = CGRect(x: 10, y: 20, width: 30, height: 60)
    static let right = CGRect(x: 70, y: 20, width: 30, height: 60)

    static func face(at x: CGFloat) -> FaceRenderInput {
        FaceRenderInput(
            landmarks: [CGPoint(x: x - 5, y: 30), CGPoint(x: x + 5, y: 30), CGPoint(x: x, y: 36)],
            faceWidth: 12,
            masks: [.lips: block(CGRect(x: x - 3, y: 34, width: 6, height: 3))])
    }

    static func builder() -> LocalMaskBuilder {
        let faces = [face(at: 85), face(at: 25)]
        return LocalMaskBuilder(
            LocalMaskSources(
                image: image,
                people: PeopleSorter.people(
                    regions: [block(right), block(left)], subject: nil, faces: faces,
                    imageSize: CGSize(width: width, height: height)),
                faces: faces))
    }

    static func value(_ mask: RenderMask?, _ x: Int, _ y: Int) -> Int {
        mask.map { Int($0.values[y * $0.width + x]) } ?? -1
    }

    @Test("People are counted from the left, each with their own face")
    func order() {
        let people = Self.builder().sources.people
        #expect(people.count == 2)
        #expect(people.map(\.face) == [1, 0])
        #expect(people[0].centre.x < 0.35 && people[1].centre.x > 0.6)
    }

    @Test("Two people under one outline are told apart by their faces")
    func shared() {
        let faces = [Self.face(at: 25), Self.face(at: 85)]
        let both = Self.block(CGRect(x: 10, y: 20, width: 90, height: 60))
        let people = PeopleSorter.people(
            regions: [both], subject: nil, faces: faces,
            imageSize: CGSize(width: Self.width, height: Self.height))
        #expect(people.count == 2)
        #expect(Self.value(people.first?.region, 20, 60) > 200)
        #expect(Self.value(people.first?.region, 90, 60) < 50)
        #expect(Self.value(people.last?.region, 90, 60) > 200)
    }

    @Test("Parts add up in order, and what a photo lacks covers nothing")
    func coverage() {
        let builder = Self.builder()
        func cover(_ parts: MaskPart...) -> RenderMask? { builder.coverage(of: LocalMask(parts: parts)) }

        let first = cover(MaskPart(.person, person: 0))
        #expect(Self.value(first, 25, 50) == 255 && Self.value(first, 85, 50) == 0)
        let everyone = cover(MaskPart(.person))
        #expect(Self.value(everyone, 25, 50) == 255 && Self.value(everyone, 85, 50) == 255)
        let behind = cover(MaskPart(.background))
        #expect(Self.value(behind, 5, 5) == 255 && Self.value(behind, 25, 50) == 0)
        let noLips = cover(MaskPart(.person), MaskPart(.lips, person: 0, removes: true))
        #expect(Self.value(noLips, 25, 35) == 0 && Self.value(noLips, 85, 35) == 255)
        #expect(cover(MaskPart(.lips, person: 7)) == nil)
        #expect(cover(MaskPart(.hair)) == nil)
        let half = [CGPoint.zero, CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1)]
        let object = cover(MaskPart(.object, outline: [half]))
        #expect(Self.value(object, 20, 40) == 255 && Self.value(object, 100, 40) == 0)
    }

    @Test("A sleeve before the face is clothes, not face")
    func sleeve() {
        let nothing = Self.block(.zero)
        let sleeve = CGRect(x: 10, y: 40, width: 30, height: 40)
        var face = Self.face(at: 25)
        face.masks[.skin] = Self.block(CGRect(x: 15, y: 22, width: 20, height: 26))
        face.masks[.hair] = Self.block(CGRect(x: 15, y: 50, width: 6, height: 10))
        let builder = LocalMaskBuilder(
            LocalMaskSources(
                image: Self.image,
                people: PeopleSorter.people(
                    regions: [Self.block(Self.left)], subject: nil, faces: [face],
                    imageSize: CGSize(width: Self.width, height: Self.height)),
                faces: [face],
                parts: BodyParts(skin: nothing, hair: nothing, covering: Self.block(sleeve))))
        let clothes = builder.coverage(of: LocalMask(parts: [MaskPart(.clothes, person: 0)]))
        let skin = builder.coverage(of: LocalMask(parts: [MaskPart(.faceSkin, person: 0)]))
        #expect(Self.value(clothes, 25, 45) == 255 && Self.value(clothes, 25, 30) == 0)
        #expect(Self.value(clothes, 18, 55) == 255, "the face model's hair on the sleeve")
        #expect(Self.value(skin, 25, 45) == 0 && Self.value(skin, 25, 30) == 255)
    }

    @Test("Someone is found again where they were when the count has changed")
    func samePlace() {
        let builder = Self.builder()
        let place = builder.sources.people[1].centre
        #expect(builder.person(of: MaskPart(.hair, person: 0, place: place)) == 1)
        #expect(builder.person(of: MaskPart(.hair, person: 0)) == 0)
        #expect(builder.person(of: MaskPart(.hair, person: 5)) == nil)
    }

    // MARK: - Drawing

    static func render(_ masks: [LocalMask], tinted: String? = nil) throws -> [Float] {
        let context = try #require(MetalContext.shared)
        var request = RenderRequest()
        request.editState.localMasks = masks
        let builder = Self.builder()
        request.localMasks = LocalMaskLayer.layers(
            for: request.editState, tinted: tinted, coverage: builder.coverage(of:),
            brush: { _ in nil })
        let grey = [Float](repeating: 0.4, count: width * height * 4)
        return try RenderGraph(context: context, nodes: [try LocalMaskRenderNode(context: context)])
            .renderPixels(grey, width: width, height: height, request: request).pixels
    }

    static func pixel(_ pixels: [Float], _ x: Int, _ y: Int) -> [Float] {
        Array(pixels[4 * (y * width + x)..<4 * (y * width + x) + 3])
    }

    static func mask(_ id: String, _ kind: MaskPart.Kind, person: Int? = nil, _ sliders: [String: Double])
        -> LocalMask
    {
        LocalMask(
            id: id, parts: [MaskPart(kind, person: person)],
            values: EditSection(sliders: sliders, in: "color"))
    }

    @Test("Each mask changes its own place only, and the order of colours holds")
    func draws() throws {
        guard MetalContext.shared != nil else { return }
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let out = try Self.render([
            Self.mask("a", .person, person: 0, ["exposure": 20]),
            Self.mask("b", .person, person: 1, ["exposure": -20]),
            Self.mask("c", .background, ["wbTemperature": 60]),
        ])
        #expect(Self.pixel(out, 25, 60)[0] > 0.45)
        #expect(Self.pixel(out, 85, 60)[0] < 0.35)
        let behind = Self.pixel(out, 5, 5)
        #expect(behind[0] > behind[2] + 0.02)
        let person = Self.pixel(out, 25, 60)
        #expect(abs(person[0] - person[2]) < 0.005)
    }

    @Test("Strength, off, inverted and a missing region do what they say")
    func switches() throws {
        guard MetalContext.shared != nil else { return }
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let bright = Self.mask("a", .person, person: 0, ["exposure": 30])
        let full = Self.pixel(try Self.render([bright]), 25, 60)[0]
        var half = bright
        half.amount = 50
        let some = Self.pixel(try Self.render([half]), 25, 60)[0]
        #expect(abs(some - (0.4 + full) / 2) < 0.004)
        var off = bright
        off.isOn = false
        #expect(abs(Self.pixel(try Self.render([off]), 25, 60)[0] - 0.4) < 0.002)
        var outside = bright
        outside.isInverted = true
        let inverted = try Self.render([outside])
        #expect(abs(Self.pixel(inverted, 25, 60)[0] - 0.4) < 0.002)
        #expect(abs(Self.pixel(inverted, 5, 5)[0] - full) < 0.004)
        // Inverting nobody must not take the whole photo.
        var nobody = outside
        nobody.parts = [MaskPart(.hair, person: 0)]
        #expect(abs(Self.pixel(try Self.render([nobody]), 5, 5)[0] - 0.4) < 0.002)
    }

    @Test("The red shows where a mask is, even one without sliders")
    func tint() throws {
        guard MetalContext.shared != nil else { return }
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let out = try Self.render([Self.mask("a", .person, person: 0, [:])], tinted: "a")
        let inside = Self.pixel(out, 25, 60)
        #expect(inside[0] > inside[1] + 0.15)
        #expect(abs(Self.pixel(out, 85, 60)[0] - 0.4) < 0.002)
    }

    @Test("A mask is an edit the graph runs for, and nothing without one")
    func activity() throws {
        guard let context = MetalContext.shared else { return }
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let node = try LocalMaskRenderNode(context: context)
        #expect(!node.isActive(for: RenderRequest()))
    }
}
