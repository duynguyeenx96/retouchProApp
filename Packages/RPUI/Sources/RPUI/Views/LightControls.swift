import RPCore
import SwiftUI

/// White balance in one click, over "Nhiệt độ" and "Sắc độ", which it writes
/// (docs/ADR-0029).
///
/// These buttons and those of ``ColorMatchControls`` act on the batch selection
/// and say how many photos that is, like "Dán · N".
struct WhiteBalanceButtons: View {
    @Bindable var model: EditorModel
    var chrome: EditorChrome?

    var body: some View {
        let hasTargets = !model.lightTargetIDs.isEmpty
        HStack(spacing: 6) {
            button("Tự động" + count(model.lightTargetIDs), enabled: hasTargets) {
                await model.autoWhiteBalance()
            }
            .help("Tự tìm vùng trắng, xám trong từng ảnh đang chọn để cân màu")
            button("As Shot" + count(model.lightTargetIDs), enabled: hasTargets) {
                await model.resetWhiteBalance()
            }
            .help("Trả nhiệt độ và sắc độ về màu máy ảnh đã ghi")
            #if os(macOS)
                if let chrome {
                    RPIconButton(
                        systemImage: "eyedropper", accessibilityTitle: "Chấm điểm trắng",
                        size: 26, fontSize: 13, isActive: chrome.macTool == .whitePicker,
                        tint: RPTheme.textMuted
                    ) {
                        chrome.macTool = chrome.macTool == .whitePicker ? .pan : .whitePicker
                    }
                    .help("Chấm điểm trắng: click vào chỗ đáng lẽ phải trắng hoặc xám trong ảnh")
                    .disabled(!hasTargets)
                }
            #endif
        }
    }

    private func count(_ ids: [ShotID]) -> String { ids.count > 1 ? " · \(ids.count)" : "" }

    private func button(
        _ title: String, enabled: Bool, _ action: @escaping @MainActor () async -> Void
    ) -> some View { lightButton(model, title, enabled: enabled, action) }
}

/// "Khớp màu" with a reference photo (docs/ADR-0029).
struct ColorMatchControls: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(model.colorReference?.originalFileName ?? "Chưa chọn ảnh mẫu")
                    .font(RPTheme.mono(11))
                    .foregroundStyle(
                        model.colorReference == nil ? RPTheme.textTertiary : RPTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                button(
                    "Lấy ảnh này làm mẫu",
                    enabled: model.activeShot != nil
                        && model.activeShot?.id != model.colorReferenceID
                ) {
                    if let id = model.activeShot?.id { model.useAsColorReference(id) }
                }
            }
            HStack(spacing: 6) {
                ForEach(ColorAnchor.allCases, id: \.self) { anchor in
                    let isOn = model.colorAnchor == anchor
                    Button {
                        model.colorAnchor = anchor
                    } label: {
                        Text(anchor.title)
                            .font(RPTheme.text(11.5, weight: .medium))
                            .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(isOn ? RPTheme.accentRail : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(anchor.explanation)
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                }
                Spacer(minLength: 4)
                button(
                    "Khớp màu" + count(model.colorMatchTargetIDs),
                    enabled: model.colorReference != nil && !model.colorMatchTargetIDs.isEmpty
                ) {
                    await model.matchColorToReference()
                }
            }
            Text(model.colorAnchor.explanation)
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func count(_ ids: [ShotID]) -> String { ids.count > 1 ? " · \(ids.count)" : "" }

    private func button(
        _ title: String, enabled: Bool, _ action: @escaping @MainActor () async -> Void
    ) -> some View { lightButton(model, title, enabled: enabled, action) }
}

/// How the last of either went. Over the headings, so that folding one away
/// does not hide a run that is still going.
struct LightStatus: View {
    @Bindable var model: EditorModel

    var body: some View {
        if let progress = model.lightProgress {
            HStack {
                Text("Đang đo \(progress.done)/\(progress.total) ảnh")
                    .font(RPTheme.text(11))
                    .foregroundStyle(RPTheme.textSecondary)
                Spacer()
                RPSecondaryButton(
                    title: "Dừng", horizontalPadding: 10, verticalPadding: 4, fontSize: 11.5,
                    isEnabled: !progress.isStopping
                ) { model.stopLightBatch() }
            }
        } else if let message = model.lightMessage {
            Text(message)
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
private func lightButton(
    _ model: EditorModel, _ title: String, enabled: Bool,
    _ action: @escaping @MainActor () async -> Void
) -> some View {
    RPSecondaryButton(
        title: title, horizontalPadding: 10, verticalPadding: 5, fontSize: 11.5,
        isEnabled: enabled && !model.isLightBusy
    ) { Task { await action() } }
}
