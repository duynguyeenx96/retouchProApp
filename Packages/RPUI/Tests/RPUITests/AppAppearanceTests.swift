import SwiftUI
import Testing

@testable import RPUI

/// The three sets of colours (docs/ADR-0064). Serialized, and the only suite that
/// switches ``DarkSurfaces``, which is shared.
@Suite("Appearance", .serialized)
@MainActor
struct AppAppearanceTests {
    private static let sets: [(scheme: ColorScheme, isGrey: Bool)] = [
        (.dark, false), (.dark, true), (.light, false),
    ]

    private func resolve(_ color: Color, _ scheme: ColorScheme) -> Color.Resolved {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return color.resolve(in: environment)
    }

    private func luminance(_ c: Color.Resolved) -> Double {
        0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
    }

    @Test("Text can be read on every surface of every set")
    func contrast() {
        let was = DarkSurfaces.shared.isGrey
        defer { DarkSurfaces.shared.isGrey = was }
        for (scheme, isGrey) in Self.sets {
            DarkSurfaces.shared.isGrey = isGrey
            let texts = [
                RPTheme.textPrimary, RPTheme.textBright, RPTheme.textLabel, RPTheme.textMono,
                RPTheme.textSecondary, RPTheme.textMuted, RPTheme.textTertiary, RPTheme.accent,
                RPTheme.warning, RPTheme.positive,
            ]
            let surfaces = [
                RPTheme.canvas, RPTheme.chrome, RPTheme.chromeDeep, RPTheme.sheet, RPTheme.dialog,
            ]
            for (s, surface) in surfaces.enumerated() {
                for (t, text) in texts.enumerated() {
                    let a = luminance(resolve(text, scheme))
                    let b = luminance(resolve(surface, scheme))
                    let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                    #expect(ratio >= 4.5, "\(scheme) grey \(isGrey): text \(t) on \(s) is \(ratio)")
                }
            }
        }
    }

    @Test("The Metal canvas goes round the photo in the same grey as the views")
    func surround() {
        let was = DarkSurfaces.shared.isGrey
        defer { DarkSurfaces.shared.isGrey = was }
        for (scheme, isGrey) in Self.sets {
            DarkSurfaces.shared.isGrey = isGrey
            let view = resolve(RPTheme.imageBackground, scheme)
            let pixel = RPTheme.imageBackgroundPixel(scheme, isGrey: isGrey)
            #expect(abs(view.red - pixel.x) < 0.003 && view.red == view.green)
            #expect(pixel.x == pixel.y && pixel.y == pixel.z && pixel.w == 1)
        }
    }

    #if os(macOS)
        @Test("Choosing one in the settings changes the app, and back")
        func switching() async throws {
            let defaults = UserDefaults.standard
            let saved = defaults.object(forKey: AppAppearance.key)
            let was = NSApplication.shared.appearance
            let wasGrey = DarkSurfaces.shared.isGrey
            defer {
                defaults.set(saved, forKey: AppAppearance.key)
                NSApplication.shared.appearance = was
                DarkSurfaces.shared.isGrey = wasGrey
            }
            defaults.set(AppAppearance.dark.rawValue, forKey: AppAppearance.key)
            let host = NSHostingView(rootView: Text("x").followsAppAppearance())
            let window = NSWindow(
                contentRect: CGRect(x: -9000, y: -9000, width: 80, height: 40),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            for choice in [AppAppearance.dark, .light, .grey, .system, .dark] {
                defaults.set(choice.rawValue, forKey: AppAppearance.key)
                let wanted = choice.native?.name
                for _ in 0..<60
                where NSApplication.shared.appearance?.name != wanted
                    || DarkSurfaces.shared.isGrey != (choice == .grey)
                {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(NSApplication.shared.appearance?.name == wanted)
                #expect(DarkSurfaces.shared.isGrey == (choice == .grey))
            }
            window.contentView = nil
        }
    #endif
}
