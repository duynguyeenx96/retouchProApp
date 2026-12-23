import RPCore
import RPEngine
import SwiftUI

/// "Cọ da" (docs/ADR-0040): pick what the brush does, then paint where it
/// should. Works like dodge & burn: every pass adds to the one before, and
/// nothing outside the strokes changes.
struct SkinPaintControls: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb

    var body: some View {
        let canPaint = model.live?.canPaintSkin ?? false
        VStack(alignment: .leading, spacing: 8) {
            RPSectionLabel(title: "Cọ da")
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach([ManualMaskStroke.Target.smooth, .redness, .evenTone], id: \.self) {
                        brushButton($0)
                    }
                }
                HStack(spacing: 6) {
                    ForEach([ManualMaskStroke.Target.fuzz, .lighten, .darken], id: \.self) {
                        brushButton($0)
                    }
                }
            }
            .disabled(!canPaint)
            .opacity(canPaint ? 1 : 0.45)

            if let target = chrome.skinPaint {
                caption(
                    "\(target.paintHelp) Tô tới đâu thì xử lý tới đó, tô lại chỗ cũ thì mạnh thêm.")
                RPSliderRow(
                    label: "Cỡ cọ · \(chrome.skinPaintSettings.radiusText)",
                    direction: "Phím [ và ] cũng đổi cỡ cọ",
                    value: chrome.skinPaintSettings.size, thumbSize: thumbSize,
                    onChange: { chrome.skinPaintSettings.size = $0 })
                RPSliderRow(
                    label: "Lực mỗi lượt",
                    direction: "Mỗi lượt cọ thêm vào bao nhiêu phần trăm",
                    value: chrome.skinPaintSettings.flow,
                    range: EditorChrome.skinPaintFlow, thumbSize: thumbSize,
                    onChange: { chrome.skinPaintSettings.flow = $0 })
                RPToggleRow(
                    label: "Tẩy bớt",
                    detail: "Cọ bớt đi phần \(target.paintTitle) đã tô thay vì thêm vào.",
                    isOn: chrome.skinPaintSettings.isErasing,
                    onChange: { chrome.skinPaintSettings.mode = $0 ? .subtract : .add })
                RPToggleRow(
                    label: "Hiện chỗ đã tô",
                    detail: "Phủ đỏ lên chỗ đã tô bằng cọ này, càng đậm là càng nhiều lượt.",
                    isOn: chrome.showsSkinPaint, onChange: { chrome.showsSkinPaint = $0 })
                if model.hasStrokes(of: target) {
                    RPSecondaryButton(
                        title: "Xoá hết \(target.paintTitle)", horizontalPadding: 10,
                        verticalPadding: 5, fontSize: 11.5
                    ) { model.removeStrokes(painting: target) }
                }
            } else if canPaint {
                caption("Chọn một loại rồi tô lên ảnh. Tô tới đâu thì xử lý tới đó.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A second click puts the brush away. The dot marks a brush that has
    /// strokes on this photo.
    private func brushButton(_ target: ManualMaskStroke.Target) -> some View {
        let isOn = chrome.skinPaint == target
        return Button {
            chrome.skinPaint = isOn ? nil : target
        } label: {
            HStack(spacing: 5) {
                Text(target.paintTitle).lineLimit(1).minimumScaleFactor(0.85)
                if model.hasStrokes(of: target) {
                    Circle().fill(RPTheme.accent).frame(width: 4, height: 4)
                }
            }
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
        .help(target.paintHelp)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

extension ManualMaskStroke.Target {
    var paintTitle: String {
        switch self {
        case .smooth: "Mịn da"
        case .redness: "Khử đỏ"
        case .evenTone: "Đều màu"
        case .lighten: "Sáng lên"
        case .darken: "Tối đi"
        case .fuzz: "Lông tơ"
        case .limit, .skin: ""
        }
    }

    var paintHelp: String {
        switch self {
        case .smooth: "Làm phẳng chỗ da loang lổ, gồ ghề mà vẫn giữ lỗ chân lông."
        case .redness: "Đưa chỗ da đỏ về màu của vùng da lành ở quanh đó."
        case .evenTone: "Kéo màu và độ sáng của da về giống vùng da ở quanh đó."
        case .lighten: "Làm sáng chỗ được tô, giống dodge."
        case .darken: "Làm tối chỗ được tô, giống burn."
        case .fuzz: "Xoá lông tơ trên da mà vẫn giữ lỗ chân lông. Sợi tóc to thì dùng Tẩy vết."
        case .limit, .skin: ""
        }
    }
}
