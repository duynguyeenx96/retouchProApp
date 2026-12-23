import RPCore
import SwiftUI

/// The two context-menu entries that make up Lightroom's *Copy Settings* /
/// *Paste Settings*, shared by every surface that shows more than one photo: the
/// macOS filmstrip and the iPhone library grid.
///
/// `.contextMenu` is one implementation for both platforms — right-click on
/// macOS, long-press on iOS — so there is deliberately no `#if os(...)` here.
///
/// **What "paste" means depends on where the menu was opened**, because macOS
/// does not select a cell when you right-click it and guessing wrong would write
/// the wrong files:
///
/// * on a photo that is *in* the batch selection → paste onto the **whole
///   selection**, and say how many;
/// * on a photo that is not → paste onto **that photo only**.
///
/// The entry is disabled, not hidden, when nothing has been copied or when the
/// only target is the photo the settings came from — a menu item that vanishes
/// teaches the user nothing.
struct SettingsClipboardMenuItems: View {
    let model: EditorModel
    let shot: Shot

    /// The photos this menu's paste would write.
    private var targets: [ShotID] {
        model.selection.isSelected(shot.id) && model.selection.isMultiSelecting
            ? model.pasteTargetIDs
            : [shot.id]
    }

    var body: some View {
        Button("Sao chép thiết lập") {
            Task { await model.copySettings(from: shot.id) }
        }

        if let copied = model.copiedSettings {
            let targets = targets
            Button(pasteTitle(count: targets.count, source: copied.sourceFileName)) {
                Task { await model.pasteSettings(to: targets) }
            }
            .disabled(!model.canPasteSettings(into: targets))
            Button("Dán, giữ cân bằng trắng và phơi sáng từng ảnh") {
                Task { await model.pasteSettings(to: targets, keepingCorrection: true) }
            }
            .disabled(!model.canPasteSettings(into: targets))
        } else {
            Button("Dán thiết lập") {}
                .disabled(true)
        }

        Button("Dùng làm ảnh mẫu màu") { model.useAsColorReference(shot.id) }
            .disabled(model.colorReferenceID == shot.id)
    }

    private func pasteTitle(count: Int, source: String) -> String {
        count > 1
            ? "Dán thiết lập của \(source) vào \(count) ảnh đang chọn"
            : "Dán thiết lập của \(source)"
    }
}

/// "Sao chép" / "Dán · N" — the **visible** half of copy-settings: at the
/// bottom of the Mac's left panel, or in the filmstrip when that is shut.
///
/// The context menu alone would be a discoverability trap: a photographer who
/// never right-clicks a thumbnail would never find the feature. The paste
/// buttons say how many photos they are about to write. They are there, dimmed,
/// before anything is copied: a button that appeared under the pointer turned a
/// double click on "Sao chép" into a paste.
struct SettingsClipboardButtons: View {
    let model: EditorModel
    var fillsWidth = false

    var body: some View {
        button("Sao chép") { await model.copySettingsFromActiveShot() }
            .help("Sao chép thiết lập chỉnh sửa của ảnh đang mở")
        let targets = model.pasteTargetIDs
        let canPaste = model.canPasteSettingsIntoSelection
        let source = model.copiedSettings?.sourceFileName
        button("Dán · \(targets.count)", enabled: canPaste) {
            await model.pasteSettingsIntoSelection()
        }
        .help(
            source.map {
                "Dán thiết lập của \($0) cho \(targets.count) ảnh đang chọn (⌘-click / ⇧-click để chọn nhiều)"
            } ?? "Sao chép thiết lập của một ảnh trước đã")
        button("Dán, giữ WB", enabled: canPaste) {
            await model.pasteSettings(to: targets, keepingCorrection: true)
        }
        .help("Dán mọi thứ trừ cân bằng trắng và phơi sáng, mỗi ảnh giữ của riêng nó")
    }

    private func button(
        _ title: String, enabled: Bool = true, _ action: @escaping @MainActor () async -> Void
    ) -> some View {
        RPSecondaryButton(
            title: title, horizontalPadding: fillsWidth ? 4 : 10, verticalPadding: fillsWidth ? 6 : 4,
            fontSize: 11.5, fillsWidth: fillsWidth, isEnabled: enabled && model.activeShot != nil
        ) { Task { await action() } }
    }
}
