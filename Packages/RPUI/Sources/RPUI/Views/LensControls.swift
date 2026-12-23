import RPCore
import RPEngine
import SwiftUI

/// Under "Theo hồ sơ ống kính": why the switch does nothing on this photo, and a
/// button that sets it on the whole selection (docs/ADR-0043).
struct LensProfileStatus: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.live?.isReady == true, model.live?.lensProfile == nil {
                Text(
                    "Ảnh này không kèm hồ sơ ống kính, chỉ file ARW của Sony mới có. "
                        + "Các thanh bên dưới vẫn dùng được."
                )
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
            let targets = model.lightTargetIDs
            if targets.count > 1 {
                RPSecondaryButton(
                    title: "Bật hồ sơ cho \(targets.count) ảnh đang chọn", horizontalPadding: 10,
                    verticalPadding: 5, fontSize: 11.5, isEnabled: !model.isPastingSettings
                ) { Task { await model.useLensProfile(on: targets) } }
                .help("Mỗi ảnh theo hồ sơ của ống kính đã chụp nó. Ảnh không có hồ sơ thì bỏ qua.")
                if let message = model.lensMessage {
                    Text(message)
                        .font(RPTheme.text(11))
                        .foregroundStyle(RPTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.bottom, 8)
    }
}

extension EditorModel {
    /// Switches the lens profile on for each photo that carries one, as one
    /// undoable batch.
    public func useLensProfile(on ids: [ShotID]) async {
        guard !isPastingSettings else { return }
        isPastingSettings = true
        defer { isPastingSettings = false }
        let urls = ids.compactMap { id in project.shot(id: id).map { (id, originalURL(for: $0)) } }
        let carrying = await Task.detached {
            urls.filter { LensProfileReader.profile(of: $0.1) != nil }.map(\.0)
        }.value
        let result = await changeEdits(of: carrying, label: "Hồ sơ ống kính") { _, state in
            var state = state
            state[section: EditState.SectionKey.lens][LensSettings.Key.profile] = .bool(true)
            return state
        }
        var parts = ["Đã bật hồ sơ ống kính cho \(result.written) ảnh."]
        let without = ids.count - carrying.count
        if without > 0 { parts.append("\(without) ảnh không kèm hồ sơ.") }
        if let failure = result.failureMessage { parts.append(failure) }
        lensMessage = parts.joined(separator: " ")
    }
}
