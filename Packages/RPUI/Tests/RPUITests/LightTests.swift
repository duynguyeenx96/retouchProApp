import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

import RPCore
import RPEngine
@testable import RPUI

/// White balance and "Khớp màu" on real files in a real project
/// (docs/ADR-0029): what gets written, to which photos, and what is reported.
@MainActor
@Suite("White balance and colour match")
struct LightTests {
    private let color = EditState.SectionKey.color

    /// Three photos of the same grey wall under three lights.
    private func project() throws -> TempProject {
        var temp = try TempProject(shots: 0)
        for (index, wall) in [(140, 140, 140), (170, 140, 105), (115, 140, 165)].enumerated() {
            let url = temp.root.appendingPathComponent("WALL\(index).png")
            let context = try #require(
                CGContext(
                    data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(
                CGColor(
                    srgbRed: CGFloat(wall.0) / 255, green: CGFloat(wall.1) / 255,
                    blue: CGFloat(wall.2) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(destination))
            try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
        }
        return temp
    }

    /// The wall as the render would show it with the photo's saved sliders.
    private func wall(_ rgb: SIMD3<Double>, _ state: EditState) -> SIMD3<Double> {
        let linear = SIMD3(
            pow((rgb.x / 255 + 0.055) / 1.055, 2.4), pow((rgb.y / 255 + 0.055) / 1.055, 2.4),
            pow((rgb.z / 255 + 0.055) / 1.055, 2.4))
        let s = ColorSliders(state)
        return ColorMatch.apply(
            temperature: s.wbTemperature, tint: s.wbTint, exposure: s.exposure, to: linear)
    }

    @Test("Auto balances every selected photo on its own, one undo step each")
    func auto() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        await model.selectAllShots()
        await model.autoWhiteBalance()

        let ids = temp.project.shots.map(\.id)
        let warm = try temp.store.loadEditState(for: ids[1])
        let cool = try temp.store.loadEditState(for: ids[2])
        #expect(warm.slider("wbTemperature", in: color) < -5)
        #expect(cool.slider("wbTemperature", in: color) > 5)
        for (rgb, state) in [(SIMD3(170.0, 140, 105), warm), (SIMD3(115.0, 140, 165), cool)] {
            let c = wall(rgb, state)
            #expect(c.max() / c.min() < 1.03)
        }
        // The grey photo was already right.
        #expect(try temp.store.loadEditState(for: ids[0]) == EditState())
        #expect(model.lightMessage?.contains("2 ảnh") == true)
        #expect(model.lightProgress == nil && !model.isLightBusy)

        await model.select(shotID: ids[1])
        #expect(model.canUndo)
        await model.undo()
        #expect(model.slider("wbTemperature", in: color) == 0)
    }

    @Test("Match follows the reference as edited, spares it, and leaves other sliders")
    func match() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let ids = temp.project.shots.map(\.id)
        var reference = EditState()
        reference.setSlider("wbTemperature", in: color, to: 15)
        try temp.store.saveEditState(reference, for: ids[0])
        var other = EditState()
        other.setSlider("contrast", in: color, to: 30)
        other.setSlider("exposure", in: color, to: 10)
        try temp.store.saveEditState(other, for: ids[1])

        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.useAsColorReference(ids[0])
        await model.selectAllShots()
        #expect(model.colorMatchTargetIDs == [ids[1], ids[2]])
        await model.matchColorToReference()

        #expect(try temp.store.loadEditState(for: ids[0]) == reference)
        let goal = wall(SIMD3(140.0, 140, 140), reference)
        let after = try temp.store.loadEditState(for: ids[1])
        #expect(after.slider("contrast", in: color) == 30)
        #expect(after.slider("exposure", in: color) == 10)
        let got = wall(SIMD3(170.0, 140, 105), after)
        #expect(abs(got.x / got.y / (goal.x / goal.y) - 1) < 0.03)
        #expect(abs(got.z / got.y / (goal.z / goal.y) - 1) < 0.03)

        // Running it again changes nothing: photos are measured on the original.
        await model.matchColorToReference()
        #expect(model.lightMessage?.contains("Không có ảnh nào thay đổi") == true)
    }

    @Test("Matching faces without a face says so and writes nothing")
    func matchWithoutFace() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let ids = temp.project.shots.map(\.id)
        model.useAsColorReference(ids[0])
        model.colorAnchor = .skin
        await model.selectAllShots()
        await model.matchColorToReference()
        #expect(model.lightMessage?.contains("không có mặt") == true)
        #expect(try temp.store.loadEditState(for: ids[1]) == EditState())
        #expect(!model.isLightBusy)
    }

    @Test("As Shot clears temperature and tint only")
    func asShot() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        model.setSlider("wbTemperature", in: color, to: 30)
        model.setSlider("wbTint", in: color, to: -10)
        model.setSlider("exposure", in: color, to: 12)
        await model.resetWhiteBalance()
        #expect(model.slider("wbTemperature", in: color) == 0)
        #expect(model.slider("wbTint", in: color) == 0)
        #expect(model.slider("exposure", in: color) == 12)
    }

    @Test("The picker balances on the clicked spot and refuses a blown one")
    func picker() async throws {
        let temp = try project()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let warm = temp.project.shots[1]
        await model.select(shotID: warm.id)
        let image = try ImageDecoder.decode(
            contentsOf: model.originalURL(for: warm), maxPixelSize: 2048
        ).cgImage
        #expect(await model.pickWhite(at: CGPoint(x: 60, y: 40), in: image))
        let c = wall(SIMD3(170.0, 140, 105), try temp.store.loadEditState(for: warm.id))
        #expect(c.max() / c.min() < 1.03)
        #expect(await model.pickWhite(at: CGPoint(x: 900, y: 40), in: image) == false)
    }

    @Test("The picker tool and the mask brush are exclusive")
    func tool() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.macTool = .mask
        chrome.maskBrush = .add
        chrome.macTool = .whitePicker
        #expect(chrome.maskBrush == nil)
        chrome.tab = .library
        #expect(chrome.macTool == .pan)
    }
}
