import SwiftUI

/// The app's palette, type and metrics: neutral greys, in black with white text and
/// controls or the other way round (docs/ADR-0063, 0064). Layout and sizes come from `docs/design/SPEC.md`.
///
/// ## Why literal colours and not the semantic system ones
///
/// `Color.primary` / `.background` follow the user's appearance and vibrancy
/// settings: the editor would be a different grey on every Mac, and the surround
/// decides how a picture reads. So both sets are spelled out here, once, without a
/// tint of their own; ``AppAppearance`` says which one is on.
///
/// Colour is left for what it says something about: ``maskTint`` on the photo,
/// ``positive``, orange for a warning, ``star``, the histogram and the tracks that
/// stand for a hue.
///
/// Fonts are the opposite: the mockup names "Be Vietnam Pro" / "JetBrains Mono",
/// and `docs/design/SPEC.md` says explicitly *"do not bundle web fonts, use
/// system fonts with matching weight"*. So text is SF (`.system`) and every
/// number, file name and EXIF value is SF Mono (`.system(design: .monospaced)`).
public enum RPTheme {

    // MARK: - Surfaces

    /// The window/canvas background on both platforms.
    public static var canvas: Color { Surface.canvas.now }
    /// Toolbars, side panels, the phone tool sheet.
    public static var chrome: Color { Surface.chrome.now }
    /// The macOS filmstrip.
    public static var chromeDeep: Color { Surface.chromeDeep.now }
    /// The iPhone export sheet.
    public static var sheet: Color { Surface.sheet.now }
    /// The macOS export dialog and the banners.
    public static var dialog: Color { Surface.dialog.now }
    /// Behind a photo, neutral so nothing tints the picture. The Metal canvas and
    /// the "Trước" side share it: next to a darker surround the same photo looks
    /// lighter and more colourful. Mid grey in the light set, for the same reason.
    public static var imageBackground: Color { Surface.imageBackground.now }
    /// The same for Metal, which cannot take a `Color`.
    static func imageBackgroundPixel(_ scheme: ColorScheme, isGrey: Bool) -> SIMD4<Float> {
        let set = Surface.imageBackground
        let hex = scheme == .light ? set.light : isGrey ? set.grey : set.black
        let grey = Float(hex & 0xFF) / 255
        return SIMD4(grey, grey, grey, 1)
    }

    // MARK: - Accent

    /// Primary buttons, the active tab, a slider's fill, a value that is not 0.
    public static let accent = Color(dark: 0xFFFFFF, light: 0x161616)
    /// Text drawn *on* ``accent``.
    public static let onAccent = Color(dark: 0x0A0A0A, light: 0xFFFFFF)
    /// Where a brush has been, on the photo. Not white: that cannot be told from
    /// light skin or a white background.
    public static let maskTint = Color(hex: 0x7DE3C3)
    /// Something went wrong or needs a look.
    public static let warning = Color(dark: 0xFF9F0A, light: 0x9A4500)
    /// Done, picked.
    public static let positive = Color(dark: 0x5BD6A0, light: 0x0C6A40)
    /// The one of several that is on (`rpSelected(_:in:idle:)`): a plate lit from
    /// above, with an edge.
    static let selectedFill = LinearGradient(
        colors: [ink(0.18, 0.13), ink(0.10, 0.09)], startPoint: .top, endPoint: .bottom)
    static let selectedEdge = LinearGradient(
        colors: [ink(0.22, 0.22), ink(0.07, 0.14)], startPoint: .top, endPoint: .bottom)

    // MARK: - Text

    public static let textPrimary = Color(dark: 0xFFFFFF, light: 0x0A0A0A)
    /// Icon glyphs on the canvas overlay and the phone top bar.
    public static let textBright = Color(dark: 0xF2F2F2, light: 0x1A1A1A)
    /// A slider row's label.
    public static let textLabel = Color(dark: 0xE4E4E4, light: 0x242424)
    /// Mono captions on a thumbnail.
    public static let textMono = Color(dark: 0xD0D0D0, light: 0x363636)
    public static let textSecondary = Color(dark: 0xB0B0B0, light: 0x4C4C4C)
    /// An inactive group icon.
    public static var textMuted: Color { Surface.textMuted.now }
    /// Meta text, a zero slider value, a section caption.
    public static var textTertiary: Color { Surface.textTertiary.now }

