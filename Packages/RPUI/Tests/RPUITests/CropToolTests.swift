import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

import RPCore
import RPEngine
@testable import RPUI

#if os(macOS)
    import AppKit
#endif

/// "Cắt & xoay" (docs/ADR-0031), up to the pixels of the canvas.
@MainActor
@Suite("Crop tool", .serialized)
struct CropToolTests {
    private func half() -> PhotoCrop {
        var crop = PhotoCrop()
        crop.centre = CGPoint(x: 0.25, y: 0.5)
        crop.size = CGSize(width: 0.5, height: 1)
        return crop
    }

    @Test("A crop is one undo step, kept on disk, and shown by the thumbnail")
    func commitAndUndo() async throws {
        let temp = try TempProject(shots: 2)
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let shot = try #require(model.activeShot)
        model.setCrop(half())
        await model.commitEditState()
        #expect(try temp.store.loadEditState(for: shot.id).crop == half())
        #expect(model.thumbnailRequest(for: shot).editState.crop == half())
        #expect(model.isEdited(shot))
        await model.undo()
        #expect(model.crop.isIdentity)
        #expect(model.thumbnailRequest(for: shot).editState.isDefault)
    }

    @Test("Dragging the crop never re-runs the render graph")
    func graphStaysPut() async throws {
        let context = try #require(MetalContext.shared)
        let temp = try TempProject(shots: 1)
        defer { temp.cleanUp() }
        let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
        let version = live.version
        model.setCrop(half())
        #expect(live.version == version)
        model.setSlider("exposure", in: EditState.SectionKey.color, to: 10)
        #expect(live.version != version)
    }

    @Test("The selection takes the crop and keeps its own colour; one batch undo takes it back")
    func batch() async throws {
        let context = try #require(MetalContext.shared)
        let temp = try TempProject(shots: 3)
        defer { temp.cleanUp() }
        let ids = temp.project.shots.map(\.id)
        var own = EditState()
        own.setSlider("contrast", in: EditState.SectionKey.color, to: 12)
        try temp.store.saveEditState(own, for: ids[1])
        let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
        let photo = try await PreviewImageCache().image(
            for: PreviewRequest(
                originalURL: temp.store.originalURL(for: temp.project.shots[0]), maxPixelSize: 2048))
        await live.open(photo, contentHash: "a", editState: model.activeEditState)

        model.setCrop(half())
        await model.selectAllShots()
        await model.applyCropToSelection()
        var wanted = own
        wanted.crop = half()
        #expect(try temp.store.loadEditState(for: ids[1]) == wanted)
        #expect(try temp.store.loadEditState(for: ids[2]).crop == half())
        await model.undoLastBatch()
        #expect(try temp.store.loadEditState(for: ids[1]) == own)
        #expect(model.crop == half(), "the open photo's crop is not part of the batch")
    }

    @Test("A press finds the corner, the edge, the inside, or nothing")
    func grabbing() {
        let rect = CGRect(x: 100, y: 100, width: 300, height: 200)
        func target(_ x: CGFloat, _ y: CGFloat) -> CropFrame.Handle?? {
            CropOverlay.target(at: CGPoint(x: x, y: y), of: rect)
        }
        #expect(target(92, 95) == .some(.topLeft))
        #expect(target(405, 302) == .some(.bottomRight))
        #expect(target(250, 97) == .some(.top))
        #expect(target(402, 200) == .some(.right))
        #expect(target(250, 200) == .some(.none))
        #expect(target(50, 50) == nil)
    }

    @Test("The panel opens on the shape a crop already has")
    func aspect() {
        let whole = CGSize(width: 6000, height: 4000)
        #expect(CropAspect.matching(whole, whole: whole) == .original)
        #expect(CropAspect.matching(CGSize(width: 3200, height: 4000), whole: whole) == .r4x5)
        #expect(CropAspect.matching(CGSize(width: 3200, height: 3100), whole: whole) == .free)
        #expect(CropAspect.r4x5.ratio(landscape: false, whole: whole) == 0.8)
        #expect(CropAspect.free.ratio(landscape: true, whole: whole) == nil)
    }

    @Test("The straighten row speaks tenths of a degree")
    func degrees() {
        let entry = SliderValueEntry(unit: .tenthDegrees, range: -150...150)
        #expect(entry.displayText(for: 24) == "+2.4°")
        #expect(entry.displayText(for: -7) == "-0.7°")
        #expect(entry.parse("-1,5°") == -15)
        #expect(entry.parse("90") == 150)
    }

