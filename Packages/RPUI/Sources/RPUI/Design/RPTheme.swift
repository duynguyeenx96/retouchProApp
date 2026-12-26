import SwiftUI

/// The app's palette, type and metrics: neutral black, white text, white controls
/// (docs/ADR-0063). Layout and sizes come from `docs/design/SPEC.md`.
///
/// ## Why literal colours and not the semantic system ones
///
/// `Color.primary` / `.background` follow the user's appearance and vibrancy
/// settings: the editor would be a different grey on every Mac and white in Light
/// Mode, and the surround decides how a picture reads. So the colours are spelled
/// out here, once, without a tint of their own, and the root view pins
/// `.preferredColorScheme(.dark)`.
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
    public static let canvas = Color(hex: 0x0A0A0A)
    /// Toolbars, side panels, the phone tool sheet.
    public static let chrome = Color(hex: 0x101010)
    /// The macOS filmstrip.
    public static let chromeDeep = Color(hex: 0x0C0C0C)
    /// The iPhone export sheet.
    public static let sheet = Color(hex: 0x121212)
    /// The macOS export dialog and the banners.
    public static let dialog = Color(hex: 0x151515)
    /// Behind a photo, neutral so nothing tints the picture. The Metal canvas and
    /// the "Trước" side share it: next to a darker surround the same photo looks
    /// lighter and more colourful.
    public static let imageBackground = canvas
    static let imageBackgroundPixel = SIMD4<Float>(10 / 255, 10 / 255, 10 / 255, 1)

    // MARK: - Accent

    /// Primary buttons, the active tab, a slider's fill, a value that is not 0.
    public static let accent = Color.white
    /// Text drawn *on* ``accent``.
    public static let onAccent = Color(hex: 0x0A0A0A)
    /// Where a brush has been, on the photo. Not white: that cannot be told from
    /// light skin or a white background.
    public static let maskTint = Color(hex: 0x7DE3C3)
    /// Done, picked.
    public static let positive = Color(hex: 0x5BD6A0)
    /// The one of several that is on (`rpSelected(_:in:idle:)`): a plate lit from
    /// above, with an edge.
    static let selectedFill = LinearGradient(
        colors: [.white.opacity(0.18), .white.opacity(0.10)], startPoint: .top, endPoint: .bottom)
    static let selectedEdge = LinearGradient(
        colors: [.white.opacity(0.22), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom)

    // MARK: - Text

    public static let textPrimary = Color.white
    /// Icon glyphs on the canvas overlay and the phone top bar.
    public static let textBright = Color(hex: 0xF2F2F2)
    /// A slider row's label.
    public static let textLabel = Color(hex: 0xE4E4E4)
    /// Mono captions on a thumbnail.
    public static let textMono = Color(hex: 0xD0D0D0)
    public static let textSecondary = Color(hex: 0xB0B0B0)
    /// An inactive group icon.
    public static let textMuted = Color(hex: 0x9C9C9C)
    /// Meta text, a zero slider value, a section caption.
    public static let textTertiary = Color(hex: 0x858585)

    /// `#e8c46a` — stars.
    public static let star = Color(hex: 0xE8C46A)
    /// The unfilled star.
    public static let starEmpty = Color.white.opacity(0.2)

    // MARK: - Lines and fills

    /// `rgba(255,255,255,.06)` — the hairline under a toolbar / between panels.
    public static let hairline = Color.white.opacity(0.06)
    /// `rgba(255,255,255,.07)` — the phone sheet's borders and neutral buttons.
    public static let hairlineStrong = Color.white.opacity(0.07)
    /// `rgba(255,255,255,.09)` — the dialog border and the toolbar divider.
    public static let hairlineDialog = Color.white.opacity(0.09)
    /// `rgba(255,255,255,.13)` — an unfilled slider track.
    public static let sliderTrack = Color.white.opacity(0.13)
    /// `rgba(255,255,255,.06/.07/.08)` — neutral chip / button fills.
    public static let fillNeutral = Color.white.opacity(0.07)
    public static let fillNeutralSoft = Color.white.opacity(0.06)
    public static let fillNeutralStrong = Color.white.opacity(0.08)
    /// `rgba(255,255,255,.04)` — the footnote card and the progress card.
    public static let fillFaint = Color.white.opacity(0.04)
    /// A translucent canvas-overlay pill.
    public static let overlayPill = Color(hex: 0x0A0A0A, opacity: 0.72)
    /// The "Trước" badge.
    public static let overlayBadge = Color(hex: 0x0A0A0A, opacity: 0.78)
    /// `rgba(255,255,255,.14)` — the border of an unselected overlay pill.
    public static let overlayPillBorder = Color.white.opacity(0.14)
    /// The scrim behind the iPhone export sheet.
    public static let scrim = Color(hex: 0x000000, opacity: 0.62)
    /// The scrim behind the macOS export dialog.
    public static let scrimMac = Color(hex: 0x000000, opacity: 0.55)
    /// A thumbnail before its pixels arrive.
    public static let thumbnailPlaceholder = Color(hex: 0x1A1A1A)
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
}

extension View {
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