    /// `#e8c46a` — stars.
    public static let star = Color(dark: 0xE8C46A, light: 0x946800)
    /// Under a slider's thumb, a dialog, a banner.
    static func shadow(_ onDark: Double, onLight: Double) -> Color {
        Color(dark: 0x000000, light: 0x000000, darkOpacity: onDark, lightOpacity: onLight)
    }
    /// The unfilled star.
    public static let starEmpty = ink(0.2, 0.25)

    // MARK: - Lines and fills

    /// White on black, black on white, that much of it.
    static func ink(_ dark: Double, _ light: Double) -> Color {
        Color(dark: 0xFFFFFF, light: 0x000000, darkOpacity: dark, lightOpacity: light)
    }

    /// The hairline under a toolbar / between panels.
    public static let hairline = ink(0.06, 0.10)
    /// The phone sheet's borders and neutral buttons.
    public static let hairlineStrong = ink(0.07, 0.13)
    /// The dialog border and the toolbar divider.
    public static let hairlineDialog = ink(0.09, 0.14)
    /// An unfilled slider track.
    public static let sliderTrack = ink(0.13, 0.20)
    /// Neutral chip / button fills.
    public static let fillNeutral = ink(0.07, 0.07)
    public static let fillNeutralSoft = ink(0.06, 0.055)
    public static let fillNeutralStrong = ink(0.08, 0.09)
    /// The footnote card and the progress card.
    public static let fillFaint = ink(0.04, 0.04)
    /// A translucent canvas-overlay pill.
    public static let overlayPill = Color(
        dark: 0x0A0A0A, light: 0xFAFAFA, darkOpacity: 0.72, lightOpacity: 0.80)
    /// The "Trước" badge.
    public static let overlayBadge = Color(
        dark: 0x0A0A0A, light: 0xFAFAFA, darkOpacity: 0.78, lightOpacity: 0.86)
    /// The border of an unselected overlay pill.
    public static let overlayPillBorder = ink(0.14, 0.16)
    /// The scrim behind the iPhone export sheet.
    public static let scrim = Color(
        dark: 0x000000, light: 0x000000, darkOpacity: 0.62, lightOpacity: 0.40)
    /// The scrim behind the macOS export dialog.
    public static let scrimMac = Color(
        dark: 0x000000, light: 0x000000, darkOpacity: 0.55, lightOpacity: 0.35)
    /// A thumbnail before its pixels arrive.
    public static var thumbnailPlaceholder: Color { Surface.thumbnailPlaceholder.now }
    /// The dimming applied to a locked (Phase 5) group.
    public static let lockedOpacity: Double = 0.38

    // MARK: - Type

    /// Every number, file name, EXIF value, percentage and "on-device · Metal".
    public static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    public static func text(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    // MARK: - Metrics

    public enum Metrics {
        // 1a — iPhone editor
        /// Height of the phone editor's top bar row (`8 + 30 + 10` in the
        /// mockup). Documented, not enforced with a `frame`: Dynamic Type has to
        /// be able to grow it.
        public static let phoneTopBarHeight: CGFloat = 48
        /// Height of the scrollable slider list in the bottom tool sheet.
        public static let phoneSheetSliderHeight: CGFloat = 250
        /// Corner radius of the attached tool sheet.
        public static let phoneSheetRadius: CGFloat = 16
        public static let phoneSliderThumb: CGFloat = 13

        // 1b — macOS editor
        public static let macToolbarHeight: CGFloat = 46
        /// Reserved for the real traffic lights the system draws.
        ///
        /// **0 today.** The mockup puts the lights inside the 46 pt row; on a
        /// real `NavigationStack` window they live in the transparent title-bar
        /// strip *above* it, because the only ways to bring the row up under
        /// them either delete the lights or lay the row out off-screen (see
        /// `EditorView`'s note). Kept named so the intent survives if a future
        /// window without a navigation stack can do it.
        public static let macTrafficLightInset: CGFloat = 0
        public static let macFilmstripHeight: CGFloat = 104
        public static let macFilmstripThumbnail = CGSize(width: 68, height: 76)
        public static let macPanelWidth: CGFloat = 300
        /// Navigator and presets (docs/ADR-0041).
        public static let macLeftPanelWidth: CGFloat = 240
        /// The strip at the window's left edge that shuts and opens that panel.
        public static let macPanelHandleWidth: CGFloat = 12
        // 64pt: the Turn 3 canvas's screen 3f specs a 64pt rail for the
        // 19-item far-right icon rail (docs/design/SPEC.md "Turn 3"), up from
        // screen 1b's 56pt 6-item rail.
        public static let macRailWidth: CGFloat = 64
        public static let macSliderThumb: CGFloat = 12
        public static let macSliderLabel: CGFloat = 104
        public static let macSliderValue: CGFloat = 42
        /// The 2 px gap between the "Trước" and "Sau" panes.
        public static let macCanvasGap: CGFloat = 2
        public static let macCanvasPadding: CGFloat = 16

        // 2c — macOS library
        public static let macLibrarySidebarWidth: CGFloat = 212
        public static let macLibraryInfoWidth: CGFloat = 268
        public static let macLibraryColumns = 5

        // 2d — macOS export dialog
        public static let macDialogWidth: CGFloat = 520

        /// Thumbnails are decoded at this long edge for every grid and strip.
        public static let thumbnailPixelSize = 256
    }
}

/// A colour that also differs between the black and the grey dark set.
private struct Surface {
    let black, grey, light: UInt32
    private let onBlack, onGrey: Color