    @Test("The crop tool and the panels on the right never overlap")
    func exclusive() {
        let chrome = EditorChrome()
        chrome.macTool = .mask
        chrome.maskBrush = .add
        chrome.macTool = .crop
        #expect(chrome.maskBrush == nil)
        chrome.presetLibrary = .templates
        chrome.macTool = .pan
        chrome.macTool = .crop
        #expect(chrome.presetLibrary == nil)
        let colour = RailLayout.colorItem
        #expect(!chrome.isRailItemActive(colour))
        chrome.selectRailItem(colour)
        #expect(chrome.macTool == .pan && chrome.isRailItemActive(colour))
    }

    #if os(macOS)
        /// Red grows to the right, green grows downwards: a pixel's colour is its
        /// position on the photo.
        private func writePhoto(to url: URL, width: Int, height: Int) throws {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    bytes[(y * width + x) * 4] = UInt8(255 * x / width)
                    bytes[(y * width + x) * 4 + 1] = UInt8(255 * y / height)
                    bytes[(y * width + x) * 4 + 2] = 128
                }
            }
            let image = try #require(
                CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent))
            let file = try #require(
                CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(file, image, nil)
            #expect(CGImageDestinationFinalize(file))
        }

        /// Draws a view without putting a window on the screen. With `isReady` it
        /// keeps drawing until that holds: how long the canvas takes to load its
        /// photo depends on what else the machine is doing.
        private func draw(
            _ view: some View, size: CGSize, isReady: ((Drawing) -> Bool)? = nil
        ) async throws -> Drawing {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
            func snapshot() throws -> NSBitmapImageRep {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return bitmap
            }
            var bitmap = try snapshot()
            if let isReady {
                let deadline = ContinuousClock.now + .seconds(20)
                while try !isReady(Drawing(#require(bitmap.cgImage), size: size)),
                    ContinuousClock.now < deadline
                {
                    try await Task.sleep(for: .milliseconds(50))
                    host.layoutSubtreeIfNeeded()
                    bitmap = try snapshot()
                }
            }
            if let folder = ProcessInfo.processInfo.environment["RP_SNAPSHOT_DIR"] {
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: folder).appendingPathComponent(
                        "\(UUID().uuidString).png"))
            }
            return try Drawing(#require(bitmap.cgImage), size: size)
        }

        /// The view's pixels in sRGB, whatever profile the display has.
        private struct Drawing {
            private let bytes: [UInt8]
            private let width: Int
            private let scale: CGFloat

            init(_ image: CGImage, size: CGSize) throws {
                var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
                let context = try #require(
                    CGContext(
                        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                self.bytes = bytes
                width = image.width
                scale = CGFloat(image.width) / size.width
            }

            func colour(_ x: CGFloat, _ y: CGFloat) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
                let at = (Int(y * scale) * width + Int(x * scale)) * 4
                return (
                    CGFloat(bytes[at]) / 255, CGFloat(bytes[at + 1]) / 255,
                    CGFloat(bytes[at + 2]) / 255
                )
            }
        }

        @Test("The untouched side of the canvas shows the same crop", arguments: [0, 1, 3], [0.0, 8])
        func canvasPixels(turns: Int, angle: Double) async throws {
            var temp = try TempProject(shots: 0)
            defer { temp.cleanUp() }
            let photo = temp.root.appendingPathComponent("photo.png")
            try writePhoto(to: photo, width: 300, height: 200)
            try temp.store.addShot(copyingOriginalAt: photo, into: &temp.project)
            // No GPU preview: the canvas then draws the photo itself.
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            var crop = PhotoCrop()
            crop.quarterTurns = turns
            crop.angle = angle
            crop.centre = CGPoint(x: 0.4, y: 0.55)
            crop.size = CGSize(width: 0.6, height: 0.7)
            model.setCrop(crop)
            let size = CGSize(width: 400, height: 300)
            let bitmap = try await draw(
                CanvasView(model: model, cache: PreviewImageCache()), size: size,
                // The photo's blue is 128 everywhere, the canvas is near black.
                isReady: { abs($0.colour(size.width / 2, size.height / 2).blue - 0.5) < 0.05 })

            let layout = CropFrame.cropped(crop, imageSize: CGSize(width: 300, height: 200))
            let shown = CanvasViewport().imageFrame(imageSize: layout.size, viewSize: size)
            for (fx, fy) in [(0.1, 0.1), (0.9, 0.1), (0.5, 0.5), (0.1, 0.9), (0.9, 0.9)] {
                let at = CGPoint(x: layout.size.width * fx, y: layout.size.height * fy)
                let source = layout.imagePoint(at)
                let colour = bitmap.colour(shown.minX + at.x, shown.minY + at.y)
                #expect(abs(colour.red - source.x / 300) < 0.03, "\(fx) \(fy)")
                #expect(abs(colour.green - source.y / 200) < 0.03, "\(fx) \(fy)")
            }
        }

        @Test("Mụn: healed marks are red on Trước and only ringed on Sau, in its panel only")
        func blemishMarks() async throws {
            var temp = try TempProject(shots: 0)
            defer { temp.cleanUp() }
            let photo = temp.root.appendingPathComponent("photo.png")
            try writePhoto(to: photo, width: 300, height: 300)
            try temp.store.addShot(copyingOriginalAt: photo, into: &temp.project)
            var state = EditState()
            AutoBlemishes.write(
                AutoBlemishes(marks: [
                    .init(DetectedBlemish(
                        spot: BlemishSpot(x: 0.25, y: 0.5, radius: 0.05), contrast: 0.4,
                        isMole: false)),
                    .init(DetectedBlemish(
                        spot: BlemishSpot(x: 0.25, y: 0.8, radius: 0.05), contrast: 0.4,
                        isMole: true)),
                ]), into: &state)
            try temp.store.saveEditState(state, for: temp.project.shots[0].id)
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            model.beforeAfter.mode = .sideBySide
            let chrome = EditorChrome()
            let gap = RPTheme.Metrics.macCanvasGap
            // Two 300 pt panes, so a view point is a photo pixel. The photo's own
            // red is 0.25 at the marks.
            func reds() async throws -> [Double] {
                let drawn = try await draw(
                    CanvasView(model: model, cache: PreviewImageCache(), chrome: chrome),
                    size: CGSize(width: 600 + gap, height: 300),
                    isReady: { $0.colour(150, 250).blue > 0.4 })
                return [(75.0, 150.0), (375 + gap, 150), (390 + gap, 150), (75, 240)].map {
                    Double(drawn.colour($0.0, $0.1).red)
                }
            }
            chrome.selectGroup(SliderPanelLayout.PanelKey.acne)
            let shown = try await reds()
            #expect(shown[0] > 0.4)
            #expect(abs(shown[1] - 0.25) < 0.05)
            #expect(shown[2] > 0.5)
            #expect(abs(shown[3] - 0.25) < 0.05)

            model.showsBlemishMarks = false
            #expect(try await reds()[0] < 0.3)
            model.showsBlemishMarks = true
            chrome.selectGroup(SliderPanelLayout.PanelKey.smooth)
            #expect(try await reds()[0] < 0.3)
        }

        @Test("The crop tool draws the whole photo with the rectangle, and the panel")
        func toolDraws() async throws {
            let context = try #require(MetalContext.shared)
            var temp = try TempProject(shots: 0)
            defer { temp.cleanUp() }
            for index in 0..<2 {
                let photo = temp.root.appendingPathComponent("photo\(index).png")
                try writePhoto(to: photo, width: 300 + index, height: 200)
                try temp.store.addShot(copyingOriginalAt: photo, into: &temp.project)
            }
            let chrome = EditorChrome()
            chrome.macTool = .crop
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            var crop = PhotoCrop().fitted(to: 0.8, imageSize: CGSize(width: 300, height: 200))
            crop.angle = 6
            model.setCrop(crop)
            let bitmap = try await draw(
                CanvasView(model: model, cache: PreviewImageCache(), chrome: chrome),
                size: CGSize(width: 500, height: 360))
            // The middle is lit, a corner of the photo outside the rectangle is dimmed.
            #expect(abs(bitmap.colour(262, 170).blue - 0.5) < 0.05)
            #expect(bitmap.colour(125, 180).blue < 0.3 && bitmap.colour(125, 180).blue > 0.1)

            let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
            let second = try await EditorModel.open(bundleURL: temp.store.bundleURL, live: live)
            let photo = try await PreviewImageCache().image(
                for: PreviewRequest(
                    originalURL: temp.store.originalURL(for: temp.project.shots[0]),
                    maxPixelSize: 2048))
            await live.open(photo, contentHash: "a", editState: second.activeEditState)
            second.setCrop(crop)
            await second.selectAllShots()
            _ = try await draw(
                SliderPanelView(model: second, chrome: chrome), size: CGSize(width: 300, height: 420))
            #expect(chrome.cropAspect == .r4x5)

            // The lit shape follows an undo, and stays put while the crop fits it.
            let host = NSHostingView(rootView: SliderPanelView(model: second, chrome: chrome))
            host.frame = CGRect(x: 0, y: 0, width: 300, height: 420)
            let window = NSWindow(
                contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = host
            func settle() async throws {
                for _ in 0..<10 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            try await settle()
            chrome.cropAspect = .free
            second.setCrop(PhotoCrop())
            try await settle()
            #expect(chrome.cropAspect == .free)
            chrome.cropAspect = .r4x5
            second.setCrop(crop)
            try await settle()
            #expect(chrome.cropAspect == .r4x5)
            second.setCrop(PhotoCrop())
            try await settle()
            #expect(chrome.cropAspect == .original)
        }
    #endif
}
