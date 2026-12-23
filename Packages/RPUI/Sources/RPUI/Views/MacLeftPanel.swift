#if os(macOS)
    import RPCore
    import SwiftUI

    /// The Mac editor's left panel, in Lightroom's order: the Navigator, the
    /// presets, and copy / paste settings at the bottom (docs/ADR-0041).
    struct MacLeftPanel: View {
        @Bindable var model: EditorModel
        @Bindable var library: PresetLibraryModel
        let mirror: CanvasMirror
        let cache: PreviewImageCache

        @State private var hovered: Preset?

        var body: some View {
            VStack(spacing: 0) {
                NavigatorView(model: model, mirror: mirror, cache: cache, hovered: hovered)
                hairline
                PresetLibraryView(
                    model: model, library: library, dismiss: nil, onHover: { hovered = $0 }
                )
                .frame(maxHeight: .infinity)
                hairline
                HStack(spacing: 6) { SettingsClipboardButtons(model: model, fillsWidth: true) }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .background(RPTheme.chrome)
            .overlay(alignment: .trailing) { Rectangle().fill(RPTheme.hairline).frame(width: 1) }
        }

        private var hairline: some View {
            Rectangle().fill(RPTheme.hairline).frame(height: 1)
        }
    }

    /// The strip at the window's edge with a small arrow, as in Lightroom.
    struct PanelHandle: View {
        let isOpen: Bool
        let toggle: () -> Void
        @State private var isInside = false

        var body: some View {
            Button(action: toggle) {
                Image(systemName: isOpen ? "chevron.left" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isInside ? RPTheme.textPrimary : RPTheme.textTertiary)
                    .frame(width: RPTheme.Metrics.macPanelHandleWidth)
                    .frame(maxHeight: .infinity)
                    .background(isInside ? RPTheme.fillNeutral : RPTheme.chromeDeep)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isInside = $0 }
            .help(isOpen ? "Đóng Navigator và preset (phím Tab ẩn cả hai bên)" : "Mở Navigator và preset")
            .accessibilityLabel(isOpen ? "Đóng khung trái" : "Mở khung trái")
        }
    }
#endif
