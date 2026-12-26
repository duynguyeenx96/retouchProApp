import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// "Giao diện" in the settings: the app's own choice, not the system's
/// (docs/ADR-0064). Black until the user says otherwise.
public enum AppAppearance: String, CaseIterable, Sendable {
    case dark
    /// Lightroom's kind of dark: mid grey round the photo, dark grey panels.
    case grey
    case light, system

    static let key = "appearance"

    var title: String {
        switch self {
        case .dark: "Đen"
        case .grey: "Xám"
        case .light: "Sáng"
        case .system: "Theo máy"
        }
    }

    /// `nil` leaves it to the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .dark, .grey: .dark
        case .light: .light
        case .system: nil
        }
    }

    #if os(macOS)
        var native: NSAppearance? {
            switch self {
            case .dark, .grey: NSAppearance(named: .darkAqua)
            case .light: NSAppearance(named: .aqua)
            case .system: nil
            }
        }
    #endif
}

/// Whether the dark set is the grey one. Black and grey are both dark to the system, so
/// the views have to be told by something of the app's own: reading ``isGrey`` in a body,
/// which every ``RPTheme`` surface does, redraws it when this changes.
///
/// Written on the main thread only.
@Observable
final class DarkSurfaces: @unchecked Sendable {
    static let shared = DarkSurfaces()

    var isGrey =
        UserDefaults.standard.string(forKey: AppAppearance.key) == AppAppearance.grey.rawValue
}

private struct FollowsAppAppearance: ViewModifier {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark

    @ViewBuilder func body(content: Content) -> some View {
        let content = content.onChange(of: appearance, initial: true) { _, new in
            if DarkSurfaces.shared.isGrey != (new == .grey) {
                DarkSurfaces.shared.isGrey = new == .grey
            }
        }
        #if os(macOS)
            // On the app, so that every window, menu and dialog follows, and so that
            // "Theo máy" lets go again: a scheme once preferred on a window can stick.
            content.onChange(of: appearance, initial: true) { _, new in
                NSApplication.shared.appearance = new.native
            }
        #else
            content.preferredColorScheme(appearance.colorScheme)
        #endif
    }
}

extension View {
    /// For the root of a window and, on iOS, of a sheet.
    func followsAppAppearance() -> some View { modifier(FollowsAppAppearance()) }

    /// For what is drawn on a dark plate of its own whatever the interface wears:
    /// captions over a photo, the histogram.
    func onDarkPlate() -> some View { environment(\.colorScheme, .dark) }
}
