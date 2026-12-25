import Foundation
import Observation
import RPCore
import RPEngine

/// The purely-visual state of the shell: which tab, which slider group, which
/// filter, which export options.
///
/// Deliberately **separate from ``EditorModel``** and never written to disk.
/// `EditorModel` owns the project and the `EditState`; everything here is
/// "where the user is looking", which must not end up in `edits/<id>.json` or in
/// a `Preset` (docs/design/SPEC.md cross-cutting rule 1: *"Do not invent new
/// EditState fields"*).
///
/// Two things this type does **not** own, because they already have a home:
///
/// * the **face selection** — that is `EditState.perImage["selectedFace"]`
///   through `EditorModel.selectFace` (ADR-0013), and the "Đồng bộ" toggle in
///   the mockup is exactly the presence or absence of that key
///   (`EditorModel.isSyncingAllFaces`);
/// * **before/after** — `EditorModel.beforeAfter`.
@MainActor
@Observable
public final class EditorChrome {

    /// The toolbar's "Thư viện" / "Chỉnh sửa" switcher (screens 2c ⇄ 1b) and,
    /// on the phone, the library screen (2a) ⇄ the editor (1a).
    public enum Tab: String, CaseIterable, Hashable, Sendable {
        case library
        case edit

        public var title: String {
            switch self {
            case .library: "Thư viện"
            case .edit: "Chỉnh sửa"
            }
        }
    }

    /// The macOS toolbar's three tool icons. `pan` and — since Phase 5 M2
    /// (docs/PLAN.md, docs/ADR-0028) — `heal` ("Tẩy vết": click to add or remove
    /// a spot) work; `brush` is still planned, so it is shown inert rather than
    /// hidden — the same rule as the locked slider groups.
    ///
    /// **Undo used to be a fourth case here and never worked** — a mode you
    /// "selected" like pan/heal/brush, which is the wrong shape for it: undo
    /// is a momentary action, not a persistent tool, and picking it did
    /// nothing. It moved out to its own button
    /// (``EditorToolbar/historyButtons``) once it had a real implementation
    /// to call (2026-09-22, user request — see `EditorModel.undo()`).
    public enum MacTool: String, CaseIterable, Hashable, Sendable {
        case pan, crop, heal, whitePicker, brush

        public var title: String {
            switch self {
            case .pan: "Bàn tay"
            case .crop: "Cắt & xoay"
            case .heal: "Tẩy vết"
            case .whitePicker: "Chấm điểm trắng"
            case .brush: "Cọ"
            }
        }

        public var systemImage: String {
            switch self {
            case .pan: "hand.raised"
            case .crop: "crop.rotate"
            case .heal: "eraser"
            case .whitePicker: "eyedropper"
            case .brush: "paintbrush"
            }
        }

        /// `true` for the tools that have no implementation yet.
        public var isPlanned: Bool { self == .brush }

        /// `true` for the tools a click on the photo belongs to.
        public var takesClicks: Bool { self == .heal || self == .whitePicker || self == .crop }
    }

    /// The library's filter pill row (2a) and the macOS sidebar chips (2c).
    public enum LibraryFilter: String, CaseIterable, Hashable, Sendable {
        case all, edited, raw

        public var title: String {
            switch self {
            case .all: "Tất cả"
            case .edited: "Đã chỉnh"
            case .raw: "RAW"
            }
        }
    }

