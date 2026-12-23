import CoreGraphics
import Foundation
import Testing

@testable import RPCore

@Suite("Crop geometry")
struct PhotoCropTests {
    private let landscape = CGSize(width: 6000, height: 4000)

    private func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 1e-6) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test("No crop maps every pixel to itself and stores nothing")
    func identity() {
        let frame = CropFrame.cropped(PhotoCrop(), imageSize: landscape)
        #expect(frame.size == landscape)
        #expect(near(frame.imagePoint(CGPoint(x: 10, y: 20)), CGPoint(x: 10, y: 20)))
        var state = EditState()
        state.crop = PhotoCrop()
        #expect(state.isDefault)
    }

    @Test("Turned once clockwise, the photo's top-left is at the output's top-right")
    func turns() {
        var crop = PhotoCrop()
        crop.quarterTurns = 1
        let frame = CropFrame.cropped(crop, imageSize: landscape)
        #expect(frame.size == CGSize(width: 4000, height: 6000))
        #expect(near(frame.imagePoint(CGPoint(x: 4000, y: 0)), .zero))
        #expect(near(frame.imagePoint(.zero), CGPoint(x: 0, y: 4000)))
        crop.quarterTurns = 2
        #expect(near(CropFrame.cropped(crop, imageSize: landscape).imagePoint(.zero), CGPoint(x: 6000, y: 4000)))
        crop.quarterTurns = 3
        #expect(near(CropFrame.cropped(crop, imageSize: landscape).imagePoint(.zero), CGPoint(x: 6000, y: 0)))
    }

    @Test("Turning keeps the same part of the photo, and four turns come back")
    func turningKeepsTheContent() {
        var crop = PhotoCrop()
        crop.centre = CGPoint(x: 0.3, y: 0.6)
        crop.size = CGSize(width: 0.4, height: 0.5)
        let before = CropFrame.cropped(crop, imageSize: landscape)
        let content = before.imagePoint(CGPoint(x: before.size.width / 2, y: before.size.height / 2))
        for clockwise in [true, false] {
            let after = CropFrame.cropped(crop.turned(clockwise: clockwise), imageSize: landscape)
            #expect(near(after.imagePoint(CGPoint(x: after.size.width / 2, y: after.size.height / 2)), content))
            #expect(after.size == CGSize(width: before.size.height, height: before.size.width))
        }
        var round = crop
        for _ in 0..<4 { round = round.turned(clockwise: true) }
        #expect(near(round.centre, crop.centre) && round.quarterTurns == 0)
    }

    @Test("A positive angle turns the photo clockwise")
    func direction() {
        var crop = PhotoCrop()
        crop.angle = 10
        let frame = CropFrame.whole(crop, imageSize: landscape)
        let middle = CGPoint(x: frame.size.width / 2, y: frame.size.height / 2)
        // A point right of the centre moves down on screen (y grows downwards).
        let right = frame.outputPoint(ofImage: CGPoint(x: 5000, y: 2000))
        #expect(right.x > middle.x && right.y > middle.y)
    }

    @Test("A tilt never shows empty corners, keeps the shape, and turning back restores the size",
        arguments: [-30.0, -3, 0.5, 12, 45], [0, 1])
    func tiltStaysInside(angle: Double, turns: Int) {
        var crop = PhotoCrop()
        crop.quarterTurns = turns
        crop.angle = angle
        crop.centre = CGPoint(x: 0.4, y: 0.55)
        crop.size = CGSize(width: 0.8, height: 0.7)
        let frame = CropFrame.cropped(crop, imageSize: landscape)
        for x in [0, frame.size.width] {
            for y in [0, frame.size.height] {
                let p = frame.imagePoint(CGPoint(x: x, y: y))
                #expect(p.x > -0.01 && p.y > -0.01 && p.x < 6000.01 && p.y < 4000.01)
            }
        }
        var straight = crop
        straight.angle = 0
        let level = CropFrame.cropped(straight, imageSize: landscape)
        #expect(abs(level.size.width / level.size.height - frame.size.width / frame.size.height) < 2e-3)
        let asked: CGFloat = turns == 0 ? 4800 : 3200
        #expect(level.size.width == asked)
    }

    @Test("Aspect presets give the largest crop of that shape")
    func aspect() {
        let square = CropFrame.cropped(
            PhotoCrop().fitted(to: 1, imageSize: landscape), imageSize: landscape)
        #expect(square.size == CGSize(width: 4000, height: 4000))
        #expect(square.centre == CGPoint(x: 3000, y: 2000))
        let wide = CropFrame.cropped(
            PhotoCrop().fitted(to: 16.0 / 9, imageSize: landscape), imageSize: landscape)
        #expect(wide.size == CGSize(width: 6000, height: 3375))
    }

    @Test("The crop tool reads back the rectangle it wrote")
    func rectRoundTrip() {
        var crop = PhotoCrop()
        crop.angle = 7
        crop.quarterTurns = 1
        let whole = CropFrame.whole(crop, imageSize: landscape)
        let rect = whole.dragged(whole.rect(of: crop), handle: .topLeft, by: CGSize(width: 900, height: 700))
        let back = whole.rect(of: whole.crop(crop, movedTo: rect))
        #expect(abs(back.minX - rect.minX) < 2 && abs(back.maxY - rect.maxY) < 2)
        #expect(abs(back.width - rect.width) < 2)
    }

    @Test("Dragging stops at the photo's edge, slides along it, and keeps a locked ratio")
    func dragging() {
        var crop = PhotoCrop()
        crop.size = CGSize(width: 0.5, height: 0.5)
        let whole = CropFrame.whole(crop, imageSize: landscape)
        let start = whole.rect(of: crop)
        #expect(start == CGRect(x: 1500, y: 1000, width: 3000, height: 2000))

        let moved = whole.dragged(start, handle: nil, by: CGSize(width: 9000, height: 300))
        #expect(abs(moved.maxX - 6000) < 0.1 && abs(moved.minY - 1300) < 0.1)
        #expect(moved.size == start.size)

        let free = whole.dragged(start, handle: .right, by: CGSize(width: -600, height: 50))
        #expect(free == CGRect(x: 1500, y: 1000, width: 2400, height: 2000))

        for handle in CropFrame.Handle.allCases {
            let out = handle.direction
            let locked = whole.dragged(
                start, handle: handle, by: CGSize(width: out.x * 5000, height: out.y * 5000), ratio: 1.5)
            #expect(abs(locked.width / locked.height - 1.5) < 1e-6)
            #expect(whole.contains(locked) && locked.width > start.width)
        }
        let tiny = whole.dragged(start, handle: .bottomRight, by: CGSize(width: -9000, height: -9000))
        #expect(tiny.width == 200 && tiny.minX == start.minX)
    }

    @Test("The crop survives a save and is neither in a preset nor moved by one")
    func document() throws {
        var state = EditState()
        var crop = PhotoCrop()
        crop.quarterTurns = 3
        crop.angle = -2.4
        crop.centre = CGPoint(x: 0.45, y: 0.5)
        crop.size = CGSize(width: 0.7, height: 0.6)
        state.crop = crop
        let saved = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(state))
        #expect(saved.crop == crop)
        #expect(Preset(name: "p", from: state).isEmpty)
        #expect(state.applying(BuiltInPresets.templates[0]).crop == crop)
        #expect(state.withoutCrop.isDefault)
    }

    @Test("On a photo of another shape only the ratio goes along")
    func adapting() {
        var crop = PhotoCrop().fitted(to: 5.0 / 4, imageSize: landscape)
        crop.angle = 2
        #expect(crop.adapted(from: landscape, to: CGSize(width: 3000, height: 2000)) == crop)
        let portrait = CGSize(width: 4000, height: 6000)
        let adapted = CropFrame.cropped(
            crop.adapted(from: landscape, to: portrait), imageSize: portrait)
        #expect(abs(adapted.size.width / adapted.size.height - 0.8) < 0.002)
    }
}
