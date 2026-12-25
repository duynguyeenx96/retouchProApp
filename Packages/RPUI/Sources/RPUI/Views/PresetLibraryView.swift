import RPCore
import SwiftUI

/// The preset library — the panel behind the rail's "Preset" item.
///
/// **One flat, unified list (2026-09-22).** It used to switch between two
/// pickers — "Mẫu" (whole looks) and "Looks" (colour-only) — behind a pair of
/// header pills, with a separate "Áp cho" scope row and an "Áp dụng" button in
/// the footer. A user asked for all of that gone: *"tao đâu có yêu cầu tách 2
/// tab là Mẫu và Looks, Preset bấm vô chỉ là list các preset … bỏ cái Áp dụng
/// cho đi, thay vào đó là thanh trượt Cường độ"*. Both kinds now live in one
/// list (``presetList``); which sections a given preset is allowed to touch —
/// what the two pickers used to fix by which tab was open — is inferred from
/// the preset's own `group` (``Preset/inferredKind``), so applying still
/// cannot let a colour-only Look reach into skin work. Selecting a row
/// previews it immediately at full strength; the "Cường độ" slider in the
/// footer (``EditorModel/selectPresetForApply(_:)`` and friends) dials the
/// strength and commits on release, the same "drag previews, release commits"
/// contract every slider in this app already follows — no separate apply
/// button needed.
///
/// **Grouped, not tabbed.** "Hệ thống" (built-in) and "Của tôi" (saved/imported)
/// are two headed groups in the same scroll, not tabs to click between — see
/// ``presetList``.
///
/// **A side panel, not a floating dialog (2026-09-22).** It used to be
/// `MacPresetLibraryDialog`/`PhonePresetLibrarySheet`, a modal over a scrim —
/// which covered the canvas, so nothing about a preset was visible until
/// committed. A user asked for it to sit "ở vị trí side panel tương tự các
/// chức năng khác" instead, the same slot every slider group already occupies
/// (``SliderPanelView``, the phone tool sheet) — the canvas stays on screen,
/// which is what makes selecting a row show something real.
///
/// **Reading vs writing.** ``PresetLibraryModel`` owns the two stores (the
/// app-bundle built-ins and the user's cross-project library) and favourites;
/// ``EditorModel`` owns the project, the `EditState` and the live preview, so
/// every apply goes through `EditorModel.selectPresetForApply(_:)` /
/// ``EditorModel/commitPresetApply()``. This view holds nothing but the
/// selection and the transient status line.
struct PresetLibraryView: View {
    @Bindable var model: EditorModel
    @Bindable var library: PresetLibraryModel
    /// `nil` where the list is always on screen: the Mac's left panel, which
    /// has no "Đóng" and shows the presets as tight rows.
    let dismiss: (() -> Void)?
    /// The preset under the pointer, for the Navigator.
    var onHover: ((Preset?) -> Void)?

    @State private var selectedID: PresetID?
    /// What "Xoá" is about to take away, until it is confirmed.
    @State private var pendingRemoval: Removal?

    private struct Removal {
        let title: String
        let button: String
        let presets: [Preset]
    }
    @State private var hoveredID: PresetID?
    /// The first row picked brings the "Cường độ" slider, which takes its height from the
    /// list: the row the finger is on would end up under it.
    @State private var rowToKeepInView: PresetID?
    private var isDocked: Bool { dismiss == nil }
    private var inset: CGFloat { isDocked ? 12 : 18 }

