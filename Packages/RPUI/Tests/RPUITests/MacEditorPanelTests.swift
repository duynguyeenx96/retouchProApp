#if os(macOS)
    import AppKit
    import RPCore
    import SwiftUI
    import Testing

    @testable import RPUI

    /// The Mac editor's two sides (docs/ADR-0041), laid out for real in a window
    /// that is never shown.
    @Suite("Mac editor panels", .serialized)
    @MainActor
    struct MacEditorPanelTests {
        @Test("The left panel is there when there is room, and goes with its presets when not")
        func leftPanel() async throws {
            let temp = try TempProject(shots: 1)
            defer { temp.cleanUp() }
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            let key = "macEditor.leftPanel"
            let saved = UserDefaults.standard.object(forKey: key)
            defer { UserDefaults.standard.set(saved, forKey: key) }
            for (width, wants, shows) in [(1440.0, true, true), (1440, false, false), (1100, true, false)] {
                UserDefaults.standard.set(wants, forKey: key)
                let chrome = EditorChrome()
                chrome.presetLibrary = .templates
                let host = NSHostingView(
                    rootView: MacEditorView(
                        model: model, chrome: chrome, cache: PreviewImageCache(), back: {},
                        importFromFiles: {}, importFromPhotos: {}
                    ).frame(width: width, height: 800))
                host.frame = CGRect(x: 0, y: 0, width: width, height: 800)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
                window.contentView = host
                for _ in 0..<6 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
                // Presets are in one place: the left panel shuts the right one's list.
                #expect((chrome.presetLibrary == nil) == shows, "\(width) \(wants)")
            }
        }

        @Test("Holding \\ shows the original in the same place, letting go brings the edit back")
        func holdToSeeTheOriginal() async throws {
            let key = EditorToolbar.comparesKey
            let saved = UserDefaults.standard.object(forKey: key)
            defer { UserDefaults.standard.set(saved, forKey: key) }
            for sideBySide in [true, false] {
                UserDefaults.standard.set(sideBySide, forKey: key)
                let temp = try TempProject(shots: 1)
                defer { temp.cleanUp() }
                // Larger than its pane when zoomed in, or it would be centred again.
                let original = temp.store.originalURL(for: temp.project.shots[0])
                try FileManager.default.removeItem(at: original)
                try TempProject.writePNG(at: original, size: 2000)
                let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
                let host = NSHostingView(
                    rootView: MacEditorView(
                        model: model, chrome: EditorChrome(), cache: PreviewImageCache(), back: {},
                        importFromFiles: {}, importFromPhotos: {}
                    ).frame(width: 1440, height: 800))
                host.frame = CGRect(x: 0, y: 0, width: 1440, height: 800)
                let window = NSWindow(
                    contentRect: host.frame.offsetBy(dx: -9000, dy: -9000), styleMask: .borderless,
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                func settle() async throws {
                    for _ in 0..<8 {
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(25))
                    }
                }
                // Loaded once it is fitted. With the whole suite running that alone
                // has taken 40 s.
                for _ in 0..<600 where model.viewport.zoom == 1 { try await settle() }
                try #require(model.viewport.zoom < 1)
                #expect((model.beforeAfter.mode == .sideBySide) == sideBySide)
                model.viewport.setZoom(
                    2, anchor: CGPoint(x: 160, y: 190), viewSize: CGSize(width: 400, height: 500))
                try await settle()
                let viewport = model.viewport
                #expect(viewport.offset != .zero)

                func monitor(in view: NSView) -> EditorKeyMonitor.MonitorView? {
                    (view as? EditorKeyMonitor.MonitorView)
                        ?? view.subviews.lazy.compactMap { monitor(in: $0) }.first
                }
                func press(_ type: NSEvent.EventType, repeats: Bool = false) throws -> Bool {
                    let event = try #require(
                        NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, characters: "\\",
                            charactersIgnoringModifiers: "\\", isARepeat: repeats, keyCode: 42))
                    return try #require(monitor(in: host)).handle(event)
                }
                for lettingGo in [true, false] {
                    #expect(try press(.keyDown) && press(.keyDown, repeats: true))
                    try await settle()
                    #expect(model.beforeAfter.showsOriginalFullFrame)
                    // Never both at once: Hai khung goes off, and stays off.
                    #expect(model.beforeAfter.mode == .off)
                    #expect(!UserDefaults.standard.bool(forKey: key))
                    #expect(model.viewport == viewport, "\(sideBySide)")
                    if lettingGo {
                        #expect(try press(.keyUp))
                    } else {
                        // ⌘Tab: the release goes to the other app.
                        NotificationCenter.default.post(
                            name: NSWindow.didResignKeyNotification, object: window)
                    }
                    try await settle()
                    #expect(!model.beforeAfter.showsOriginalFullFrame)
                    #expect(model.beforeAfter.mode == .off)
                    #expect(model.viewport == viewport)
                }
                #expect(try !press(.keyUp), "only the release of a press it took")

                // Hai khung, chosen while the key is down, takes over.
                #expect(try press(.keyDown))
                try await settle()
                UserDefaults.standard.set(true, forKey: key)
                try await settle()
                #expect(model.beforeAfter.mode == .sideBySide)
                #expect(!model.beforeAfter.showsOriginalFullFrame)
                #expect(try press(.keyUp))
                // Fitted: the original fills the canvas, and so does the edit after it.
                model.viewport = CanvasViewport()
                try await settle()
                #expect(try press(.keyDown))
                try await settle()
                let held = model.viewport
                #expect(try press(.keyUp))
                try await settle()
                #expect(model.beforeAfter.mode == .off && model.viewport == held)
            }
        }

        @Test("The picture sits in the middle of the Navigator, whole")
        func navigatorFrame() {
            let box = CGSize(width: 240, height: 168)
            let wide = NavigatorView.frame(of: CGSize(width: 3000, height: 2000), in: box)
            #expect(abs(wide.width / wide.height - 1.5) < 1e-6 && abs(wide.midX - 120) < 1e-6)
            #expect(wide.minX >= 8 - 1e-6 && wide.minY >= 8 - 1e-6)
            let tall = NavigatorView.frame(of: CGSize(width: 2000, height: 3000), in: box)
            #expect(abs(tall.height - 152) < 1e-6 && abs(tall.midY - 84) < 1e-6)
            #expect(NavigatorView.frame(of: .zero, in: box) == .zero)
        }

        @Test("The line under the histogram says only what the file does")
        func exposureLine() {
            var shot = Shot(originalFileName: "a.ARW", originalRelativePath: "originals/a.ARW")
            #expect(HistogramView.exposure(of: shot).isEmpty)
            shot.capture.iso = 400
            shot.capture.shutterSpeedSeconds = 0.005
            #expect(HistogramView.exposure(of: shot) == ["ISO 400", "1/200 s"])
        }
    }
#endif