    init(black: UInt32, grey: UInt32, light: UInt32) {
        (self.black, self.grey, self.light) = (black, grey, light)
        onBlack = Color(dark: black, light: light)
        onGrey = Color(dark: grey, light: light)
    }

    var now: Color { DarkSurfaces.shared.isGrey ? onGrey : onBlack }

    static let canvas = Surface(black: 0x0A0A0A, grey: 0x262626, light: 0xE4E4E4)
    static let chrome = Surface(black: 0x101010, grey: 0x2E2E2E, light: 0xF2F2F2)
    static let chromeDeep = Surface(black: 0x0C0C0C, grey: 0x242424, light: 0xEBEBEB)
    static let sheet = Surface(black: 0x121212, grey: 0x303030, light: 0xF4F4F4)
    static let dialog = Surface(black: 0x151515, grey: 0x343434, light: 0xFAFAFA)
    static let imageBackground = Surface(black: 0x0A0A0A, grey: 0x555555, light: 0xB4B4B4)
    static let textMuted = Surface(black: 0x9C9C9C, grey: 0xB0B0B0, light: 0x5C5C5C)
    static let textTertiary = Surface(black: 0x858585, grey: 0xA0A0A0, light: 0x606060)
    static let thumbnailPlaceholder = Surface(black: 0x1A1A1A, grey: 0x3A3A3A, light: 0xCCCCCC)
}

extension Color {
    /// `Color(hex: 0x7DE3C3)`, without a per-channel division at every call site.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity)
    }

    /// One colour in each set, picked where it is drawn.
    init(dark: UInt32, light: UInt32, darkOpacity: Double = 1, lightOpacity: Double = 1) {
        #if os(macOS)
            let (d, l) = (
                NSColor(Color(hex: dark, opacity: darkOpacity)),
                NSColor(Color(hex: light, opacity: lightOpacity))
            )
            self.init(
                nsColor: NSColor(name: nil) {
                    $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? l : d
                })
        #else
            let (d, l) = (
                UIColor(Color(hex: dark, opacity: darkOpacity)),
                UIColor(Color(hex: light, opacity: lightOpacity))
            )
            self.init(uiColor: UIColor { $0.userInterfaceStyle == .light ? l : d })
        #endif
    }
}

extension View {
    /// Round the picture that is picked. The second line keeps the first one visible on a
    /// photo of its own colour.
    func rpPicked(_ isOn: Bool, cornerRadius: CGFloat, width: CGFloat) -> some View {
        overlay {
            if isOn {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(RPTheme.accent, lineWidth: width)
                    .overlay {
                        RoundedRectangle(cornerRadius: max(0, cornerRadius - width))
                            .strokeBorder(RPTheme.onAccent, lineWidth: 1)
                            .padding(width)
                    }
            }
        }
    }

    /// The plate behind one of several choices: raised with an edge when it is on,
    /// ``RPTheme/selectedFill``, otherwise `idle`.
    func rpSelected(_ isOn: Bool, in shape: some InsettableShape, idle: Color = .clear)
        -> some View
    {
        background {
            if isOn {
                shape.fill(RPTheme.selectedFill)
                    .overlay(shape.strokeBorder(RPTheme.selectedEdge, lineWidth: 1))
            } else {
                shape.fill(idle)
            }
        }
    }
}