    private var selected: Preset? {
        guard let selectedID else { return nil }
        return (library.allFeatured + library.mine).first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(RPTheme.hairlineDialog).frame(height: 1)
            presetList
            Rectangle().fill(RPTheme.hairlineDialog).frame(height: 1)
            footer
        }
        .background(RPTheme.chrome)
        .task {
            selectedID = model.activeEditState.lookPresetID
            await library.reload()
        }
        // Leaving the panel (e.g. for Màu to fine-tune) keeps the preset: it
        // was applied when picked. Only the blending session ends.
        .onDisappear {
            onHover?(nil)
            Task { await model.endPresetApply() }
        }
        .onChange(of: model.activeShot?.id) { _, _ in followPhoto() }
        .confirmationDialog(
            clashTitle, isPresented: isAskingAboutClash, titleVisibility: .visible,
            presenting: library.pendingImport
        ) { _ in
            Button("Thay thế") { library.finishImport(.replace) }
            Button("Giữ cả hai") { library.finishImport(.keepBoth) }
            Button("Huỷ", role: .cancel) { library.finishImport(nil) }
        } message: { _ in
            Text(
                "Thay thế: preset cũ lấy thiết lập của file vừa chọn. Giữ cả hai: preset mới được thêm số sau tên. Huỷ: không nhập gì."
            )
        }
        .confirmationDialog(
            pendingRemoval?.title ?? "", isPresented: isConfirmingRemoval, titleVisibility: .visible,
            presenting: pendingRemoval
        ) { removal in
            Button(removal.button, role: .destructive) { remove(removal.presets) }
            Button("Huỷ", role: .cancel) {}
        } message: { _ in
            Text("Không lấy lại được. Ảnh đã áp preset vẫn giữ nguyên màu.")
        }
        .onChange(of: model.activeEditState.lookPresetID) { _, _ in followPhoto() }
        .alert("Lưu preset", isPresented: $library.isNaming) {
            TextField("Tên preset", text: $library.newName)
            Button("Huỷ", role: .cancel) {}
            Button("Lưu") { save() }
        } message: {
            Text(
                "Lưu thiết lập của ảnh đang mở thành preset trong \"Của tôi\". Cân bằng trắng và phơi sáng chỉnh riêng cho ảnh này thì không đi theo preset."
            )
        }
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var isAskingAboutClash: Binding<Bool> {
        Binding(
            get: { library.pendingImport != nil },
            set: { if !$0 { library.finishImport(nil) } })
    }

    private var clashTitle: String {
        guard let batch = library.pendingImport else { return "" }
        let names = library.clashes(of: batch)
        return names.count == 1
            ? "Đã có preset “\(names[0])”"
            : "\(names.count) trong \(batch.items.count) preset trùng tên với preset đã có"
    }

    private func askToRemove(_ preset: Preset) {
        pendingRemoval = Removal(
            title: "Xoá preset “\(preset.name)”?", button: "Xoá preset", presets: [preset])
    }

    private func remove(_ presets: [Preset]) {
        library.remove(presets)
        if let selectedID, presets.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        hoveredID = nil
        onHover?(nil)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Preset")
                .font(RPTheme.text(isDocked ? 12.5 : 16, weight: isDocked ? .semibold : .bold))
                .foregroundStyle(RPTheme.textPrimary)

            Spacer(minLength: 8)

            // Text, not just the icon (2026-09-22, alongside the rail's own
            // rename): a bare "✕" was exactly the "toàn icon, không biết mục
            // đích" complaint, one screen over.
            if let dismiss {
                Button(action: dismiss) {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        Text("Đóng").font(RPTheme.text(12))
                    }
                    .foregroundStyle(RPTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RPTheme.fillNeutralSoft, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Đóng thư viện preset")
            }
            // Under a long list nobody finds it (seen while clicking, 2026-12-24).
            if isDocked { XMPImportRow(model: model, library: library, title: "Nhập…") }
        }
        .padding(.horizontal, inset)
        .padding(.top, isDocked ? 8 : 16)
        .padding(.bottom, isDocked ? 8 : 12)
    }

    // MARK: - List

