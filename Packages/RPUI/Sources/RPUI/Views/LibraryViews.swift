import RPCore
import RPEngine
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// The "NGUỒN" rows of screen 2c's sidebar.
///
/// Every row is a **real** predicate over `Project.shots`, not a placeholder.
/// `imported` and `all` do coincide today, and that is honest rather than
/// redundant: the app has exactly one way in (import), so "everything that was
/// imported" *is* "every photo" until Phase 4's tethering adds a second source.
enum LibrarySource: String, CaseIterable, Hashable, Sendable {
    /// Shots imported on the same day as the newest import — one shoot.
    case shoot
    case imported
    /// Edited but never exported. Export is Phase 3, so until then this is
    /// "every shot with edits".
    case drafts
    case all

    func title(project: Project) -> String {
        switch self {
        case .shoot:
            let date = project.shots.map(\.importedAt).max() ?? project.modifiedAt
            return "Buổi chụp · " + Self.dayFormatter.string(from: date)
        case .imported: return "Đã nhập"
        case .drafts: return "Nháp chưa xuất"
        case .all: return "Tất cả ảnh"
        }
    }

    func shots(in project: Project, edited: (Shot) -> Bool) -> [Shot] {
        switch self {
        case .shoot:
            guard let newest = project.shots.map(\.importedAt).max() else { return [] }
            let calendar = Calendar.current
            return project.shots.filter {
                calendar.isDate($0.importedAt, inSameDayAs: newest)
            }
        case .imported, .all:
            return project.shots
        case .drafts:
            return project.shots.filter(edited)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM"
        return formatter
    }()
}

/// Shared filtering for both library screens.
enum LibraryFiltering {
    static func apply(
        _ shots: [Shot],
        filter: EditorChrome.LibraryFilter,
        search: String,
        threeStarsAndUp: Bool = false,
        flag: ShotFlag? = nil,
        edited: (Shot) -> Bool
    ) -> [Shot] {
        var result = shots
        switch filter {
        case .all: break
        case .edited: result = result.filter(edited)
        case .raw: result = result.filter(ShotDisplay.isRaw)
        }
        if let flag { result = result.filter { $0.flag == flag } }
        if threeStarsAndUp { result = result.filter { $0.rating >= 3 } }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            result = result.filter { $0.originalFileName.lowercased().contains(query) }
        }
        return result
    }
}

// MARK: - Screen 2a — iPhone library

