import RPCore
import RPEngine
import SwiftUI

/// Under the sliders of "Trang điểm": see what the app took for makeup
/// (docs/ADR-0059).
struct MakeupAreaRow: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome

    var body: some View {
        RPToggleRow(
            label: "Hiện vùng trang điểm",
            detail: "Phủ xanh lên chỗ máy nhận ra là son, má hồng và trang điểm mắt, không ảnh hưởng ảnh xuất ra.",
            isOn: chrome.tintsMakeup, isEnabled: model.detectedFaceCount > 0,
            onChange: { chrome.showsMakeupArea = $0 })
    }
}

/// The top of every panel that works on skin (docs/ADR-0039): see the area the
/// app took for skin, and paint in what it missed or out what it got wrong.
struct SkinRegionControls: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb

    var body: some View {
        let canPaint = model.live?.canPaintSkin ?? false
        VStack(alignment: .leading, spacing: 8) {
            RPSectionLabel(title: "Vùng da")
            HStack(spacing: 6) {
                brushButton("Thêm vùng da", mode: .add)
                    .help("Tô vào chỗ là da mà máy không nhận ra")
                brushButton("Bớt vùng da", mode: .subtract)
                    .help("Tô vào chỗ không phải da mà máy nhận nhầm")
            }
            .disabled(!canPaint)
            .opacity(canPaint ? 1 : 0.45)

            if chrome.skinBrush != nil {
                RPSliderRow(
                    label: "Cỡ cọ · \(chrome.skinBrushSettings.radiusText)",
                    direction: "Phím [ và ] cũng đổi cỡ cọ",
                    value: chrome.skinBrushSettings.size, thumbSize: thumbSize,
                    onChange: { chrome.skinBrushSettings.size = $0 })
            }
            RPToggleRow(
                label: "Hiện vùng da",
                detail: "Phủ đỏ lên chỗ các thanh trượt sẽ tác động, không ảnh hưởng ảnh xuất ra.",
                isOn: chrome.tintsSkin, isEnabled: canPaint && chrome.skinBrush == nil,
                onChange: { chrome.showsSkinArea = $0 })
            if model.hasStrokes(of: .limit) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "Ảnh này đang có Cọ mask, nên các thanh trượt chỉ tác động trong chỗ cọ "
                            + "đó đã tô. Phần da ở ngoài hiện đỏ nhạt."
                    )
                    .font(RPTheme.text(11))
                    .foregroundStyle(RPTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    RPSecondaryButton(
                        title: "Bỏ Cọ mask", horizontalPadding: 10, verticalPadding: 5,
                        fontSize: 11.5
                    ) { model.clearBrushStrokes() }
                    .help("Xoá các nét Cọ mask của ảnh này để thanh trượt tác động trên cả vùng da")
                }
            }
            if model.hasSkinStrokes {
                RPSecondaryButton(
                    title: "Về vùng tự nhận", horizontalPadding: 10, verticalPadding: 5,
                    fontSize: 11.5
                ) { model.resetSkinArea() }
                .help("Bỏ hết phần đã tô, trở lại vùng da máy tự nhận")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A second click puts the brush away.
    private func brushButton(_ title: String, mode: BrushMode) -> some View {
        let isOn = chrome.skinBrush == mode
        return Button {
            chrome.skinBrush = isOn ? nil : mode
        } label: {
            Text(title)
                .font(RPTheme.text(11.5, weight: .medium))
                .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(
                    isOn ? RPTheme.accentSoft : RPTheme.fillNeutral,
                    in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}
