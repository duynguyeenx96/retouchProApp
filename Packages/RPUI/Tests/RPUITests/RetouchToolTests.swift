import CoreGraphics
import Foundation
import RPCore
import RPEngine
import Testing

@testable import RPUI

/// The strokes of "Tẩy vết" as part of the photo's document, and the tool's own
/// state (docs/ADR-0053).
@MainActor
@Suite("Tẩy vết strokes")
struct RetouchToolTests {
    /// Even grey with one dark line across the middle.
    static func picture() throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.6, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 148, width: 400, height: 4))
        return try #require(context.makeImage())
    }

    static let line = (0...20).map { CGPoint(x: 0.3 + 0.01 * Double($0), y: 0.375) }

    @Test("Painting finds a source, is one undo step, and survives a reopen")
    func document() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let picture = try Self.picture()

        let first = await model.addRetouchStroke(
            Self.line, mode: .remove, radius: 0.015, feather: 0.4, opacity: 1, picture: picture)
        #expect(first == .added(0))
        let stroke = try #require(model.retouchStrokes.first)
        #expect(stroke.points.count == 2)
        // Off the line it covers.
        #expect(abs(stroke.offset.dy) > 0.02)

        let copy = RetouchStroke(
            mode: .clone, points: Self.line, radius: 0.015, offset: CGVector(dx: 0, dy: 0.225))
        #expect(model.beginRetouchStroke(copy) == 1)
        model.dropRetouchStroke(at: 1)
        #expect(model.retouchStrokes == [stroke])
        #expect(model.beginRetouchStroke(copy) == 1)
        await model.commitEditState()

        await model.undo()
        #expect(model.retouchStrokes == [stroke])
        await model.redo()
        #expect(model.retouchStrokes.count == 2)
        await model.removeRetouchStroke(at: 0)
        #expect(model.retouchStrokes.map(\.mode) == [.clone])
        await model.flushPendingWrites()
        let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        #expect(reopened.retouchStrokes == model.retouchStrokes)
    }

    @Test("Tóc con needs no source, not even a picture to look for one in")
    func hair() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let result = await model.addRetouchStroke(
            Self.line, mode: .hair, radius: 0.04, feather: 0.4, opacity: 1, takesAll: true)
        #expect(result == .added(0))
        let stroke = try #require(model.retouchStrokes.first)
        #expect(stroke.mode == .hair && stroke.takesAll && stroke.offset == .zero)
        // Nothing to drag, so ⌘ on it does not start a drag.
        #expect(stroke.contains(Self.line[3]) && !stroke.sourceContains(Self.line[3]))
        await model.undo()
        #expect(model.retouchStrokes.isEmpty)
    }

    @Test("Tóc con has a brush of its own size, and Tóc opens it")
    func hairBrush() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let chrome = EditorChrome()
        chrome.selectGroup(EditState.SectionKey.hair)
        chrome.openHairBrush()
        #expect(chrome.macTool == .heal && chrome.retouchMode == .hair)
        #expect(model.retouchRadius(chrome) > 3 * model.defaultBlemishRadius)
        chrome.setRetouchRadius(0.05)
        #expect(model.retouchRadius(chrome) == 0.05)
        chrome.retouchMode = .remove
        #expect(model.retouchRadius(chrome) == model.defaultBlemishRadius)
        chrome.setRetouchRadius(0.01)
        chrome.retouchMode = .hair
        #expect(model.retouchRadius(chrome) == 0.05 && chrome.healRadius == 0.01)
        // It has no source to keep.
        chrome.retouchMode = .clone
        chrome.retouchAnchor = .zero
        chrome.retouchMode = .hair
        #expect(chrome.retouchAnchor == nil)
    }

    @Test("No room for a source leaves the photo alone")
    func noSource() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let across = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.65), CGPoint(x: 0.1, y: 0.65)]
        let result = await model.addRetouchStroke(
            across, mode: .remove, radius: 0.1, feather: 0.4, opacity: 1,
            picture: try Self.picture())
        #expect(result == .noSource)
        #expect(!model.hasRetouching && !model.canUndo)
    }

    @Test("The source can be dragged but stays on the photo; another can be asked for")
    func source() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let picture = try Self.picture()
        _ = await model.addRetouchStroke(
            Self.line, mode: .remove, radius: 0.015, feather: 0.4, opacity: 1, picture: picture)
        let whole = CGSize(width: 1, height: 0.75)

        model.moveRetouchSource(at: 0, to: CGVector(dx: 0.1, dy: 0.05), in: whole)
        #expect(model.retouchStrokes[0].offset == CGVector(dx: 0.1, dy: 0.05))
        model.moveRetouchSource(at: 0, to: CGVector(dx: 5, dy: -5), in: whole)
        let stroke = model.retouchStrokes[0]
        let box = stroke.bounds.offsetBy(dx: stroke.offset.dx, dy: stroke.offset.dy)
        #expect(abs(box.maxX - 1) < 1e-9 && abs(box.minY) < 1e-9)
        await model.commitEditState()

        let chrome = EditorChrome()
        chrome.macTool = .heal
        chrome.pickedRetouch = 0
        var seen: Set<CGVector> = []
        for _ in 0..<3 {
            #expect(await model.findAnotherRetouchSource(
                for: 0, tried: Array(seen), picture: picture))
            #expect(seen.insert(model.retouchStrokes[0].offset).inserted)
        }
    }

    @Test("Đặt lại takes the strokes and the dots, and leaves what Mụn found")
    func reset() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        var state = model.activeEditState
        let mark = DetectedBlemish(spot: BlemishSpot(x: 0.8, y: 0.2, radius: 0.01), contrast: 0.5, isMole: false)
        AutoBlemishes.write(AutoBlemishes(marks: []).updated(with: [mark]), into: &state)
        model.replaceActiveEditState(state)
        await model.commitEditState()
        await model.toggleBlemishSpot(at: CGPoint(x: 0.3, y: 0.2), radius: 0.01)
        _ = await model.addRetouchStroke(
            Self.line, mode: .heal, radius: 0.015, feather: 0.4, opacity: 1,
            picture: try Self.picture())
        #expect(model.hasRetouching)
        await model.clearRetouching()
        #expect(!model.hasRetouching)
        #expect(model.autoBlemishes?.marks.count == 1)
    }

    @Test("Taking away what lies under the pointer: the newest stroke, then a dot, then what Mụn found")
    func removeUnderPointer() async throws {
        let temp = try TempProject()
        defer { temp.cleanUp() }
        let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        let at = CGPoint(x: 0.3, y: 0.2)
        var state = model.activeEditState
        let mark = DetectedBlemish(spot: BlemishSpot(x: 0.8, y: 0.2, radius: 0.01), contrast: 0.5, isMole: false)
        AutoBlemishes.write(AutoBlemishes(marks: []).updated(with: [mark]), into: &state)
        BlemishSpots.write([BlemishSpot(x: 0.3, y: 0.2, radius: 0.01)], into: &state)
        RetouchStrokes.write(
            [RetouchStroke(mode: .remove, points: [at], radius: 0.01, offset: CGVector(dx: 0.1, dy: 0))],
            into: &state)
        model.replaceActiveEditState(state)
        await model.commitEditState()

        #expect(await !model.removeRetouching(at: CGPoint(x: 0.5, y: 0.5)))
        #expect(await model.removeRetouching(at: at))
        #expect(model.retouchStrokes.isEmpty && model.blemishSpots.count == 2)
        #expect(await model.removeRetouching(at: at))
        #expect(model.blemishSpots.count == 1)
        #expect(await model.removeRetouching(at: CGPoint(x: 0.8, y: 0.2)))
        #expect(model.blemishSpots.isEmpty)
        #expect(await !model.removeRetouching(at: at))
    }

    @Test("The tool holds the panel, forgets its stroke when put away, and shares no click")
    func chrome() {
        let chrome = EditorChrome()
        chrome.tab = .edit
        chrome.presetLibrary = .templates
        chrome.macTool = .heal
        #expect(chrome.presetLibrary == nil)
        #expect(!RailLayout.allItems.contains { chrome.isRailItemActive($0) })
        chrome.retouchMode = .clone
        chrome.retouchAnchor = CGPoint(x: 0.1, y: 0.1)
        chrome.pickedRetouch = 2
        chrome.triedSources = [.zero]
        chrome.pickedRetouch = 1
        #expect(chrome.triedSources.isEmpty)
        // The sliders are the next stroke's until one is picked on purpose.
        #expect(!chrome.changesPickedRetouch)
        chrome.pickRetouch(1)
        #expect(chrome.changesPickedRetouch)
        chrome.pickedRetouch = 1
        #expect(!chrome.changesPickedRetouch)
        chrome.retouchAnchorWay = .zero
        chrome.retouchMode = .remove
        #expect(chrome.retouchAnchor == nil && chrome.retouchAnchorWay == nil)
        chrome.macTool = .pan
        #expect(chrome.pickedRetouch == nil)
    }

    @Test("What was painted is outlined only while a press is to point at it")
    func outlines() {
        let chrome = EditorChrome()
        chrome.macTool = .heal
        for mode in RetouchMode.allCases {
            chrome.retouchMode = mode
            #expect(!chrome.outlinesRetouching(option: false, command: false))
            #expect(chrome.outlinesRetouching(option: false, command: true))
            // With the others ⌥ picks a place on the photo.
            #expect(chrome.outlinesRetouching(option: true, command: false) == !mode.picksSource)
            chrome.retouchTap = .option
            #expect(chrome.outlinesRetouching(option: false, command: false) == !mode.picksSource)
            chrome.retouchTap = .command
            #expect(chrome.outlinesRetouching(option: false, command: false))
            chrome.retouchTap = .none
        }
    }

    @Test("The size slider covers every size and comes back to the same one")
    func size() {
        for radius in [0.001, 0.006, 0.02, 0.1] {
            #expect(abs(BlemishBrush.radius(ofSize: BlemishBrush.size(of: radius)) - radius) < 1e-9)
        }
        #expect(BlemishBrush.size(of: 0.001) == 0 && BlemishBrush.size(of: 0.1) == 100)
    }
}