    /// Leaving the editor puts the brush away: a mode that survived a trip to
    /// the library would come back armed over a different photo, whose session
    /// is a different object (``isBrushing``). One place rather than at every
    /// call site that moves the tab.
    public var tab: Tab = .library {
        didSet {
            if tab != .edit {
                disarmBrush()
                if macTool.takesClicks { macTool = .pan }
            }
        }
    }
    /// Which slider group the sheet / panel / rail is showing.
    public var activeGroupKey: String = SliderPanelLayout.defaultSectionKey {
        didSet { if activeGroupKey != oldValue { disarmPanelBrushes() } }
    }
    /// The toolbar tool. Picking "Tẩy vết" puts the mask brush away: both take
    /// over a click on the canvas, and two armed modes would leave the user
    /// guessing which one a click goes to (the same rule ``selectRailItem(_:)``
    /// applies between the brush and the preset panel).
    public var macTool: MacTool = .pan {
        didSet {
            if macTool.takesClicks {
                isBrushing = false
                disarmPanelBrushes()
            }
            // These also take the panel slot.
            if macTool == .crop || macTool == .heal { presetLibrary = nil }
            if macTool != .heal { forgetRetouching() }
        }
    }
    /// The shape the crop rectangle keeps while it is dragged.
    var cropAspect: CropAspect = .original
    /// "Tẩy vết" brush radius as a fraction of the image's long side
    /// (``RPEngine/BlemishSpot``'s unit), or `nil` for "the default for this
    /// photo" — derived from the face width when there is a face
    /// (``BlemishBrush/defaultRadius(faceWidths:imageSize:)``). Chrome, not
    /// document: it is how big the *next* spot will be, not part of any spot.
    /// `[` / `]` set it.
    public var healRadius: Double?
    /// The same for "Tóc con", whose brush is many times wider.
    var hairRadius: Double?
    /// "Cả chùm" instead of "Sợi lẻ" (docs/ADR-0060).
    var hairTakesAll = false
    /// What the next stroke of "Tẩy vết" does, and its edge and strength, 0...1
    /// (docs/ADR-0053).
    var retouchMode = RetouchMode.remove {
        didSet {
            if !retouchMode.picksSource { retouchAnchor = nil }
            if retouchMode != oldValue {
                retouchMessage = nil
                retouchTap = .none
            }
        }
    }
    var retouchFeather = RetouchStroke.defaultFeather
    var retouchOpacity = 1.0
    /// The stroke whose source shows: the last one painted, or one picked with ⌘.
    var pickedRetouch: Int? {
        didSet {
            if pickedRetouch != oldValue { triedSources = [] }
            changesPickedRetouch = false
        }
    }
    /// Whether kind, size, edge and strength belong to ``pickedRetouch``. Only when it
    /// was picked with ⌘; right after painting they are the next stroke's.
    private(set) var changesPickedRetouch = false
    func pickRetouch(_ index: Int?) {
        pickedRetouch = index
        changesPickedRetouch = index != nil
    }
    /// Where ⌥-click said to take the picture from, a long-side fraction. Every
    /// stroke of Vá starts there.
    var retouchAnchor: CGPoint? {
        didSet { retouchAnchorWay = nil }
    }
    /// From the painted place to its source, set by the first stroke of Sao chép after
    /// ⌥-click: those that follow go on with the same picture.
    var retouchAnchorWay: CGVector?
    var retouchMessage: String?
    /// What the next press is for, as if ⌥ or ⌘ were down: the phone's panel sets it
    /// (docs/ADR-0054). Good for one press.
    var retouchTap = RetouchPress.Key.none
    @ObservationIgnored var triedSources: [CGVector] = []
    public var libraryFilter: LibraryFilter = .all
    /// The macOS sidebar's "★ 3+" chip.
    public var showsThreeStarsAndUp = false
    /// The macOS sidebar's flag chips; `nil` shows every photo.
    public var flagFilter: ShotFlag?
    public var isShowingExport = false
    public var export = ExportOptions()
    /// The export folder picked before that is not there now, for the line the
    /// dialog shows under its folder row (`ExportFolderMemory`).
    var missingExportFolderName: String?
    /// Tab, as in Lightroom: the panels on both sides away, the photo on the
    /// whole window (docs/ADR-0041).
    var hidesSidePanels = false
    /// The phone's sheet of sliders over its bottom row. Shut, the photo has the
    /// screen (docs/ADR-0054).
    var isPhoneSheetOpen = false {
        didSet {
            guard !isPhoneSheetOpen, oldValue else { return }
            disarmBrush()
            if macTool == .whitePicker { macTool = .pan }
            presetLibrary = nil
        }
    }

    /// A tap in the phone's bottom row: opens the item's sheet, or shuts it when it is
    /// the one that is open.
    func selectPhoneItem(_ item: RailItemDescriptor) {
        guard !item.isLocked else { return }
        if isPhoneItemActive(item) {
            isPhoneSheetOpen = false
        } else {
            // The row does not come back to a brush put away with the sheet.
            if !isRailItemActive(item) { selectRailItem(item) }
            isPhoneSheetOpen = true
        }
    }

    func isPhoneItemActive(_ item: RailItemDescriptor) -> Bool {
        isPhoneSheetOpen && isRailItemActive(item)
    }

