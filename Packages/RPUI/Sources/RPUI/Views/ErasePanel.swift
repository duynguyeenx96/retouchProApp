import RPCore
import RPEngine
import SwiftUI

/// "Xoá vật thể", in the panel slot (docs/ADR-0066): draw round something, see in red what
/// was taken to be it, delete it.
struct ErasePanel: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    var isCompact = false

    private var live: LivePreviewController? { model.live }
    private var hasPick: Bool { live?.pickedArea != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(RPTheme.hairline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.activeShot == nil {
                        note("Chọn một ảnh để xoá vật thể.")
                    } else if live == nil || live?.failureMessage != nil {
                        note("Không có preview GPU nên chưa xoá vật thể được.")
                    } else {
                        tools
                        if !model.erasedObjects.isEmpty { erased }
                    }
                }
                .padding(16)
            }
            if !isCompact {
                Divider().overlay(RPTheme.hairline)
                RPPrimaryButton(title: "Xong", fillsWidth: true) { chrome.macTool = .pan }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        // Looked for while the hand is still on its way to the photo.
        .task(id: live?.shotMasksReady) {
            if live?.shotMasksReady == true { await live?.findThings() }
        }
    }

    @ViewBuilder
    private var tools: some View {
        HStack(spacing: 6) {
            lasso(.things, "Vật thể")
            lasso(.area, "Cả vùng")
            lasso(.less, "Bớt ra").disabled(!hasPick).opacity(hasPick ? 1 : 0.4)
        }
        note(help)
        HStack(spacing: 8) {
            RPPrimaryButton(
                title: "Xoá", verticalPadding: 8, fillsWidth: true,
                isEnabled: hasPick && model.canErase && live?.isErasing != true
            ) { Task { await model.erasePicked() } }
            .help("Xoá phần đang tô đỏ, phím ⌫")
            RPSecondaryButton(
                title: "Bỏ chọn", verticalPadding: 8, fillsWidth: true, isEnabled: hasPick
            ) { live?.forgetPick() }
        }
        if live?.isErasing == true {
            working("Đang xoá…")
        } else if live?.isFindingThings == true {
            working("Đang tìm vật thể trong ảnh…")
        }
        if let message = live?.eraseFailure ?? live?.pickMessage {
            Text(message)
                .font(RPTheme.text(11.5))
                .foregroundStyle(RPTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var help: String {
        switch chrome.eraseLasso {
        case .things:
            "Khoanh một vòng quanh vật thể, hoặc \(isCompact ? "chạm" : "bấm") thẳng vào nó. Phần tô đỏ là phần sẽ bị xoá."
        case .area: "Lấy đúng vùng bạn khoanh. Hợp với bóng đổ, vết bẩn, dây điện."
        case .less: "Khoanh vào chỗ tô đỏ bị thừa để bỏ nó ra."
        }
    }

    private var erased: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(RPTheme.hairline)
            RPSectionLabel(title: "Đã xoá")
            ForEach(Array(model.erasedObjects.enumerated()), id: \.element.id) { index, object in
                HStack {
                    Text("Vật thể \(index + 1)")
                        .font(RPTheme.text(12))
                        .foregroundStyle(RPTheme.textPrimary)
                    Spacer()
                    RPSecondaryButton(
                        title: "Trả lại", horizontalPadding: 8, verticalPadding: 3, cornerRadius: 6,
                        fontSize: 12
                    ) { model.restoreErased(object.id) }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: EditorChrome.MacTool.erase.systemImage)
                .font(.system(size: 15))
                .foregroundStyle(RPTheme.accent)
            Text(EditorChrome.MacTool.erase.title)
                .font(RPTheme.text(14, weight: .semibold))
                .foregroundStyle(RPTheme.textPrimary)
            Spacer()
            RPSecondaryButton(
                title: "Đặt lại", horizontalPadding: 8, verticalPadding: 3, cornerRadius: 6,
                fontSize: 12, isEnabled: !model.erasedObjects.isEmpty
            ) { model.restoreAllErased() }
            .help("Trả lại mọi vật thể đã xoá của ảnh này. Hoàn tác được")
            if isCompact { ToolDoneButton(chrome: chrome) }
        }
        .padding(.horizontal, 16)
        .padding(.top, isCompact ? 6 : 14)
        .padding(.bottom, isCompact ? 8 : 12)
    }

    private func lasso(_ lasso: EraseLasso, _ title: String) -> some View {
        RPChoicePill(title: title, isSelected: chrome.eraseLasso == lasso) {
            chrome.eraseLasso = lasso
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            note(text)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
