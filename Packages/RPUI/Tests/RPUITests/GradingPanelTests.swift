#if os(macOS)
    import AppKit
    import Foundation
    import RPCore
    import RPEngine
    import SwiftUI
    import Testing

    @testable import RPUI

    @MainActor
    @Suite("Grading panel")
    struct GradingPanelTests {
        private let plot = CGRect(x: 7, y: 7, width: 255, height: 255)

        @Test("Press on the line adds a point, press on a point takes it, dragging out removes it")
        func curveEditing() {
            let press = CGPoint(x: plot.minX + 100, y: plot.maxY - 100)
            let (index, before) = ToneCurveEditor.grab(.identity, at: press, in: plot)
            #expect(before.points.count == 3 && index == 1)
            let up = ToneCurveEditor.dragged(
                before, index, to: CGPoint(x: press.x, y: press.y - 40), in: plot)
            #expect(up.points[1] == .init(100, 140))
            let again = ToneCurveEditor.grab(
                up, at: CGPoint(x: press.x + 5, y: press.y - 44), in: plot)
            #expect(again.index == 1 && again.before == up)
            let out = ToneCurveEditor.dragged(up, 1, to: CGPoint(x: 90, y: -60), in: plot)
            #expect(out.isIdentity)
            // The ends have no outside: they stop at the border.
            let end = ToneCurveEditor.dragged(up, 0, to: CGPoint(x: -90, y: 400), in: plot)
            #expect(end.points[0] == .init(0, 0) && end.points.count == 3)
        }

        @Test("A finger away from the line is not the curve's")
        func onlyNearTheLine() {
            let middle = CGPoint(x: plot.midX, y: plot.midY)
            #expect(ToneCurveEditor.isNear(.identity, middle, in: plot))
            #expect(
                ToneCurveEditor.isNear(
                    .identity, CGPoint(x: middle.x + 15, y: middle.y + 15), in: plot))
            #expect(
                !ToneCurveEditor.isNear(
                    .identity, CGPoint(x: middle.x + 40, y: middle.y + 40), in: plot))
        }

        @Test("A curve counts as an edit of the panel, is saved, undone and reset with it")
        func curveIsPartOfThePanel() async throws {
            let temp = try TempProject()
            defer { temp.cleanUp() }
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            let section = try #require(SliderPanelLayout.section(forKey: EditState.SectionKey.color))
            let curve = ToneCurve([.init(0, 20), .init(255, 235)])
            model.setToneCurve(curve, .rgb)
            await model.commitEditState()
            #expect(section.activeParameterCount(in: model.activeEditState) == 1)
            let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            #expect(reopened.toneCurve(.rgb) == curve)
            model.resetSection(section)
            #expect(model.toneCurve(.rgb).isIdentity)
            #expect(section.isNeutral(in: model.activeEditState))
        }

        @Test("The Gốc preset fades a hand-drawn curve out and leaves nothing behind")
        func originalClearsTheCurve() async throws {
            var state = EditState()
            state[section: EditState.SectionKey.color].setToneCurve(
                ToneCurve([.init(0, 20), .init(255, 235)]), .blue)
            state.setSlider("gradeShadowHue", in: EditState.SectionKey.color, to: 200)
            state.setSlider("exposure", in: EditState.SectionKey.color, to: 10)
            let cleared = state.applying(
                Preset(name: "Gốc", sections: [:]),
                replacingSections: [EditState.SectionKey.color])
            #expect(
                cleared[section: EditState.SectionKey.color] == EditSection(values: ["exposure": 10]))
        }

        @Test("Every heading draws")
        func draws() async throws {
            let temp = try TempProject()
            defer { temp.cleanUp() }
            let model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            let color = EditState.SectionKey.color
            model.setToneCurve(
                ToneCurve([.init(0, 26), .init(61, 63), .init(188, 200), .init(255, 239)]), .rgb)
            model.setSlider("hslHueGreen", in: color, to: 40)
            model.setSlider("gradeShadowHue", in: color, to: 200)
            model.setSlider("gradeShadowSat", in: color, to: 30)
            let section = try #require(SliderPanelLayout.section(forKey: color))
            let key = "colorPanel.openGroups"
            let saved = UserDefaults.standard.string(forKey: key)
            defer { UserDefaults.standard.set(saved, forKey: key) }
            for group in ColorPanelGroup.allCases {
                UserDefaults.standard.set(group.rawValue, forKey: key)
                let size = CGSize(width: 300, height: 760)
                let host = NSHostingView(
                    rootView: GroupSliderList(model: model, section: section)
                        .padding(16)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .background(RPTheme.chrome))
                host.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
                window.contentView = host
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(png.count > 5_000)
                if let folder = ProcessInfo.processInfo.environment["RP_SNAPSHOT_DIR"] {
                    try png.write(
                        to: URL(fileURLWithPath: folder)
                            .appendingPathComponent("panel-\(group.rawValue).png"))
                }
            }
        }
    }
#endif