    /// A plain list of rows (Lightroom's own preset panel shape), grouped
    /// under collapsible headers instead of tab pills you have to click
    /// between (2026-09-22, user request, against the Lightroom screenshot
    /// they sent: *"gom nhóm lại ví dụ 'Hệ thống', 'Imported'"*) — everything
    /// is visible at once, scrolled to rather than switched to. "Hệ thống"
    /// is one group; "Của tôi" is one *or more* — a whole folder of `.xmp`
    /// sidecars imported together lands as its own named group instead of
    /// flattened in (``PresetLibraryModel/mineGroupedByCollection``, *"nếu
    /// import folder thì sẽ tạo 1 group"*). Every group can collapse
    /// (*"phải cho phép collapse/expand các group này"*) — see
    /// ``groupHeader(title:count:)``.
    ///
    /// A row is **only the name**, truncated with `lineLimit(1)` rather than
    /// wrapped or dropped — the section summary, the "Dựng sẵn"/"Của tôi" tag
    /// and the star all used to sit on every row and were called out by name
    /// as clutter nobody asked for. Favouriting still exists — it moved to
    /// the footer, next to "Xoá", so it only appears once a preset is
    /// selected.
    ///
    /// The old grid's "Thêm" tile is still gone: tapping it silently saved the
    /// **currently-open photo's edits**, which read as "add/import a preset"
    /// and was not; that action lives only as the clearly-labelled "Lưu
    /// preset" button in the footer now, and this list is a pure browser.
    private var presetList: some View {
        ScrollViewReader { proxy in
            presetRows
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { _ in
                    guard let id = rowToKeepInView else { return }
                    rowToKeepInView = nil
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                }
        }
    }