    /// Which half of the preset library is on screen, or `nil` when it is not
    /// (docs/PLAN.md §Phase 3). Like every other property here it is pure
    /// chrome: the library writes through ``EditorModel``, and closing it
    /// changes nothing on disk.
    public var presetLibrary: PresetLibraryKind? {
        didSet { if presetLibrary != nil { disarmPanelBrushes() } }
    }

    /// `true` while "Cọ mask thủ công" is armed (docs/PLAN.md §6.1,
    /// docs/ADR-0019): the brush bar is on screen and a drag on the canvas
    /// paints the mask instead of panning the picture.
    ///
    /// A *mode*, which is why it is a boolean here rather than a value in
    /// ``activeGroupKey``. Leaving the editor turns it off (see ``tab``); so
    /// does picking a different rail item (2026-09-22 — a user reported the
    /// brush and a slider group both showing active in the rail at once as a
    /// bug, which is what letting the two coexist necessarily looked like). To
    /// paint for a different group now, arm the brush again after switching —
    /// see ``selectRailItem(_:)``.
    public var isBrushing = false {
        didSet { if isBrushing { disarmPanelBrushes() } }
    }
    /// "Thêm vùng da" / "Bớt vùng da" while one of them is armed
    /// (docs/ADR-0039). Unlike ``isBrushing`` it leaves its panel open.
    public var skinBrush: BrushMode? {
        didSet {
            guard skinBrush != nil else { return }
            isBrushing = false
            skinPaint = nil
            if macTool.takesClicks { macTool = .pan }
        }
    }
    /// The size of that brush; its mode is ``skinBrush``.
    public var skinBrushSettings = ManualMaskBrushSettings(size: 20, hardness: 60)
    /// "Hiện vùng da".
    public var showsSkinArea = false

    /// The brush of "Cọ da" that is armed (docs/ADR-0040), one of
    /// ``RPCore/ManualMaskStroke/Target/retouching``.
    public var skinPaint: ManualMaskStroke.Target? {
        didSet {
            guard skinPaint != nil else { return }
            isBrushing = false
            skinBrush = nil
            if macTool.takesClicks { macTool = .pan }
        }
    }
    /// Shared by those brushes. `flow` is what one pass adds.
    public var skinPaintSettings = ManualMaskBrushSettings(size: 14, hardness: 20, flow: 30)
    /// A pass that adds nothing would look like a broken brush.
    public static let skinPaintFlow = 5.0...100.0
    /// "Hiện chỗ đã tô".
    public var showsSkinPaint = false
    /// The brush whose strokes the canvas shows in red.
    public var tintedSkinPaint: ManualMaskStroke.Target? { showsSkinPaint ? skinPaint : nil }

    /// `true` while a drag on the canvas paints, whatever it paints.
    public var isPainting: Bool { isBrushing || skinBrush != nil || skinPaint != nil }
    /// The settings of the brush in hand.
    public var brushInHand: ManualMaskBrushSettings {
        skinPaint != nil ? skinPaintSettings : skinBrush != nil ? skinBrushSettings : brush
    }

    /// The brushes that belong to an open panel and go with it.
    private func disarmPanelBrushes() {
        skinBrush = nil
        skinPaint = nil
    }
    /// `true` while the canvas shows the skin area in red: only next to the
    /// switch that turns it off.
    public var tintsSkin: Bool {
        (showsSkinArea || skinBrush != nil) && activeSection.showsSkinArea && !isBrushing
            && presetLibrary == nil && macTool != .crop && skinPaint == nil
    }
    /// "Hiện vùng trang điểm" (docs/ADR-0059).
    public var showsMakeupArea = false
    /// `true` while the canvas shows it, like ``tintsSkin``.
    public var tintsMakeup: Bool {
        showsMakeupArea && activeSection.key == EditState.SectionKey.makeup && !isBrushing
            && presetLibrary == nil && macTool != .crop
    }
    /// Size / hardness / flow / add-or-erase. Chrome, not document —
    /// ``ManualMaskBrushSettings`` says why at length.
    public var brush = ManualMaskBrushSettings()

