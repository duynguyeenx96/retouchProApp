import RPCore
import RPEngine
import SwiftUI

/// **Screen 1b** — the wide (macOS / large-window) editor.
///
/// Laid out as the user knows it from Lightroom (docs/ADR-0041), left to right:
///
/// * the left panel (``MacLeftPanel``): Navigator, presets, copy and paste;
/// * the centre column — the **Trước | Sau** canvas over the filmstrip;
/// * the right panel: the histogram over the sliders (``SliderPanelView``);
/// * the group rail (``GroupIconRail``).
///
/// Above them is the 46 pt toolbar. Tab puts both sides away; a strip at the
/// left edge shuts the left panel alone.
///
/// The toolbar is drawn in the content, not with `.toolbar`, because the mockup
/// puts a tool group, a tab switcher and a caption in one 46 pt row — a shape
/// `NSToolbar` does not give and cannot be styled into.
struct MacEditorView: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let cache: PreviewImageCache
    let back: () -> Void
    let importFromFiles: () -> Void
    let importFromPhotos: () -> Void
    /// Owns the two preset stores; shared with ``SliderPanelView`` so the
    /// library is not re-read from disk every time the panel swaps to it.
    /// Defaulted so the smoke tests can build this screen on its own.
    var library: PresetLibraryModel = PresetLibraryModel()

    var body: some View {
        VStack(spacing: 0) {
            EditorToolbar(
                model: model, chrome: chrome, back: back,
                importFromFiles: importFromFiles, importFromPhotos: importFromPhotos)
            HStack(spacing: 0) {
                #if os(macOS)
                    if windowWidth >= EditorLayout.leftPanelMinimumWidth {
                        PanelHandle(isOpen: showsLeft) {
                            wantsLeft = !showsLeft
                            chrome.hidesSidePanels = false
                        }
                    }
                    if showsLeft {
                        MacLeftPanel(model: model, library: library, mirror: mirror, cache: cache)
                            .frame(width: RPTheme.Metrics.macLeftPanelWidth)
                    }
                #endif
                centreColumn
                if !chrome.hidesSidePanels {
                    VStack(spacing: 0) {
                        #if os(macOS)
                            HistogramView(
                                controller: mirror.histogram, shot: model.activeShot,
                                isStale: model.beforeAfter.showsOriginalFullFrame,
                                sliderValue: {
                                    model.slider($0, in: EditState.SectionKey.color)
                                })
                            Rectangle().fill(RPTheme.hairline).frame(height: 1)
                        #endif
                        SliderPanelView(
                            model: model, chrome: chrome, library: library,
                            presetsAreDocked: showsLeft)
                    }
                    .frame(width: RPTheme.Metrics.macPanelWidth)
                    GroupIconRail(chrome: chrome, showsPresets: !showsLeft)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .background(RPTheme.canvas)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // The presets cannot be in both panels.
        .onChange(of: showsLeft, initial: true) { _, shows in
            if shows { chrome.presetLibrary = nil }
        }
        .background { shortcuts }
        // Only the open photo: the rest of a selection is off to the side here.
        .onEditorKey(isEnabled: !chrome.isShowingExport) { key in
            if key == .crop {
                chrome.macTool = chrome.macTool == .crop ? .pan : .crop
                return true
            }
            if key == .retouch {
                chrome.macTool = chrome.macTool == .heal ? .pan : .heal
                return true
            }
            if key == .masks {
                chrome.macTool = chrome.macTool == .mask ? .pan : .mask
                return true
            }
            if key == .erase {
                chrome.macTool = chrome.macTool == .erase ? .pan : .erase
                return true
            }
            if key == .delete, chrome.macTool == .erase {
                guard model.live?.pickedArea != nil else { return false }
                Task { await model.erasePicked() }
                return true
            }
            if key == .delete, chrome.macTool == .mask {
                guard let mask = chrome.pickedMask else { return false }
                model.removeMask(mask)
                return true
            }
            if key == .delete {
                guard chrome.macTool == .heal, let index = chrome.pickedRetouch else { return false }
                chrome.pickedRetouch = nil
                Task { await model.removeRetouchStroke(at: index) }
                return true
            }
            if key == .panels {
                chrome.hidesSidePanels.toggle()
                return true
            }
            if case .original(let isHeld) = key {
                model.beforeAfter.holdOriginal(isHeld && model.activeShot != nil)
                return true
            }
            return model.handle(
                key, targets: { model.activeShot.map { [$0.id] } ?? [] }, visible: { model.shots })
        }
        .onChange(of: comparesSideBySide, initial: true) { _, sideBySide in
            model.beforeAfter.mode = sideBySide ? .sideBySide : .off
            if sideBySide { model.beforeAfter.isHoldingOriginal = false }
        }
        // Holding the original up switches the comparison off.
        .onChange(of: model.beforeAfter.mode) { _, mode in
            comparesSideBySide = mode == .sideBySide
        }
    }

    /// One picture or Trước | Sau, as it was left last time.
    @AppStorage(EditorToolbar.comparesKey) private var comparesSideBySide = true
    @State private var mirror = CanvasMirror()
    @State private var windowWidth: CGFloat = 0
    /// The user's own choice; ``showsLeft`` is whether it can be had.
    @AppStorage("macEditor.leftPanel") private var wantsLeft = true

    private var showsLeft: Bool {
        #if os(macOS)
            wantsLeft && !chrome.hidesSidePanels
                && windowWidth >= EditorLayout.leftPanelMinimumWidth
        #else
            false
        #endif
    }

    /// Zero-sized buttons are how SwiftUI attaches a shortcut to a view that has
    /// no button. **Y** switches between one picture and Trước | Sau. **\\**, held
    /// to see the original, needs the key's release: ``EditorKey/original(isHeld:)``.
    @ViewBuilder private var shortcuts: some View {
        Button("Đổi chế độ xem") {
            comparesSideBySide.toggle()
        }
        .keyboardShortcut("y", modifiers: [])
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)

        // **[** / **]** — "Tẩy vết" or a skin brush smaller / larger (docs/ADR-0028).
        // Disabled with any other tool, so the keys stay free there.
        ForEach([false, true], id: \.self) { larger in
            Button(larger ? "Tăng cỡ tẩy vết" : "Giảm cỡ tẩy vết") {
                if chrome.maskBrush != nil {
                    let size = chrome.maskBrushSettings.size + (larger ? 5 : -5)
                    chrome.maskBrushSettings.size = min(100, max(0, size))
                    return
                }
                if chrome.skinPaint != nil {
                    let size = chrome.skinPaintSettings.size + (larger ? 3 : -3)
                    chrome.skinPaintSettings.size = min(100, max(0, size))
                    return
                }
                if chrome.skinBrush != nil {
                    let size = chrome.skinBrushSettings.size + (larger ? 5 : -5)
                    chrome.skinBrushSettings.size = min(100, max(0, size))
                    return
                }
                let strokes = model.retouchStrokes
                let picked = chrome.changesPickedRetouch
                    ? chrome.pickedRetouch.flatMap { strokes.indices.contains($0) ? $0 : nil } : nil
                let current =
                    picked.map { strokes[$0].radius } ?? model.retouchRadius(chrome)
                let radius = BlemishBrush.resized(current, larger: larger)
                chrome.setRetouchRadius(radius)
                if let picked {
                    model.changeRetouchStroke(at: picked) { $0.radius = radius }
                    Task { await model.commitEditState() }
                }
            }
            .keyboardShortcut(KeyEquivalent(larger ? "]" : "["), modifiers: [])
            .disabled(
                chrome.macTool != .heal && !chrome.isPainting)
            .buttonStyle(.plain)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private var centreColumn: some View {
        VStack(spacing: 0) {
            CanvasView(
                model: model, cache: cache,
                showsPaneBadges: true,
                paneCornerRadius: 4,
                afterPaneOverlay: AnyView(FaceChipsView(model: model)),
                mirror: mirror,
                chrome: chrome
            )
            .padding(RPTheme.Metrics.macCanvasPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            FilmstripView(
                model: model, cache: cache, axis: .horizontal, showsClipboard: !showsLeft,
                importFromFiles: importFromFiles, importFromPhotos: importFromPhotos
            )
            .frame(height: RPTheme.Metrics.macFilmstripHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RPTheme.canvas)
    }
}

/// The 46 pt toolbar shared by the macOS editor (1b) and library (2c) tabs.
struct EditorToolbar: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let back: () -> Void
    let importFromFiles: () -> Void
    let importFromPhotos: () -> Void
    /// The editor tab shows the tool group; the library tab (2c) does not.
    var showsToolGroup = true

    var body: some View {
        // A narrow window drops words before it cuts them.
        ViewThatFits(in: .horizontal) {
            row(isTight: false)
            row(isTight: true)
            row(isTight: true, autoHasWords: false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: RPTheme.Metrics.macToolbarHeight)
        .background(RPTheme.chrome)
        .overlay(alignment: .bottom) { Rectangle().fill(RPTheme.hairline).frame(height: 1) }
    }

    private func row(isTight: Bool, autoHasWords: Bool = true) -> some View {
        HStack(spacing: isTight ? 8 : 14) {
            // No back control here: the mockup's row has none, and the window's
            // own title-bar strip already carries the navigation stack's back
            // button next to the traffic lights. `back` is still taken so the
            // narrow layout and a future window without a navigation stack have
            // one place to hand it in.
            if showsToolGroup {
                HStack(spacing: 2) {
                    ForEach(EditorChrome.MacTool.allCases, id: \.self) { tool in
                        RPIconButton(
                            systemImage: tool.systemImage,
                            accessibilityTitle: tool.title,
                            isActive: chrome.macTool == tool,
                            tint: RPTheme.textMuted
                        ) {
                            chrome.macTool = tool
                        }
                        .help(
                            tool == .heal
                                    ? "Tẩy vết — xoá, vá hoặc sao chép, phím Q"
                                    : tool == .whitePicker
                                        ? "Chấm điểm trắng — click vào chỗ đáng lẽ phải trắng hoặc xám"
                                        : tool == .crop
                                            ? "Cắt & xoay — phím R"
                                            : tool == .mask
                                                ? "Mask — chỉnh riêng từng người, từng vùng, phím M"
                                                : tool == .erase
                                                    ? "Xoá vật thể — khoanh, chọn rồi xoá, phím E"
                                                    : tool.title)
                    }
                }
                historyButtons(isTight: isTight)
                compareButtons
            }
            AutoButton(model: model, hasWords: autoHasWords)
            BatchUndoButtons(model: model)

            Spacer(minLength: 8)

            HStack(spacing: 22) {
                ForEach(EditorChrome.Tab.allCases, id: \.self) { tab in
                    Button {
                        chrome.tab = tab
                    } label: {
                        VStack(spacing: 2) {
                            Text(tab.title)
                                .font(RPTheme.text(13.5, weight: .medium))
                                .foregroundStyle(
                                    chrome.tab == tab ? RPTheme.textPrimary : RPTheme.textSecondary)
                            Rectangle()
                                .fill(chrome.tab == tab ? RPTheme.accent : .clear)
                                .frame(height: 2)
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(
                        chrome.tab == tab ? [.isButton, .isSelected] : .isButton)
                }
            }

            Spacer(minLength: 8)

            if chrome.tab == .library, model.canImport {
                Menu {
                    Button("Từ Files…", action: importFromFiles)
                    Button("Từ Photos…", action: importFromPhotos)
                } label: {
                    Text("Nhập…")
                        .font(RPTheme.text(12.5))
                        .foregroundStyle(RPTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 8))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(model.isImporting)
            } else if !isTight {
                Text("on-device · Metal")
                    .font(RPTheme.mono(11))
                    .foregroundStyle(RPTheme.textTertiary)
            }

            RPPrimaryButton(
                title: model.selection.isMultiSelecting
                    ? "Xuất \(model.selection.selectedShotIDs.count) ảnh" : "Xuất",
                isEnabled: model.activeShot != nil
            ) {
                if model.selection.isMultiSelecting { chrome.export.scope = .selection }
                chrome.isShowingExport = true
            }
        }
        .padding(.horizontal, 14)
    }

    /// "Hoàn tác" / "Làm lại" / "Đặt lại" (2026-09-22, user request) — every
    /// commit is an undo point (`EditorModel.commitEditState()`'s own doc
    /// comment says why), so this covers a slider release, a preset apply, a
    /// paste, not only a brush stroke. "Đặt lại" is
    /// ``EditorModel/resetPhoto()``.
    ///
    /// Text next to every icon, not just a tooltip — the same fix the far
    /// rail and the preset panel already got, for the same reason: *"sao tao
    /// biết cái nào là chức năng nào?"*.
    static let comparesKey = "macEditor.comparesSideBySide"
    @AppStorage(Self.comparesKey) private var comparesSideBySide = true
    /// Falls back to `false` by itself when the press is cancelled.
    @GestureState private var isPressingOriginal = false

    private var compareButtons: some View {
        HStack(spacing: 4) {
            compareLabel("Xem gốc", "eye", isOn: model.beforeAfter.isHoldingOriginal)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isPressingOriginal) { _, pressing, _ in pressing = true })
                .onChange(of: isPressingOriginal) { _, pressing in
                    model.beforeAfter.holdOriginal(pressing && model.activeShot != nil)
                }
                .help("Giữ để xem ảnh gốc, thả ra để về ảnh đang sửa. Phím \\, hoặc đè chuột lên ảnh")
                .accessibilityAddTraits(.isButton)
            Button {
                comparesSideBySide.toggle()
            } label: {
                compareLabel("Hai khung", "rectangle.split.2x1", isOn: comparesSideBySide)
            }
            .buttonStyle(.plain)
            .help("Một khung lớn, hoặc Trước và Sau cạnh nhau. Phím Y")
            .accessibilityAddTraits(comparesSideBySide ? .isSelected : [])
        }
        .fixedSize()
        .disabled(model.activeShot == nil)
        .opacity(model.activeShot == nil ? RPTheme.lockedOpacity : 1)
    }

    private func compareLabel(_ title: String, _ systemImage: String, isOn: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).font(.system(size: 12))
            Text(title).font(RPTheme.text(12))
        }
        .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textSecondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .rpSelected(isOn, in: RoundedRectangle(cornerRadius: 6), idle: RPTheme.fillNeutralSoft)
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }

    private func historyButtons(isTight: Bool) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(RPTheme.hairlineStrong).frame(width: 1, height: 18)
                .padding(.horizontal, 4)
            historyButton(title: "Hoàn tác", isTight: isTight, systemImage: "arrow.uturn.backward", isEnabled: model.canUndo) {
                Task { await model.undo() }
            }
            historyButton(title: "Làm lại", isTight: isTight, systemImage: "arrow.uturn.forward", isEnabled: model.canRedo) {
                Task { await model.redo() }
            }
            historyButton(
                title: "Đặt lại", isTight: isTight, systemImage: "arrow.counterclockwise",
                help: "Đưa ảnh về như lúc mới nhập: màu, khung cắt, vết tẩy và nét cọ đều bỏ. ⌘Z để lấy lại",
                isEnabled: model.canResetPhoto
            ) {
                chrome.pickedRetouch = nil
                chrome.cropAspect = .original
                model.resetPhoto()
            }
        }
    }

    private func historyButton(
        title: String, isTight: Bool, systemImage: String, help: String? = nil, isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 12))
                if !isTight { Text(title).font(RPTheme.text(12)).fixedSize() }
            }
            .foregroundStyle(RPTheme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RPTheme.fillNeutralSoft, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .help(help ?? title)
        .accessibilityLabel(title)
    }
}