#if os(macOS)
    import AppKit
    import SwiftUI

    /// The mouse on the real canvas, in a window that is never shown.
    @MainActor
    @Suite("Tẩy vết on the canvas", .serialized)
    struct RetouchCanvasTests {
        @MainActor final class Stage {
            let model: EditorModel
            let chrome = EditorChrome()
            let host: NSView
            let window: NSWindow
            let events: CanvasEventCatcher.EventView
            /// The 400 x 300 photo fills a 400 x 300 canvas.
            static let size = CGSize(width: 400, height: 300)

            init(_ model: EditorModel) async throws {
                self.model = model
                chrome.tab = .edit
                host = NSHostingView(
                    rootView: CanvasView(model: model, cache: PreviewImageCache(), chrome: chrome)
                        .frame(width: Self.size.width, height: Self.size.height))
                window = NSWindow(
                    contentRect: CGRect(origin: .zero, size: Self.size), styleMask: .borderless,
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                func find(_ view: NSView) -> CanvasEventCatcher.EventView? {
                    if let found = view as? CanvasEventCatcher.EventView { return found }
                    return view.subviews.lazy.compactMap(find).first
                }
                var found: CanvasEventCatcher.EventView?
                for _ in 0..<4000 {
                    host.layoutSubtreeIfNeeded()
                    found = find(host)
                    if found != nil { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                events = try #require(found)
            }

            /// Returns at once when `done`. The limit is for the whole suite running
            /// at the same time.
            func settle(until done: () -> Bool) async throws {
                for _ in 0..<4000 {
                    host.layoutSubtreeIfNeeded()
                    if done() { return }
                    try await Task.sleep(for: .milliseconds(15))
                }
            }

            /// `points` from the canvas's top-left corner.
            func drag(
                _ points: [CGPoint], _ keys: NSEvent.ModifierFlags = [], during: () -> Void = {}
            ) throws {
                func event(_ type: NSEvent.EventType, _ at: CGPoint) throws -> NSEvent {
                    try #require(
                        NSEvent.mouseEvent(
                            with: type, location: events.convert(at, to: nil),
                            modifierFlags: keys, timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                            clickCount: 1, pressure: 1))
                }
                events.mouseDown(with: try event(.leftMouseDown, points[0]))
                for point in points.dropFirst() {
                    events.mouseDragged(with: try event(.leftMouseDragged, point))
                }
                during()
                events.mouseUp(with: try event(.leftMouseUp, points[points.count - 1]))
            }
        }

        static func project() throws -> (TempProject, URL) {
            var temp = try TempProject(shots: 0)
            let url = temp.root.appendingPathComponent("LINE.png")
            let picture = NSBitmapImageRep(cgImage: try RetouchToolTests.picture())
            try #require(picture.representation(using: .png, properties: [:])).write(to: url)
            try temp.store.addShot(copyingOriginalAt: url, into: &temp.project)
            return (temp, temp.store.bundleURL)
        }

        /// `deltaY` of a mouse event grows downwards, as the offset of the canvas does.
        @Test("The photo goes the way the mouse does, with any button")
        func pan() throws {
            let view = CanvasEventCatcher.EventView()
            var moved: [CGSize] = []
            view.onPan = { moved.append($0) }
            func event(_ type: CGEventType, _ button: CGMouseButton) throws -> NSEvent {
                let event = try #require(
                    CGEvent(
                        mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                        mouseButton: button))
                event.setIntegerValueField(.mouseEventDeltaX, value: -12)
                event.setIntegerValueField(.mouseEventDeltaY, value: 7)
                return try #require(NSEvent(cgEvent: event))
            }
            view.mouseDragged(with: try event(.leftMouseDragged, .left))
            view.rightMouseDragged(with: try event(.rightMouseDragged, .right))
            view.otherMouseDragged(with: try event(.otherMouseDragged, .center))
            #expect(moved == Array(repeating: CGSize(width: -12, height: 7), count: 3))
        }

        @Test("A press paints, ⌘ picks and moves the source, ⌥ takes away or picks the source")
        func mouse() async throws {
            let (temp, bundle) = try Self.project()
            defer { temp.cleanUp() }
            // No live preview: a Metal view waits a second per frame in a hidden
            // window, and holds up every other test.
            let model = try await EditorModel.open(bundleURL: bundle)
            let stage = try await Stage(model)
            defer { stage.window.contentView = nil }
            let chrome = stage.chrome
            chrome.macTool = .heal
            try await stage.settle(until: { stage.events.isRetouching })
            #expect(stage.events.isRetouching)
            let before = model.viewport

            // Xoá, along the dark line.
            try stage.drag(stride(from: 100.0, through: 200, by: 10).map { CGPoint(x: $0, y: 150) })
            try await stage.settle(until: { chrome.pickedRetouch == 0 })
            let first = try #require(model.retouchStrokes.first)
            #expect(chrome.pickedRetouch == 0 && first.mode == .remove)
            #expect(abs(first.points[0].x - 0.25) < 0.004 && abs(first.points[0].y - 0.375) < 0.004)
            #expect(abs(first.points[1].x - 0.5) < 0.004)
            #expect(model.viewport == before)

            // Picked with ⌘, its source follows the mouse.
            #expect(!chrome.changesPickedRetouch)
            try stage.drag([CGPoint(x: 120, y: 150)], .command)
            #expect(chrome.pickedRetouch == 0 && chrome.changesPickedRetouch)
            let source = CGPoint(
                x: 150 + first.offset.dx * 400, y: 150 + first.offset.dy * 400)
            try stage.drag([source, CGPoint(x: source.x + 20, y: source.y + 8)])
            try await stage.settle(until: { model.retouchStrokes[0].offset != first.offset })
            let moved = model.retouchStrokes[0].offset
            #expect(abs(moved.dx - first.offset.dx - 0.05) < 0.004)
            #expect(abs(moved.dy - first.offset.dy - 0.02) < 0.004)
            #expect(model.retouchStrokes.count == 1)

            // Clicks on and beside what is there only ever add.
            for (count, at) in [(2, 120.0), (3, 120), (4, 126)] {
                try stage.drag([CGPoint(x: at, y: 150)])
                try await stage.settle(until: { model.retouchStrokes.count == count })
                #expect(model.retouchStrokes.count == count && model.retouchStrokes[0].offset == moved)
            }
            // So does one on the source of the stroke before.
            let last = try #require(model.retouchStrokes.last)
            let there = CGPoint(
                x: (last.points[0].x + last.offset.dx) * 400,
                y: (last.points[0].y + last.offset.dy) * 400)
            try stage.drag([there])
            try await stage.settle(until: { model.retouchStrokes.count == 5 })
            #expect(model.retouchStrokes.count == 5 && model.blemishSpots.isEmpty)
            // ⌥ takes the newest away.
            try stage.drag([there], .option)
            try await stage.settle(until: { model.retouchStrokes.count == 4 })
            #expect(model.retouchStrokes.count == 4 && model.retouchStrokes[3] == last)

            // Sao chép wants a source first.
            chrome.retouchMode = .clone
            try stage.drag([CGPoint(x: 300, y: 150)])
            #expect(model.retouchStrokes.count == 4 && chrome.retouchMessage != nil)
            try stage.drag([CGPoint(x: 300, y: 60)], .option)
            #expect(chrome.retouchAnchor != nil)
            // The stroke is on the photo before the button is up.
            var seen = 0
            try stage.drag([CGPoint(x: 300, y: 150), CGPoint(x: 330, y: 150)], during: {
                seen = model.retouchStrokes.count
            })
            #expect(seen == 5 && model.retouchStrokes[4].points.count == 2)
            #expect(abs(model.retouchStrokes[4].offset.dy + 0.225) < 0.004)
            // ⌫ and "Bỏ vết này" work on the one just painted.
            #expect(chrome.pickedRetouch == 4 && !chrome.changesPickedRetouch)
            // The next goes on with the same picture; one of Vá starts at the source again.
            try stage.drag([CGPoint(x: 340, y: 160)])
            #expect(model.retouchStrokes[5].offset == model.retouchStrokes[4].offset)
            chrome.retouchMode = .heal
            try stage.drag([CGPoint(x: 200, y: 160)])
            #expect(abs(model.retouchStrokes[6].offset.dx - 0.25) < 0.004)
            #expect(model.retouchStrokes.map(\.mode) == Array(repeating: .remove, count: 4) + [.clone, .clone, .heal])
        }
    }
#endif