    /// The row in the brush bar's "layers" list (one row per finished stroke,
    /// oldest first — user's request, 2026-09-21: "giống Lightroom") the user is
    /// hovering (Mac) or has tapped (phone), or `nil` for none.
    ///
    /// This is the **only** thing that puts the green tint back on screen once
    /// a stroke has ended: painting shows it live (the canvas drives that off
    /// its own in-flight-stroke state, not this), and it goes away the instant
    /// the finger lifts. Adjusting a slider afterward must never bring it back
    /// on its own — the tint is opaque paint sitting on top of the one thing a
    /// "how strong is this" judgement needs to see, the real pixels — so the
    /// only way to see a past stroke's extent again is to deliberately ask for
    /// it from the list.
    public var previewedMaskStrokeIndex: Int?

    public init() {}

    public var activeSection: SliderSectionDescriptor {
        SliderPanelLayout.section(forKey: activeGroupKey)
            ?? SliderPanelLayout.sections[0]
    }

    /// What the panel's scroll view shows. A new one starts at the top: the brush opened
    /// half-way down, its "Vẽ" and "Xoá" out of sight, when the panel before it had been
    /// scrolled.
    var panelScrollID: String { isBrushing ? "brush" : activeGroupKey }

    /// Selecting a locked group does nothing — the tab stays where it was
    /// (docs/design/SPEC.md: *"tap does nothing … must not crash/switch"*).
    public func selectGroup(_ key: String) {
        guard let section = SliderPanelLayout.section(forKey: key), !section.isLocked else {
            return
        }
        activeGroupKey = key
    }

    /// Tapping a rail item (docs/design/SPEC.md §Turn 3). An item with no
    /// section and no screen behind it does **nothing at all** — it does not
    /// clear the selection and does not switch the panel — and an item pointing
    /// at a locked section is stopped by ``selectGroup(_:)`` for the same
    /// reason, so the view layer needs no conditional of its own.
    ///
    /// An item that opens a screen ("Preset" → the preset library) takes over
    /// the panel slot, the same way the brush takes over the canvas: the two
    /// are mutually exclusive with each other and with a slider group, so
    /// exactly one is ever "the open panel" — never two rail items lit up at
    /// once. `activeGroupKey` itself is untouched either way, so closing the
    /// library or putting the brush away puts the user back on the slider
    /// group they were using, not on some default.
    ///
    /// A **locked** item does nothing at all, including a locked presentation:
    /// with `RPEngineFeatureFlags.manualMask` off there is no session to paint
    /// into, so arming the brush would put a bar on screen over a canvas that
    /// cannot take a stroke (docs/design/SPEC.md: *"tap does nothing … must not
    /// crash/switch"*). The views already disable the button; this is the same
    /// rule stated where it can be tested.
    ///
    /// A **parent** ("Mặt", "Cơ thể") has no panel of its own, so — once past the
    /// lock guard above — it forwards to ``RailItemDescriptor/defaultChild``, the
    /// first child that works.
    public func selectRailItem(_ item: RailItemDescriptor) {
        guard !item.isLocked else { return }
        if let child = item.defaultChild { return selectRailItem(child) }
        // These hold the panel slot too, so any rail item closes them.
        if macTool == .crop || macTool == .heal { macTool = .pan }
        switch item.presentation {
        case .presetLibrary(let kind):
            // Exclusive with the brush, the same reason the brush branch below
            // is exclusive with this: two rail items lit up at once (the bug a
            // user reported 2026-09-22 — brush *and* "Màu" both active) read as
            // "which one is actually on?", so at most one mode is ever live.
            isBrushing = false
            presetLibrary = kind
        case .manualMaskBrush:
            // A second tap puts the brush away, the same "tap it again to undo
            // it" rule the face chips and the filmstrip's ratings follow.
            presetLibrary = nil
            isBrushing.toggle()
            // Exclusive with "Tẩy vết" for the reason on ``macTool``.
            if isBrushing, macTool.takesClicks { macTool = .pan }
        case nil:
            isBrushing = false
            presetLibrary = nil
            if let key = item.sectionKey { selectGroup(key) }
        }
    }

    /// The body part whose sub-features belong in the panel's second-level strip
    /// right now, or `nil` when the open panel is a top-level leaf's (Trang
    /// điểm, Tóc, Màu).
    ///
    /// Derived from ``activeGroupKey``, not stored: one piece of state, so the
    /// strip and the panel cannot disagree about where the user is. `nil` too while
    /// the mask brush has the panel: the strip belongs to the panel before it.
    public var activeRailParent: RailItemDescriptor? {
        isBrushing ? nil : RailLayout.parent(ofPanelKey: activeGroupKey)
    }

