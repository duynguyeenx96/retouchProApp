import RPCore
import RPEngine
import SwiftUI

/// The "Mụn" panel (docs/ADR-0034): find, then choose how much to heal.
struct BlemishControls: View {
    @Bindable var model: EditorModel
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb

    var body: some View {
        let targets = model.blemishTargetIDs
        let auto = model.autoBlemishes
        VStack(alignment: .leading, spacing: 8) {
            RPSecondaryButton(
                title: (auto == nil ? "Tìm mụn" : "Tìm lại")
                    + (targets.count > 1 ? " · \(targets.count)" : ""),
                horizontalPadding: 10, verticalPadding: 5, fontSize: 11.5,
                isEnabled: !targets.isEmpty && !model.isPastingSettings
            ) { Task { await model.findBlemishes() } }
            .help("Tìm mụn, vết thâm và nốt ruồi trên vùng da của các ảnh đang chọn")

            if let progress = model.blemishProgress {
                HStack {
                    note("Đang tìm \(progress.done)/\(progress.total) ảnh")
                    Spacer()
                    RPSecondaryButton(
                        title: "Dừng", horizontalPadding: 10, verticalPadding: 4, fontSize: 11.5,
                        isEnabled: !progress.isStopping
                    ) { model.stopBlemishSearch() }
                }
            } else if let message = model.blemishMessage {
                note(message)
            }

            if let auto {
                RPSliderRow(
                    label: "Mụn", direction: "Càng kéo cao thì càng xoá cả những nốt mờ",
                    value: auto.amount, thumbSize: thumbSize,
                    onChange: { model.setBlemishAmount($0) },
                    onCommit: { Task { await model.commitEditState() } })
                RPToggleRow(
                    label: "Xoá cả nốt ruồi",
                    detail: "Bình thường thì nốt ruồi được giữ lại.",
                    isOn: auto.healsMoles, isEnabled: true,
                    onChange: { isOn in Task { await model.setHealsMoles(isOn) } })
                RPToggleRow(
                    label: "Hiện chỗ đã xoá",
                    detail: "Khoanh đỏ từng nốt trên ảnh, không ảnh hưởng ảnh xuất ra.",
                    isOn: model.showsBlemishMarks, isEnabled: true,
                    onChange: { model.showsBlemishMarks = $0 })
                note(
                    auto.spots.isEmpty
                        ? "Chưa xoá nốt nào trong \(auto.marks.count) nốt tìm được."
                        : "Đã xoá \(auto.spots.count) trong \(auto.marks.count) nốt tìm được.")
                #if os(macOS)
                    note("Muốn giữ lại nốt nào thì chọn Tẩy vết rồi click vào nốt đó.")
                #endif
            } else {
                note("Mụn, vết thâm và nốt ruồi chỉ được tìm trên vùng da ở trên.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
