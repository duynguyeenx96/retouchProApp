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