    /// `true` when the rail should draw `item` as the current one.
    ///
    /// Not simply `item.sectionKey == activeGroupKey` any more: a parent has no
    /// section of its own (it is active when any of its children's panels are
    /// open, via ``RailItemDescriptor/opensPanel(_:)``) and the brush is a mode
    /// with no section at all, so the rail has to ask the mode directly. Both
    /// shells call this rather than each working it out, so the phone row and
    /// the Mac rail cannot disagree about what is active.
    public func isRailItemActive(_ item: RailItemDescriptor) -> Bool {
        if case .manualMaskBrush = item.presentation { return isBrushing }
        if case .presetLibrary = item.presentation { return presetLibrary != nil }
        // A slider group cannot be "the open panel" while the brush, the preset
        // panel or a tool has taken the panel slot over — see ``selectRailItem``.
        guard !isBrushing, presetLibrary == nil, macTool != .crop, macTool != .heal else {
            return false
        }
        return item.opensPanel(activeGroupKey)
    }

    /// Puts the brush away. Called when the editor closes or another screen
    /// takes over the canvas, so a mode cannot outlive the picture it was armed
    /// on.
    public func disarmBrush() {
        isBrushing = false
        disarmPanelBrushes()
        previewedMaskStrokeIndex = nil
    }

}

/// The choices in the export sheet (2b) and the export dialog (2d).
///
/// ``ExportOptions/engineSettings`` turns the pills into what
/// `RPEngine.ExportRenderer` takes; ``ExportController`` runs them through
/// ``BatchQueue`` for ``scope``'s photos.
public struct ExportOptions: Hashable, Sendable {
    public enum Format: String, CaseIterable, Hashable, Sendable {
        case jpeg, heif, tiff
        public var title: String {
            switch self {
            case .jpeg: "JPEG"
            case .heif: "HEIF"
            case .tiff: "TIFF"
            }
        }
    }

    public enum Quality: Int, CaseIterable, Hashable, Sendable {
        case low = 80, standard = 92, maximum = 100
        public var title: String { "\(rawValue)" }
    }

    public enum Size: String, CaseIterable, Hashable, Sendable {
        case original, long4000, long2048, long1080
        public var title: String {
            switch self {
            case .original: "Gốc"
            case .long4000: "4000px"
            case .long2048: "2048px"
            case .long1080: "1080px"
            }
        }
    }

    /// Output sharpening, after the resize. The number is
    /// ``RPEngine/ExportSettings/sharpen``.
    public enum Sharpen: Int, CaseIterable, Hashable, Sendable {
        case off = 0, light = 30, medium = 60, strong = 100
        public var title: String {
            switch self {
            case .off: "Tắt"
            case .light: "Nhẹ"
            case .medium: "Vừa"
            case .strong: "Mạnh"
            }
        }
    }

    public enum ColorSpace: String, CaseIterable, Hashable, Sendable {
        case sRGB, displayP3
        public var title: String {
            switch self {
            case .sRGB: "sRGB"
            case .displayP3: "Display P3"
            }
        }
    }

    public var format: Format = .jpeg
    public var quality: Quality = .standard
    public var size: Size = .original
    public var sharpen: Sharpen = .off
    public var colorSpace: ColorSpace = .sRGB
    /// Which photos the button exports: the filmstrip selection (the open
    /// photo alone unless more are selected) or the whole project.
    public var scope: ExportScope = .selection
    /// A photo exported before and changed since: keep both files or overwrite.
    public var repeatPolicy: ExportRepeatPolicy = .keepBoth
    /// The macOS dialog's destination folder row, brought back on the next
    /// launch (`ExportFolderMemory`). `nil` until the user picks one, in which
    /// case the export lands in
    /// ``ExportDestination/defaultDirectory(fileManager:)``.
    public var destinationFolder: URL?

    public init() {}

    /// What the folder row shows — **the folder that will actually be written
    /// to**, not a placeholder.
    ///
    /// It used to read `~/Pictures/RetouchPro`, which was the mockup's caption
    /// and never a path this app can write: both builds are sandboxed without
    /// the pictures entitlement. See ``ExportDestination``.
    public var destinationDisplayPath: String {
        ExportDestination.displayPath(destinationFolder)
    }
}