/// **Screen 2a** — the iPhone library: a title block, a filter pill row, a
/// three-column 3:4 grid, and the dashed import card pinned above the home
/// indicator.
struct PhoneLibraryView: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let cache: PreviewImageCache
    let back: () -> Void
    let importFromFiles: () -> Void
    let importFromPhotos: () -> Void
    /// Opens a shot in the editor (screen 1a).
    let open: (Shot) -> Void

    @State private var isSearching = false
    @State private var search = ""
    /// Long-pressed shot waiting for the removal confirmation. The phone has no
    /// filmstrip, so this grid is where "Xoá ảnh khỏi dự án" lives on iOS.
    @State private var shotPendingRemoval: Shot?
    /// The phone's answer to ⌘-click. iOS has no modifier keys, so multi-select
    /// is an explicit mode — the Photos app pattern: tap "Chọn", then tapping a
    /// thumbnail toggles it instead of opening it. Simulating a modifier click
    /// with a long-press would collide with the context menu that is already
    /// there.
    @State private var isSelectingMany = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    private var shots: [Shot] {
        LibraryFiltering.apply(
            model.shots, filter: chrome.libraryFilter, search: search, edited: model.isEdited)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            filterRow
            if isSearching { searchField }
            grid
            if isSelectingMany {
                selectionBar
            } else {
                importCard
            }
        }
        .background(RPTheme.canvas)
        .task { await model.refreshEditedIndex() }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17))
                    .foregroundStyle(RPTheme.textBright)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Về danh sách dự án")

            VStack(alignment: .leading, spacing: 2) {
                Text(model.project.name)
                    .font(RPTheme.text(22, weight: .bold))
                    .foregroundStyle(RPTheme.textPrimary)
                    .lineLimit(1)
                Text("Lưu trong ứng dụng · \(model.shots.count) ảnh")
                    .font(RPTheme.text(12))
                    .foregroundStyle(RPTheme.textTertiary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button {
                    isSelectingMany.toggle()
                    if !isSelectingMany { Task { await model.collapseSelection() } }
                } label: {
                    Text(isSelectingMany ? "Xong" : "Chọn")
                        .font(RPTheme.text(12.5, weight: isSelectingMany ? .semibold : .regular))
                        .foregroundStyle(isSelectingMany ? RPTheme.accent : RPTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(model.shots.isEmpty)
                .accessibilityLabel(isSelectingMany ? "Xong chọn nhiều ảnh" : "Chọn nhiều ảnh")

                Button {
                    isSearching.toggle()
                    if !isSearching { search = "" }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15))
                        .foregroundStyle(RPTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tìm ảnh")

                Menu {
                    Button("Từ Files…", action: importFromFiles)
                    Button("Từ Photos…", action: importFromPhotos)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(RPTheme.onAccent)
                        .frame(width: 34, height: 34)
                        .background(RPTheme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!model.canImport || model.isImporting)
                .accessibilityLabel("Nhập ảnh")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(EditorChrome.LibraryFilter.allCases, id: \.self) { filter in
                RPChoicePill(
                    title: filter.title,
                    isSelected: chrome.libraryFilter == filter,
                    fontSize: 12.5, horizontalPadding: 14, verticalPadding: 6,
                    cornerRadius: 999, selectedStyle: .solid
                ) {
                    chrome.libraryFilter = filter
                }
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    private var searchField: some View {
        TextField("Tên tệp", text: $search)
            .textFieldStyle(.plain)
            .font(RPTheme.text(13))
            .foregroundStyle(RPTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(shots) { shot in
                    Button {
                        if isSelectingMany {
                            Task { await model.toggleSelection(shotID: shot.id) }
                        } else {
                            open(shot)
                        }
                    } label: {
                        RPThumbnail(
                            request: model.thumbnailRequest(for: shot),
                            cache: cache,
                            cornerRadius: 8,
                            isSelected: shot.id == model.selection.activeShotID,
                            formatTag: (
                                ShotDisplay.formatTag(shot), ShotDisplay.isRaw(shot)
                            )
                        ) {
                            RPThumbnailCaption(
                                name: shot.originalFileName, rating: shot.rating, flag: shot.flag,
                                fontSize: 8.5, hasBackground: true)
                        }
                        .overlay { selectionOverlay(for: shot) }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        SettingsClipboardMenuItems(model: model, shot: shot)
                        Divider()
                        ShotRemovalMenuItem(shot: shot, pending: $shotPendingRemoval)
                    }
                    .accessibilityLabel(
                        "\(shot.originalFileName), \(shot.rating) sao"
                            + (isSelectingMany && model.selection.isSelected(shot.id)
                                ? ", đã chọn" : ""))
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .shotRemovalConfirmation($shotPendingRemoval, model: model)
        .frame(maxHeight: .infinity)
        .overlay {
            if shots.isEmpty {
                Text(
                    model.shots.isEmpty
                        ? "Dự án này chưa có ảnh nào."
                        : "Không có ảnh nào khớp bộ lọc."
                )
                .font(RPTheme.text(13))
                .foregroundStyle(RPTheme.textTertiary)
            }
        }
    }

    /// The tick on a thumbnail while "Chọn" mode is on. Only drawn in that mode:
    /// outside it the batch selection is always just the open photo, and a
    /// permanent tick on it would say something the mint border already says.
    @ViewBuilder
    private func selectionOverlay(for shot: Shot) -> some View {
        if isSelectingMany {
            let isSelected = model.selection.isSelected(shot.id)
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isSelected ? RPTheme.accent : Color.clear,
                    lineWidth: 2)
                .overlay(alignment: .topTrailing) {
                    Image(
                        systemName: isSelected ? "checkmark.circle.fill" : "circle"
                    )
                    .font(.system(size: 16))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        isSelected ? RPTheme.onAccent : Color.white.opacity(0.85),
                        isSelected ? RPTheme.accent : Color.black.opacity(0.35)
                    )
                    .padding(5)
                }
        }
    }

    /// The bottom bar of "Chọn" mode: how many are selected, and the two batch
    /// actions. It **replaces** the import card while the mode is on — the phone
    /// has one 390 pt column and stacking both would push the grid off screen.
    private var selectionBar: some View {
        let count = model.selection.selectedShotIDs.count
        return VStack(spacing: 8) {
            HStack {
                Text("\(count) ảnh đang chọn")
                    .font(RPTheme.text(12.5, weight: .semibold))
                    .foregroundStyle(RPTheme.textPrimary)
                Spacer(minLength: 8)
                Button("Chọn tất cả") { Task { await model.selectAllShots(visible: shots) } }
                    .buttonStyle(.plain)
                    .font(RPTheme.text(12.5))
                    .foregroundStyle(RPTheme.accent)
                // Batch export (docs/PLAN.md Phase 3): the export sheet is
                // presented by `EditorView` over either tab, so this opens it on
                // the selection without leaving "Chọn" mode — leaving the mode
                // collapses the selection, which is exactly what must not
                // happen before the export reads it.
                Button("Xuất") {
                    chrome.export.scope = .selection
                    chrome.isShowingExport = true
                }
                .buttonStyle(.plain)
                .font(RPTheme.text(12.5, weight: .semibold))
                .foregroundStyle(RPTheme.accent)
                .padding(.leading, 10)
                .accessibilityLabel("Xuất \(count) ảnh đã chọn")
            }
            if let message = model.lastSettingsMessage {
                HStack {
                    Text(message)
                        .font(RPTheme.text(11.5))
                        .foregroundStyle(RPTheme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    BatchUndoButtons(model: model)
                }
            }
            HStack(spacing: 8) {
                // Copy takes exactly one source photo, so it is the open one —
                // the same photo the editor would show. Pasting is what the
                // multi-selection is for.
                RPSecondaryButton(
                    title: "Sao chép thiết lập", horizontalPadding: 12, verticalPadding: 9,
                    isEnabled: model.activeShot != nil
                ) {
                    Task { await model.copySettingsFromActiveShot() }
                }
                Button {
                    Task { await model.pasteSettingsIntoSelection() }
                } label: {
                    Text("Dán vào \(count) ảnh")
                        .font(RPTheme.text(12.5, weight: .semibold))
                        .foregroundStyle(RPTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RPTheme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .disabled(!model.canPasteSettingsIntoSelection)
                .opacity(model.canPasteSettingsIntoSelection ? 1 : 0.4)
            }
            if model.copiedSettings != nil {
                RPSecondaryButton(
                    title: "Dán, giữ cân bằng trắng và phơi sáng từng ảnh",
                    horizontalPadding: 12, verticalPadding: 9,
                    isEnabled: model.canPasteSettingsIntoSelection
                ) {
                    let targets = model.pasteTargetIDs
                    Task { await model.pasteSettings(to: targets, keepingCorrection: true) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RPTheme.chrome, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    private var importCard: some View {
        VStack(spacing: 3) {
            Text("Nhập ảnh để bắt đầu")
                .font(RPTheme.text(13, weight: .semibold))
                .foregroundStyle(RPTheme.textPrimary)
            Text("JPEG · HEIC · RAW (Sony ARW)\nTừ Files hoặc Photos")
                .font(RPTheme.text(11.5))
                .foregroundStyle(RPTheme.textTertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            HStack(spacing: 8) {
                Button(action: importFromFiles) {
                    Text("Files")
                        .font(RPTheme.text(12.5, weight: .semibold))
                        .foregroundStyle(RPTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RPTheme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                Button(action: importFromPhotos) {
                    Text("Photos")
                        .font(RPTheme.text(12.5, weight: .medium))
                        .foregroundStyle(RPTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RPTheme.fillNeutralStrong, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 9)
            .disabled(!model.canImport || model.isImporting)
            .opacity(model.canImport ? 1 : 0.4)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    Color.white.opacity(0.16),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }
}

// MARK: - Screen 2c — macOS library tab

/// **Screen 2c** — the macOS library: a 212 pt sidebar, a five-column grid, and
/// a 268 pt info panel.
struct MacLibraryView: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let cache: PreviewImageCache
    let back: () -> Void
    let importFromFiles: () -> Void
    let importFromPhotos: () -> Void
    let openInEditor: (Shot) -> Void
    var library: PresetLibraryModel = PresetLibraryModel()

    @State private var source: LibrarySource = .shoot
    /// The rubber band while a drag is in flight, in the grid's content space.
    @State private var marquee: CGRect?
    /// Photos the band currently touches; drawn as selected, written to the
    /// model only on release so a drag never reloads a document per frame.
    @State private var marqueeHits: Set<ShotID> = []
    /// Where each visible cell sits in the grid's content space.
    @State private var cellFrames: [ShotID: CGRect] = [:]
    /// The scroll view's visible height, so a drag can start in the empty space
    /// under a short grid too, not only between cells.
    @State private var gridViewportHeight: CGFloat = 0

    private var sourceShots: [Shot] {
        source.shots(in: model.project, edited: model.isEdited)
    }

    private var shots: [Shot] {
        LibraryFiltering.apply(
            sourceShots, filter: chrome.libraryFilter, search: "",
            threeStarsAndUp: chrome.showsThreeStarsAndUp, flag: chrome.flagFilter, edited: model.isEdited)
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorToolbar(
                model: model, chrome: chrome, back: back,
                importFromFiles: importFromFiles, importFromPhotos: importFromPhotos,
                showsToolGroup: false)
            HStack(spacing: 0) {
                sidebar
                centre
                infoPanel
            }
            .frame(maxHeight: .infinity)
        }
        .background(RPTheme.canvas)
        .task {
            await model.refreshEditedIndex()
            await library.reload()
        }
        .onEditorKey(isEnabled: !chrome.isShowingExport) { key in
            // Never a photo the filters hide.
            model.handle(
                key, columns: RPTheme.Metrics.macLibraryColumns,
                targets: { shots.map(\.id).filter(model.selection.isSelected) },
                visible: { shots })
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            RPSectionLabel(title: "Nguồn", size: 10.5)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

            ForEach(LibrarySource.allCases, id: \.self) { candidate in
                Button {
                    source = candidate
                } label: {
                    HStack {
                        Text(candidate.title(project: model.project))
                            .font(RPTheme.text(12.5))
                            .foregroundStyle(
                                source == candidate ? RPTheme.accent : RPTheme.textMono)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(candidate.shots(in: model.project, edited: model.isEdited).count)")
                            .font(RPTheme.mono(11))
                            .foregroundStyle(RPTheme.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        source == candidate ? RPTheme.accentRail : .clear,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(source == candidate ? [.isButton, .isSelected] : .isButton)
            }

            RPSectionLabel(title: "Lọc", size: 10.5)
                .padding(.horizontal, 8)
                .padding(.top, 16)
                .padding(.bottom, 6)

            // Two rows, not one: three chips do not fit across a 212 pt sidebar
            // and SwiftUI wraps the *text* instead of the row ("Đã / chỉnh").
            // The mockup's `flex-wrap` is this.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    RPChoicePill(
                        title: "★ 3+", isSelected: chrome.showsThreeStarsAndUp, fontSize: 11.5,
                        horizontalPadding: 10, verticalPadding: 4, cornerRadius: 6
                    ) {
                        chrome.showsThreeStarsAndUp.toggle()
                    }
                    RPChoicePill(
                        title: "RAW", isSelected: chrome.libraryFilter == .raw, fontSize: 11.5,
                        horizontalPadding: 10, verticalPadding: 4, cornerRadius: 6
                    ) {
                        chrome.libraryFilter = chrome.libraryFilter == .raw ? .all : .raw
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    RPChoicePill(
                        title: "Đã chỉnh", isSelected: chrome.libraryFilter == .edited,
                        fontSize: 11.5, horizontalPadding: 10, verticalPadding: 4, cornerRadius: 6
                    ) {
                        chrome.libraryFilter = chrome.libraryFilter == .edited ? .all : .edited
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    flagPill("Pick", .pick)
                    flagPill("Loại", .reject)
                    flagPill("Chưa xét", .unflagged)
                    Spacer(minLength: 0)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)

            RPSectionLabel(title: "Phím tắt", size: 10.5)
                .padding(.horizontal, 8)
                .padding(.top, 16)
                .padding(.bottom, 6)
            Text(EditorKey.summary)
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 2) {
                Text("Tethering qua cáp")
                    .font(RPTheme.text(11))
                    .foregroundStyle(RPTheme.textTertiary)
                Text("Phase 4 · chưa bật")
                    .font(RPTheme.text(11))
                    .foregroundStyle(RPTheme.textMuted)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RPTheme.fillFaint, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 14)
        .frame(width: RPTheme.Metrics.macLibrarySidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RPTheme.chrome)
        .overlay(alignment: .trailing) { Rectangle().fill(RPTheme.hairline).frame(width: 1) }
    }

    private func flagPill(_ title: String, _ flag: ShotFlag) -> some View {
        RPChoicePill(
            title: title, isSelected: chrome.flagFilter == flag, fontSize: 11.5,
            horizontalPadding: 10, verticalPadding: 4, cornerRadius: 6
        ) {
            chrome.flagFilter = chrome.flagFilter == flag ? nil : flag
        }
    }

    /// The whole preset library, applied to the selection at full strength; the
    /// editor's panel is where the strength can be changed.
    private var presetMenu: some View {
        Menu {
            Section("Hệ thống") { presetItems(library.allFeatured) }
            ForEach(library.mineGroupedByCollection) { group in
                Menu(group.title) { presetItems(group.presets) }
            }
        } label: {
            Text("Áp preset cho \(model.pasteTargetIDs.count) ảnh")
                .font(RPTheme.text(12))
                .foregroundStyle(RPTheme.accent)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.activeShot == nil || model.isPastingSettings)
    }

    private func presetItems(_ presets: [Preset]) -> some View {
        ForEach(presets) { preset in
            Button(preset.name) { Task { await model.applyPresetToSelection(preset) } }
        }
    }

    // MARK: Centre

    private var centre: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(source.title(project: model.project))
                    .font(RPTheme.text(13, weight: .semibold))
                    .foregroundStyle(RPTheme.textPrimary)
                Text("\(shots.count) ảnh · \(model.selection.selectedShotIDs.count) chọn")
                    .font(RPTheme.mono(11.5))
                    .foregroundStyle(RPTheme.textTertiary)
                    .help("⌘-click để chọn thêm từng ảnh, ⇧-click để chọn cả dải")
                if model.selection.isMultiSelecting {
                    Button("Bỏ chọn") { Task { await model.collapseSelection() } }
                        .buttonStyle(.plain)
                        .font(RPTheme.text(12))
                        .foregroundStyle(RPTheme.accent)
                }
                Button("Chọn tất cả") { Task { await model.selectAllShots(visible: shots) } }
                    .buttonStyle(.plain)
                    .font(RPTheme.text(12))
                    .foregroundStyle(RPTheme.accent)
                    .disabled(shots.isEmpty)
                presetMenu
                Spacer()
                if let message = model.lastSettingsMessage {
                    Text(message)
                        .font(RPTheme.text(11))
                        .foregroundStyle(RPTheme.textTertiary)
                        .lineLimit(1)
                        .help(message)
                }
                RPStarRating(
                    rating: model.activeShot?.rating ?? 0, size: 14,
                    isEnabled: model.activeShot != nil
                ) { value in
                    guard let id = model.activeShot?.id else { return }
                    Task { await model.toggleRating(value, for: id) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(RPTheme.hairline).frame(height: 1) }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: 12),
                            count: RPTheme.Metrics.macLibraryColumns),
                        spacing: 12
                    ) {
                        ForEach(shots) { shot in
                            Button {
                                model.handleShotClick(shot.id, visible: shots)
                            } label: {
                                RPThumbnail(
                                    request: model.thumbnailRequest(for: shot),
                                    cache: cache,
                                    isSelected: shot.id == model.selection.activeShotID,
                                    formatTag: (ShotDisplay.formatTag(shot), ShotDisplay.isRaw(shot))
                                ) {
                                    RPThumbnailCaption(
                                        name: shot.originalFileName, rating: shot.rating, flag: shot.flag)
                                }
                                .opacity(shot.flag == .reject ? 0.45 : 1)
                                .overlay {
                                    if marquee != nil {
                                        // While the band is out it alone says what
                                        // will be selected; the old batch borders
                                        // would only contradict it.
                                        if marqueeHits.contains(shot.id) {
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(RPTheme.accent, lineWidth: 2)
                                        }
                                    } else {
                                        BatchSelectionBorder(model: model, shotID: shot.id, cornerRadius: 6)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: LibraryCellFramesKey.self,
                                        value: [shot.id: proxy.frame(in: .named(Self.gridSpace))])
                                })
                            .help(shot.originalFileName)
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded { openInEditor(shot) }
                            )
                            .accessibilityLabel("\(shot.originalFileName), \(shot.rating) sao")
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, minHeight: gridViewportHeight, alignment: .top)
                    .overlay(alignment: .topLeading) {
                        if let marquee {
                            Rectangle()
                                .fill(RPTheme.accent.opacity(0.12))
                                .overlay(Rectangle().strokeBorder(RPTheme.accent.opacity(0.7), lineWidth: 1))
                                .frame(width: marquee.width, height: marquee.height)
                                .offset(x: marquee.minX, y: marquee.minY)
                                .allowsHitTesting(false)
                        }
                    }
                    .coordinateSpace(name: Self.gridSpace)
                    .contentShape(Rectangle())
                    .onPreferenceChange(LibraryCellFramesKey.self) { cellFrames = $0 }
                    .simultaneousGesture(marqueeDrag)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { gridViewportHeight = $0 }
                // Only as far as it takes to show the photo an arrow key opened.
                .onChange(of: model.selection.activeShotID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .overlay {
                if shots.isEmpty {
                    Text(
                        model.shots.isEmpty
                            ? "Dự án này chưa có ảnh nào. Dùng “Nhập…” ở thanh trên."
                            : "Không có ảnh nào khớp bộ lọc."
                    )
                    .font(RPTheme.text(13))
                    .foregroundStyle(RPTheme.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RPTheme.canvas)
    }

    // MARK: Marquee

    static let gridSpace = "libraryGrid"

    /// Drag a rubber band over the grid to select every photo it touches —
    /// Finder/Lightroom grid behaviour. ⌘-drag adds to the current batch. The
    /// 6 pt minimum keeps a plain click a click. Only the library grid gets
    /// this: the editor filmstrip is a one-row strip where a drag scrolls.
    private var marqueeDrag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.gridSpace))
            .onChanged { value in
                let rect = CGRect(
                    x: min(value.startLocation.x, value.location.x),
                    y: min(value.startLocation.y, value.location.y),
                    width: abs(value.location.x - value.startLocation.x),
                    height: abs(value.location.y - value.startLocation.y))
                marquee = rect
                marqueeHits = Set(cellFrames.filter { $0.value.intersects(rect) }.keys)
            }
            .onEnded { _ in
                let hits = marqueeHits
                marquee = nil
                marqueeHits = []
                #if os(macOS)
                    let adding = NSEvent.modifierFlags.contains(.command)
                #else
                    let adding = false
                #endif
                Task { await model.selectShots(hits, adding: adding) }
            }
    }

    // MARK: Info panel

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let shot = model.activeShot {
                RPThumbnail(
                    request: model.thumbnailRequest(for: shot, maxPixelSize: 512),
                    cache: cache,
                    cornerRadius: 8)

                VStack(alignment: .leading, spacing: 0) {
                    Text(shot.originalFileName)
                        .font(RPTheme.text(13, weight: .semibold))
                        .foregroundStyle(RPTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.bottom, 8)

                    metaRow("Định dạng", ShotDisplay.fileExtension(shot))
                    metaRow("Kích thước", ShotDisplay.pixelSize(shot))
                    metaRow("ISO", ShotDisplay.iso(shot))
                    metaRow("Khẩu độ", ShotDisplay.aperture(shot))
                    metaRow("Tốc độ", ShotDisplay.shutter(shot))
                    metaRow(
                        "Số mặt nhận diện",
                        model.detectedFaceCount(for: shot).map(String.init) ?? "—",
                        help: model.detectedFaceCount(for: shot) == nil
                            ? "Đếm được sau khi mở ảnh trong tab Chỉnh sửa" : nil)
                }

                Spacer(minLength: 8)

                RPPrimaryButton(
                    title: "Mở trong Chỉnh sửa", horizontalPadding: 0, verticalPadding: 11,
                    cornerRadius: 9, fillsWidth: true
                ) {
                    openInEditor(shot)
                }
            } else {
                Spacer()
                Text("Chọn một ảnh để xem thông tin.")
                    .font(RPTheme.text(12))
                    .foregroundStyle(RPTheme.textTertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(16)
        .frame(width: RPTheme.Metrics.macLibraryInfoWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RPTheme.chrome)
        .overlay(alignment: .leading) { Rectangle().fill(RPTheme.hairline).frame(width: 1) }
    }

    private func metaRow(_ key: String, _ value: String, help: String? = nil) -> some View {
        HStack {
            Text(key)
                .font(RPTheme.text(11.5))
                .foregroundStyle(RPTheme.textTertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(RPTheme.mono(11.5))
                .foregroundStyle(RPTheme.textMono)
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
        }
        .help(help ?? "")
    }
}

/// Cell frames of the Mac library grid, for the marquee's hit test.
private struct LibraryCellFramesKey: PreferenceKey {
    static let defaultValue: [ShotID: CGRect] = [:]
    static func reduce(value: inout [ShotID: CGRect], nextValue: () -> [ShotID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}