    private var presetRows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: isDocked ? 1 : 6) {
                group(title: "Hệ thống", presets: library.shownFeatured, isBuiltIn: true)
                ForEach(library.mineGroupedByCollection) { mineGroup in
                    group(title: mineGroup.title, presets: mineGroup.presets)
                }
                if library.mine.isEmpty {
                    Text("Chưa có preset nào. Dùng \"Lưu preset\" hoặc nút Nhập.")
                        .font(RPTheme.text(11.5))
                        .foregroundStyle(RPTheme.textTertiary)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                }
            }
            .padding(.horizontal, inset)
            .padding(.vertical, isDocked ? 6 : 0)
            .padding(.bottom, isDocked ? 0 : 14)

            if !library.hidden.isEmpty {
                RPSecondaryButton(
                    title: "Hiện lại \(library.hidden.count) preset hệ thống", horizontalPadding: 10,
                    verticalPadding: 5, fontSize: 11.5
                ) { library.showHiddenFeatured() }
                .padding(.horizontal, inset)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !isDocked {
                XMPImportRow(model: model, library: library)
                    .padding(.horizontal, inset)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollIndicators(.visible)
        .frame(minHeight: 120)
    }

    /// One group: a collapsible caption, then its rows while expanded —
    /// empty groups draw nothing rather than an empty header.
    @ViewBuilder
    private func group(title: String, presets: [Preset], isBuiltIn: Bool = false) -> some View {
        if !presets.isEmpty {
            HStack(spacing: 4) {
                groupHeader(title: title, count: presets.count)
                groupMenu(title: title, presets: presets, isBuiltIn: isBuiltIn)
            }
            if !library.collapsedGroups.contains(title) {
                ForEach(presets) { preset in
                    PresetRow(
                        preset: preset, isSelected: preset.id == selectedID, isDocked: isDocked
                    ) { isInside in
                        if isInside {
                            hoveredID = preset.id
                            onHover?(preset)
                        } else if hoveredID == preset.id {
                            // The next row may have said "in" before this one says "out".
                            hoveredID = nil
                            onHover?(nil)
                        }
                    }
                    .onTapGesture {
                        if selected == nil { rowToKeepInView = preset.id }
                        selectedID = preset.id
                        // Picking applies it (canvas + disk, one undo step).
                        Task { await model.selectPresetForApply(preset) }
                    }
                    // Without picking it first: a click applies.
                    .contextMenu {
                        if isBuiltIn {
                            Button("Ẩn preset này") { remove([preset]) }
                        } else {
                            Button("Xoá preset…", role: .destructive) { askToRemove(preset) }
                        }
                    }
                }
            }
        }
    }

    private func groupMenu(title: String, presets: [Preset], isBuiltIn: Bool) -> some View {
        Menu {
            if isBuiltIn {
                Button("Ẩn cả nhóm") { remove(presets) }
            } else {
                Button("Xoá cả nhóm…", role: .destructive) {
                    pendingRemoval = Removal(
                        title: "Xoá cả nhóm “\(title)” gồm \(presets.count) preset?",
                        button: "Xoá \(presets.count) preset", presets: presets)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(RPTheme.textSecondary)
                .frame(width: 24, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Dọn nhóm \(title)")
        .accessibilityLabel("Dọn nhóm \(title)")
    }

    /// The caption itself: a chevron, the (uppercased) title, a count, and
    /// the whole row toggles ``PresetLibraryModel/collapsedGroups`` — expanded is the default
    /// for any title not in that set yet.
    private func groupHeader(title: String, count: Int) -> some View {
        let isCollapsed = library.collapsedGroups.contains(title)
        return Button {
            if isCollapsed {
                library.collapsedGroups.remove(title)
            } else {
                library.collapsedGroups.insert(title)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                Text(title.uppercased())
                Text("\(count)")
                    .foregroundStyle(RPTheme.textMuted.opacity(0.7))
                Spacer(minLength: 0)
            }
            .font(RPTheme.text(10.5, weight: .semibold))
            .foregroundStyle(RPTheme.textMuted)
            .padding(.top, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) preset")
        .accessibilityHint(isCollapsed ? "Đang thu gọn — bấm để mở" : "Đang mở — bấm để thu gọn")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = library.lastErrorMessage ?? library.notice?.text {
                Text(message)
                    .font(RPTheme.text(11.5))
                    .foregroundStyle(
                        library.lastErrorMessage == nil ? RPTheme.textSecondary : .orange
                    )
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(message)
                    .task(id: library.notice) {
                        try? await Task.sleep(for: .seconds(10))
                        if !Task.isCancelled { library.dismissMessages() }
                    }
            }

            // Replaces "Áp cho" + "Áp dụng" (2026-09-22, user request). Drag
            // previews live on the canvas already selecting the row started;
            // release writes it — no separate apply button, the same contract
            // every slider in this app follows. Self-healing against
            // `model.presetApply` having been cleared by an earlier commit:
            // touching the slider again just starts a fresh preview from
            // wherever the photo now stands.
            if let preset = selected {
                RPSliderRow(
                    label: "Cường độ",
                    value: intensity(of: preset),
                    range: Slider.range,
                    labelWidth: 58,
                    onChange: { value in
                        if model.presetApply?.presetID != preset.id {
                            model.beginPresetBlend(preset)
                        }
                        model.setPresetApplyIntensity(value)
                    },
                    onCommit: { Task { await model.commitPresetApply() } })

                // Picking a row changes the open photo only; the rest of the
                // selection waits for this.
                let count = model.pasteTargetIDs.count
                if count > 1 {
                    RPSecondaryButton(
                        title: "Áp cho \(count) ảnh đang chọn",
                        isEnabled: !model.isPastingSettings
                    ) {
                        let intensity = intensity(of: preset)
                        Task { await model.applyPresetToSelection(preset, intensity: intensity) }
                    }
                }
            }

            HStack(spacing: 8) {
                RPSecondaryButton(title: "Lưu preset", isEnabled: model.activeShot != nil) {
                    beginSaving()
                }

                if let preset = selected, !library.isBuiltIn(preset) {
                    RPSecondaryButton(title: "Xoá") {
                        askToRemove(preset)
                    }
                }

                // Moved off the row (2026-09-22, alongside removing the
                // summary and the "Dựng sẵn"/"Của tôi" tag) — it only makes
                // sense once something is selected anyway.
                if let preset = selected {
                    Button {
                        library.toggleFavorite(preset)
                    } label: {
                        Image(systemName: library.isFavorite(preset) ? "star.fill" : "star")
                            .font(.system(size: 13))
                            .foregroundStyle(
                                library.isFavorite(preset) ? RPTheme.star : RPTheme.starEmpty)
                            .frame(width: 30, height: 30)
                            .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help(
                        library.isFavorite(preset)
                            ? "Bỏ yêu thích \(preset.name)" : "Đánh dấu yêu thích \(preset.name)")
                    .accessibilityLabel(
                        library.isFavorite(preset)
                            ? "Bỏ yêu thích \(preset.name)" : "Đánh dấu yêu thích \(preset.name)")
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, isDocked ? 10 : 14)
    }

    // MARK: - Actions

    /// Lights the preset the open photo has. A batch selection keeps the row
    /// last picked instead: that is what "Áp cho N ảnh" is about to apply.
    private func followPhoto() {
        guard model.pasteTargetIDs.count <= 1 else { return }
        selectedID = model.presetApply?.presetID ?? model.activeEditState.lookPresetID
    }

    /// Reopening the panel on a photo that already has this preset shows the
    /// strength it was left at.
    private func intensity(of preset: Preset) -> Double {
        if let session = model.presetApply, session.presetID == preset.id { return session.intensity }
        let state = model.activeEditState
        return state.lookPresetID == preset.id ? state.lookAmount : 100
    }

    private func beginSaving() {
        guard model.activeShot != nil else {
            library.say("Chưa có ảnh nào đang mở để lưu.")
            return
        }
        library.beginNaming()
    }

    private func save() {
        guard let preset = library.savePreset(named: library.newName, from: model.activeEditState)
        else { return }
        selectedID = preset.id
        library.say(
            preset.isEmpty
                ? "Đã lưu \"\(preset.name)\" — preset rỗng, áp nó sẽ đưa nhóm này về 0."
                : "Đã lưu \"\(preset.name)\".")
    }
}

/// One preset in the list: **its name, and nothing else** — grouped under
/// "Hệ thống" / "Của tôi" headers (``PresetLibraryView/group(title:presets:)``)
/// rather than carrying a section summary, a "Dựng sẵn"/"Của tôi" tag and a
/// star, which a user explicitly asked to have removed (2026-09-22, sent
/// alongside a Lightroom screenshot: *"mày thêm cái 'không đổi gì' với 'Dựng
/// sẵn' với cái rating kia làm méo gì thế?"*). Favouriting still exists; it
/// moved to the footer. The auto-apply wand that used to sit on the row went
/// with the auto-apply feature itself (removed 2026-09-28).
///
/// **No thumbnail image** — that would mean a full render-graph pass per row,
/// real work with no budget (docs history). On the Mac the Navigator shows the
/// preset under the pointer instead.
private struct PresetRow: View {
    let preset: Preset
    let isSelected: Bool
    var isDocked = false
    var onHover: (Bool) -> Void = { _ in }
    @State private var isInside = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isDocked ? 4 : 8)
        HStack(spacing: 6) {
            Text(preset.name)
                .font(RPTheme.text(isDocked ? 12 : 13))
                .foregroundStyle(isSelected && isDocked ? RPTheme.accent : RPTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        // Under the group's title, not under its chevron.
        .padding(.leading, isDocked ? 14 : 12)
        .padding(.trailing, isDocked ? 6 : 12)
        .padding(.vertical, isDocked ? 4 : 9)
        .background(
            isSelected
                ? RPTheme.accentPill
                : isDocked && !isInside ? .clear : RPTheme.fillNeutralSoft,
            in: shape
        )
        .overlay {
            if !isDocked {
                shape.strokeBorder(
                    isSelected ? RPTheme.accent : RPTheme.hairlineDialog, lineWidth: 1)
            }
        }
        .contentShape(shape)
        #if os(macOS)
            .onHover { inside in
                isInside = inside
                onHover(inside)
            }
            .help(preset.name)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
