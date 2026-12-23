import RPCore
import SwiftUI

/// The preset lying on top of the photo's own colour, in the "Màu" panel: its
/// name, its strength, and a way to take it off (docs/ADR-0030).
///
/// Without it the sliders below would read 0 on a photo that visibly has a
/// look, with nothing saying where the colour comes from.
struct LookLayerRow: View {
    @Bindable var model: EditorModel
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb

    var body: some View {
        if model.activeEditState.hasLook {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    RPSectionLabel(title: "Preset")
                    Text(model.activeEditState.lookName ?? "Không tên")
                        .font(RPTheme.text(12, weight: .medium))
                        .foregroundStyle(RPTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    RPSecondaryButton(
                        title: "Bỏ preset", horizontalPadding: 9, verticalPadding: 4, fontSize: 11.5
                    ) {
                        Task { await model.removeLook() }
                    }
                    .help("Bỏ lớp màu của preset, giữ nguyên các thanh trượt bên dưới")
                }
                RPSliderRow(
                    label: "Cường độ preset",
                    direction: "Lớp màu của preset nằm trên phần chỉnh riêng của ảnh",
                    value: model.activeEditState.lookAmount,
                    thumbSize: thumbSize,
                    onChange: { model.setLookAmount($0) },
                    onCommit: { Task { await model.commitEditState() } })
            }
        }
    }
}
