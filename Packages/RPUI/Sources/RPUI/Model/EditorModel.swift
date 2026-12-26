import CoreGraphics
import Foundation
import OSLog
import Observation
import RPCore
import RPEngine

/// Everything one open project needs on screen, and the **only** thing in RPUI
/// that writes to disk.
///
/// Ownership follows docs/ADR-0003 §12 rather than inventing a second model:
/// the authoritative `Project` lives in RPCore's `ProjectSession` actor, every
/// mutation goes through `withProject`, and this class keeps a `project`
/// snapshot for SwiftUI to observe. That means the Phase 1 item 3 importers
/// (`FolderWatcher`, `MTPCameraImporter`), which take a `ProjectMutating` and
/// run on their own schedule, can be pointed at ``session`` — or at `self`,
/// since this type conforms too — and cannot race the UI's edits. RPUI does
/// not link RPImport to say that: `ProjectMutating` is an RPCore type, and the
/// app target is what owns the importers.
///
/// It is `@MainActor` and `@Observable`, but every method that matters is
/// testable without SwiftUI: nothing here touches a view.
@MainActor
@Observable
public final class EditorModel {
    /// Snapshot of the project. Read-only to the UI; write through the methods
    /// below so the actor and the disk stay in step.
    public private(set) var project: Project
    public private(set) var presets: [Preset] = []
    /// `EditState` of the active shot, loaded from `edits/<id>.json`.
    /// Phase 2's sliders mutate this; Phase 1 only reads it.
    public private(set) var activeEditState: EditState = EditState()
    /// The active shot's brush strokes, oldest first, normalised to the frame
    /// — the brush **document** (`edits/<id>.strokes.json`, docs/ADR-0019
    /// addendum 2026-09-23). The canvas's `ManualMaskSession` is rasterised
    /// from this; undo/redo/"Xoá mask" change this and push it to the canvas.
    public private(set) var activeStrokes: [ManualMaskStroke] = []

    /// The filmstrip's selection. Every change schedules a (debounced)
    /// `session.json` write — see ``scheduleSessionPositionSave()``.
    public var selection = FilmstripSelection() {
        didSet { if selection != oldValue { scheduleSessionPositionSave() } }
    }
    /// The canvas zoom / pan. Mutated per frame during a pinch or scroll, which
    /// is exactly why the `session.json` write it triggers is debounced rather
    /// than immediate.
    public var viewport = CanvasViewport() {
        didSet { if viewport != oldValue { scheduleSessionPositionSave() } }
    }
    public var beforeAfter = BeforeAfterState()

    // MARK: Session position storage (`EditorModel+SessionPosition.swift`)

    /// The "Thư viện" / "Chỉnh sửa" tab `session.json` said was showing when
    /// the project was last left, for `EditorView` to start on. `nil` when the
    /// project has no session yet.
    public internal(set) var restoredTab: EditorChrome.Tab?
    /// The tab currently showing, as last reported by the view
    /// (``noteTab(_:)``); written into `session.json`.
    @ObservationIgnored var sessionTab: EditorChrome.Tab?
    /// The pending debounced `session.json` write, if any.
    @ObservationIgnored var sessionSaveTask: Task<Void, Never>?
    /// When the session position last changed — the debounce measures from it.
    @ObservationIgnored var lastSessionChange: ContinuousClock.Instant?
    /// Set while ``restoreSessionPosition()`` applies what it read, so applying
    /// it does not schedule a write of the same thing straight back.
    @ObservationIgnored var isRestoringSession = false
    /// True while ``mutate(_:)`` has a write in flight, for a progress
    /// indicator.
    ///
    /// **Not a lock, and nothing gates on it.** Two fast taps on a star do
    /// issue two `mutate` calls, and that is safe: both go through the
    /// `ProjectSession` actor, so they are serialised and the second one's
    /// save wins. It also cannot be used as a lock — with two writes in flight
    /// the first one to finish clears the flag while the second is still
    /// running.
    public private(set) var isWriting = false
    /// Last thing that went wrong, for a banner. Cleared by ``dismissError()``.
    public private(set) var lastErrorMessage: String?

    /// The **settings clipboard** — "sao chép thiết lập" from one shot, "dán"
    /// onto the batch selection (`EditorModel+CopySettings.swift`).
    ///
    /// In memory only and deliberately not a `Preset` in the library: the user
    /// asked to copy one photo's look onto a few others, not to name and keep it,
    /// so nothing here ever reaches `presets/`. Lives on the class rather than in
    /// the extension because an extension cannot store; `internal(set)` so that
    /// the one file that owns the feature is the only writer.
    public internal(set) var copiedSettings: CopiedSettings?
    /// True while a paste is writing. Unlike ``isWriting`` this **is** a guard:
    /// a second paste started mid-batch would interleave writes to the same
    /// `edits/<id>.json` files, so ``pasteCopiedSettings(to:)`` refuses.
    public internal(set) var isPastingSettings = false
    /// "Khớp màu" (`EditorModel+Light`): the photo the others are matched to.
    public internal(set) var colorReferenceID: ShotID?
    public var colorAnchor: ColorAnchor = .frame
    /// Photos measured so far, while a white balance / match batch runs.
    public internal(set) var lightProgress: LightProgress?
    /// What the last white balance / match action did.
    public internal(set) var lightMessage: String?
    /// How the last "Bật hồ sơ cho N ảnh" went.
    public internal(set) var lensMessage: String?
    /// "Mụn" (`EditorModel+AutoBlemish`): photos searched so far.
    public internal(set) var blemishProgress: LightProgress?
    /// What the last search found.
    public internal(set) var blemishMessage: String?
    /// "Tự động" (`EditorModel+Auto`): photos worked on so far.
    public internal(set) var autoProgress: LightProgress?
    /// Red rings over what "Mụn" healed, while its panel is open. Screen only.
    public var showsBlemishMarks = true
    /// Result of the last copy, paste or sync, for the filmstrip's status line. It
    /// goes by itself after ``settingsMessageLifetime``; one that reports a failure
    /// stays until the next.
    public internal(set) var lastSettingsMessage: String? {
        didSet {
            settingsMessageTimer?.cancel()
            guard let message = lastSettingsMessage, !message.hasPrefix("Không ghi được"),
                !message.hasPrefix("Không chép được")
            else { return }
            let lifetime = settingsMessageLifetime
            settingsMessageTimer = Task { [weak self] in
                try? await Task.sleep(for: lifetime)
                guard !Task.isCancelled else { return }
                self?.lastSettingsMessage = nil
            }
        }
    }
    @ObservationIgnored var settingsMessageLifetime: Duration = .seconds(6)
    @ObservationIgnored private var settingsMessageTimer: Task<Void, Never>?

    /// True while an import is running, for a progress indicator and to keep the
    /// import controls from being tapped twice.
    public private(set) var isImporting = false
    /// `ImportReport.summary` of the last import, for the status line. Cleared by
    /// ``dismissImportMessage()``. `internal(set)` (not `private`) so
    /// `EditorModel+ImportXMP.swift` can report its own outcome the way
    /// ``lastSettingsMessage`` already lets `EditorModel+CopySettings.swift`.
    public internal(set) var lastImportMessage: String?

    /// The last preset picked in the library. Read ``presetApply`` instead: it
    /// answers only while this still belongs to the photo on the canvas.
    var presetSession: PresetIntensityPreview?
    /// What "Áp cho N ảnh" replaced on each photo while the preset panel is open.
    @ObservationIgnored var presetBatchBaselines: [ShotID: EditChange] = [:]
    /// Batch actions that can be taken back / done again (`EditorModel+BatchUndo`).
    var batchUndoStack: [BatchEditRecord] = []
    var batchRedoStack: [BatchEditRecord] = []
    /// The last shortcut key still being carried out (`EditorKeys`).
    @ObservationIgnored var keyTask: Task<Void, Never>?

    /// The render seam (docs/ADR-0004 §2), used for the **original** side of the
    /// canvas and for filmstrip thumbnails.
    ///
    /// It stays `PassthroughPreviewRenderer` on purpose now that the live
    /// preview exists: "decode the file under `originals/` and ignore
    /// `EditState`" is *exactly* what the before/after "before" side and a
    /// thumbnail want. Making it apply edits instead would re-decode and
    /// re-render every thumbnail on every slider tick — `PreviewImageCache` keys
    /// on the `EditState` fingerprint as soon as `appliesEditState` is true.
    /// The edited pixels come from ``live`` (docs/ADR-0013).
    public let renderer: any PreviewRendering

    /// The GPU canvas. `nil` on a machine with no Metal device, or when the
    /// render graph refuses to build — the canvas then falls back to the decoded
    /// original and says so.
    public let live: LivePreviewController?
    /// Serialised project ownership (ADR-0003 §12).
    public let session: ProjectSession
    /// The same bundle the session writes to.
    ///
    /// Held here rather than read from `session.store`, because an actor's
    /// stored properties are isolated under Swift 6 and the views need paths
    /// synchronously. That is safe precisely because `ProjectStore` is a
    /// *value* holding a URL and a writer (ADR-0002 §10): two equal stores are
    /// interchangeable, and mutations still go through the session.
    public let store: ProjectStore

    /// The import seam (docs/ADR-0014). `nil` on a build that wires no
    /// importer — the import controls are then hidden rather than failing when
    /// tapped, which is what ``canImport`` is for.
    public let importer: (any ShotImporting)?

    public init(
        session: ProjectSession,
        store: ProjectStore,
        project: Project,
        renderer: any PreviewRendering = PassthroughPreviewRenderer(),
        live: LivePreviewController? = nil,
        importer: (any ShotImporting)? = nil
    ) {
        self.session = session
        self.store = store
        self.project = project
        self.renderer = renderer
        self.live = live
        self.importer = importer
        ColorTables.register(store.colorTablesURL)
        selection.synchronize(with: project.shots)
    }

    /// Opens a `.rpproj` bundle, running ADR-0002 §9 reconciliation: shots
    /// whose original is gone are kept, orphans in `originals/` are adopted and
    /// — only if there were any — persisted.
    public static func open(
        bundleURL: URL,
        renderer: any PreviewRendering = PassthroughPreviewRenderer(),
        live: LivePreviewController? = nil,
        importer: (any ShotImporting)? = nil
    ) async throws -> EditorModel {
        let opened = try await Task.detached { () -> (ProjectStore, Project) in
            let store = ProjectStore(bundleURL: bundleURL)
            let result = try store.load()
            var project = result.project
            if !result.report.adoptedOriginals.isEmpty {
                project = try store.save(project, touchingModifiedAt: Date())
            }
            return (store, project)
        }.value

        let session = ProjectSession(store: opened.0, project: opened.1)
        let model = EditorModel(
            session: session, store: opened.0, project: opened.1, renderer: renderer, live: live,
            importer: importer)
        await model.restoreSessionPosition()
        await model.loadActiveEditState()
        await model.reloadPresets()
        // Before anything is drawn: the session may reopen on the editor, whose
        // filmstrip shows the edited pictures too.
        await model.refreshEditedIndex()
        #if os(iOS)
            model.openRAWsAhead()
        #endif
        Task { await model.repairRAWSizes() }
        return model
    }

    /// The first RAW file of a camera after a launch takes iOS 5 to 10 s to open: it waits for a
    /// profile from Apple (docs/ADR-0055). Better while the library is looked at than when a
    /// photo is tapped.
    private func openRAWsAhead() {
        guard RPEngineFeatureFlags.rawDevelopment else { return }
        var seen: Set<String> = []
        let urls = project.shots.filter {
            ShotDisplay.isRaw($0) && seen.insert($0.capture.cameraModel ?? "").inserted
        }.map { store.originalURL(for: $0) }
        for url in urls.prefix(4) {
            Task.detached(priority: .utility) { _ = ImageDecoder.rawSize(of: url) }
        }
    }

    /// Photos imported on an iPhone before 2026-12-24 carry the size of the camera's
    /// small JPEG inside the RAW file. No camera makes RAW files that small.
    func repairRAWSizes() async {
        let suspects = project.shots.filter {
            ShotDisplay.isRaw($0)
                && (1..<2600).contains(max($0.capture.pixelWidth ?? 0, $0.capture.pixelHeight ?? 0))
        }.map { ($0.id, store.originalURL(for: $0), $0.capture.pixelWidth ?? 0) }
        guard !suspects.isEmpty else { return }
        let sizes = await Task.detached(priority: .utility) {
            suspects.compactMap { id, url, width -> (ShotID, CGSize)? in
                guard let size = autoreleasepool(invoking: { ImageDecoder.rawSize(of: url) }),
                    Int(size.width) > width
                else { return nil }
                return (id, size)
            }
        }.value
        guard !sizes.isEmpty else { return }
        await mutate { project, store in
            for (id, size) in sizes {
                project.updateShot(id: id) {
                    $0.capture.pixelWidth = Int(size.width.rounded())
                    $0.capture.pixelHeight = Int(size.height.rounded())
                }
            }
            try store.save(project)
        }
    }

    // MARK: - Derived state

    public var shots: [Shot] { project.shots }

    public var activeShot: Shot? { selection.activeShot(in: project.shots) }

    /// Absolute URL of the active shot's file under `originals/`.
    public var activeOriginalURL: URL? {
        activeShot.map { store.originalURL(for: $0) }
    }

    public func originalURL(for shot: Shot) -> URL {
        store.originalURL(for: shot)
    }

    /// Cached preview if RPEngine has written one, otherwise the original.
    ///
    /// **Placeholder.** `previews/` is written by nobody yet (ADR-0002
    /// §Consequences), so today this is always the original file, decoded by
    /// `ImageDecoder`. When RPEngine's PreviewRenderer starts writing previews
    /// this starts preferring them, and the call sites do not change.
    public func thumbnailURL(for shot: Shot) -> URL {
        if let preview = shot.previewRelativePath {
            let url = store.url(forRelativePath: preview)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return store.originalURL(for: shot)
    }

    /// The two requests the canvas needs: the current edit and the untouched
    /// original. With a passthrough renderer they produce identical pixels;
    /// see ``BeforeAfterState``.
    public func previewRequest(maxPixelSize: Int) -> PreviewRequest? {
        guard let url = activeOriginalURL else { return nil }
        return PreviewRequest(
            originalURL: url, editState: activeEditState, maxPixelSize: maxPixelSize)
    }

    // MARK: - Selection

    /// Every shot change writes the outgoing shot's edits first: a drag that was
    /// never committed (the pointer was released outside the control, or the
    /// user hit ↓ mid-drag) must not be lost by leaving the shot.
    public func select(shotID: ShotID?) async {
        await commitEditState()
        selection.select(shotID, in: project.shots)
        viewport = CanvasViewport()
        await loadActiveEditState()
    }

    public func selectNextShot() async {
        await commitEditState()
        guard selection.selectNext(in: project.shots) else { return }
        viewport = CanvasViewport()
        await loadActiveEditState()
    }

    /// Moves `delta` photos along `visible` (what the grid shows after its
    /// filters), stopping at the ends. When the open photo has just been
    /// filtered out, e.g. by flagging it, this goes on from where it was.
    func selectShot(offsetBy delta: Int, in visible: [Shot]) async {
        guard !visible.isEmpty else { return }
        let target: Int
        if let current = visible.firstIndex(where: { $0.id == activeShot?.id }) {
            target = current + delta
        } else {
            let order = Dictionary(
                uniqueKeysWithValues: project.shots.enumerated().map { ($1.id, $0) })
            let here = activeShot.flatMap { order[$0.id] } ?? -1
            let after = visible.firstIndex { (order[$0.id] ?? 0) > here } ?? visible.count
            target = delta > 0 ? after + delta - 1 : after + delta
        }
        let index = min(max(target, 0), visible.count - 1)
        guard visible[index].id != activeShot?.id else { return }
        await select(shotID: visible[index].id)
    }

    public func selectPreviousShot() async {
        await commitEditState()
        guard selection.selectPrevious(in: project.shots) else { return }
        viewport = CanvasViewport()
        await loadActiveEditState()
    }

    // MARK: - Sliders (Phase 2)

    /// Reads one slider out of the active shot's document.
    public func slider(_ name: String, in section: String) -> Double {
        activeEditState.slider(name, in: section)
    }

    /// Writes one slider and repaints the canvas — **without touching the disk**.
    ///
    /// Dragging a slider produces tens of values a second and every one of them
    /// would be a `write(2)` plus an `fsync`. So the drag mutates memory only,
    /// the GPU repaints from memory, and ``commitEditState()`` writes the file
    /// once when the drag ends (`SwiftUI.Slider`'s `onEditingChanged`). A crash
    /// mid-drag loses the drag, which is the same guarantee every editor gives.
    public func setSlider(_ name: String, in section: String, to value: Double) {
        activeEditState.setSlider(name, in: section, to: value)
        activeEditState.showGroup(hiding: name, in: section)
        if section == EditState.SectionKey.color, EditState.correctionParameters.contains(name) {
            markRAWCorrection()
        }
        live?.update(editState: activeEditState)
    }

    /// The photo's exposure and white balance can go into its RAW development.
    func isRAWDeveloped(_ id: ShotID) -> Bool {
        guard RPEngineFeatureFlags.rawDevelopment, let shot = project.shot(id: id) else { return false }
        let url = originalURL(for: shot)
        return ExportRenderer.isRawExtension(url.pathExtension) && !UnreadableDNG.contains(url)
    }

    /// Decides how the open photo's correction is applied, against what it held
    /// when the edit began (docs/ADR-0033).
    func markRAWCorrection(replacing: Bool = false) {
        guard let id = activeShot?.id, isRAWDeveloped(id) else { return }
        activeEditState = activeEditState.markingRAWCorrection(
            after: lastSavedEditState ?? EditState(), replacing: replacing)
    }

    /// The open photo's own curve; the straight line when it has none.
    public func toneCurve(_ channel: ToneCurve.Channel) -> ToneCurve {
        activeEditState[section: EditState.SectionKey.color].toneCurve(channel) ?? .identity
    }

    /// Memory and GPU preview only, like ``setSlider(_:in:to:)``.
    public func setToneCurve(_ curve: ToneCurve, _ channel: ToneCurve.Channel) {
        var section = activeEditState[section: EditState.SectionKey.color]
        section.setToneCurve(curve, channel)
        activeEditState[section: EditState.SectionKey.color] = section
        activeEditState.showGroup(hiding: channel.rawValue, in: EditState.SectionKey.color)
        live?.update(editState: activeEditState)
    }

    /// Reads one panel switch out of the active shot's document
    /// (``PanelToggleDescriptor``). Absent means off.
    public func isToggleOn(_ name: String, in section: String) -> Bool {
        activeEditState[section: section][name]?.boolValue == true
    }

    /// Flips one panel switch, repaints the canvas and writes the document.
    ///
    /// Unlike ``setSlider(_:in:to:)`` this **does** commit: a switch produces one
    /// value per tap, not tens per second, so there is no drag to coalesce and
    /// nothing to gain by leaving it in memory. Turning it off *removes* the
    /// key, which is the storage rule `EditSection.setSlider`,
    /// `RPEngine.BackgroundLock` and `RPEngine.BodySkinSync` all follow — an
    /// untouched document stays empty.
    public func setToggle(_ name: String, in section: String, to isOn: Bool) {
        var values = activeEditState[section: section]
        values[name] = isOn ? .bool(true) : nil
        activeEditState[section: section] = values
        activeEditState.showGroup(hiding: name, in: section)
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    /// Sets every slider of one **namespace** back to 0 (i.e. removes them).
    public func resetSection(_ section: String) {
        activeEditState[section: section] = EditSection()
        markRAWCorrection()
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    /// "Đặt lại" on one **panel**: only that panel's own sliders go back to 0.
    ///
    /// Not the same as ``resetSection(_:)`` since the 2026-09-18 Mắt / Răng
    /// split — two panels share the `eyesTeeth` namespace, and clearing the
    /// namespace from the Răng panel would silently wipe the three eye sliders
    /// the user never touched there. A locked panel has no control of its own,
    /// so it still clears its namespace.
    ///
    /// A panel's **switches** go back to off here too, and for the same reason
    /// the split exists: "Sửa da" shares the `mask` namespace with "Khoá nền",
    /// so clearing the namespace would unlock a background the user never
    /// touched from this panel.
    public func resetSection(_ section: SliderSectionDescriptor) {
        guard !section.isLocked else { return resetSection(section.storageKey) }
        activeEditState.show(section.key)
        if section.isPerImage {
            Task { await clearAutoBlemishes() }
            return
        }
        for parameter in section.parameters {
            activeEditState.setSlider(parameter.key, in: section.storageKey, to: Slider.defaultValue)
        }
        if !section.toggles.isEmpty || !section.curves.isEmpty {
            var values = activeEditState[section: section.storageKey]
            for toggle in section.toggles { values[toggle.key] = nil }
            for channel in section.curves { values.setToneCurve(nil, channel) }
            activeEditState[section: section.storageKey] = values
        }
        markRAWCorrection()
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    /// "Đặt lại" of the toolbar: the photo as it was imported, in one undo step.
    /// Sliders, preset, crop, what "Tẩy vết" and "Mụn" put on it and every brush
    /// stroke go. Which face the sliders act on is not an edit and stays.
    public func resetPhoto() {
        guard canResetPhoto else { return }
        presetSession = nil
        blemishMessage = nil
        let strokes = activeStrokes
        activeEditState = untouchedState
        live?.update(editState: activeEditState)
        guard !strokes.isEmpty else {
            Task { await commitEditState() }
            return
        }
        replace(editState: activeEditState, strokes: [])
    }

    /// The photo's sliders and strokes together, in one undo step.
    func replace(editState state: EditState, strokes: [ManualMaskStroke]) {
        guard activeShot != nil else { return }
        history.record(
            .replaceAll(
                ShotSnapshot(
                    editState: lastSavedEditState ?? EditState(), strokes: activeStrokes)))
        activeEditState = state
        activeStrokes = strokes
        lastSavedEditState = state
        live?.update(editState: state)
        live?.setManualMaskStrokes(strokes)
        // History first: the undo step lands before the change it undoes.
        persistHistory()
        persistStrokes()
        Task { await persistToDisk(state) }
    }

    /// Shown at once; written down by ``commitEditState()``.
    func show(localMasks: [LocalMask]) {
        guard activeShot != nil else { return }
        activeEditState.localMasks = localMasks
        live?.update(editState: activeEditState)
    }

    /// Whether ``resetPhoto()`` has anything to take away.
    public var canResetPhoto: Bool {
        guard activeShot != nil else { return false }
        return !activeStrokes.isEmpty || !activeEditState.sections.values.allSatisfy(\.isEmpty)
            || activeEditState.perImage != untouchedState.perImage
    }

    private var untouchedState: EditState {
        var state = EditState(additionalValues: activeEditState.additionalValues)
        state.perImage[FaceSelection.key] = activeEditState.perImage[FaceSelection.key]
        return state
    }

    /// Persists the active shot's `EditState` to `edits/<id>.json`.
    ///
    /// Safe to call often: it is a no-op when the state has not changed since
    /// the last write. Every real write is also an undo point (2026-09-22,
    /// user request) — the state being replaced is recorded in the shot's
    /// ``history`` and redo is cleared, because a new edit is exactly what makes
    /// whatever was in redo stale. This is the **one** place every committing
    /// action funnels through — slider release, preset apply, "Đặt lại",
    /// paste settings — so undo covers all of them without each call site
    /// knowing about history.
    public func commitEditState() async {
        guard activeShot != nil else { return }
        guard lastSavedEditState != activeEditState else { return }
        if let previous = lastSavedEditState {
            history.record(.edit(previous))
            persistHistory()
        }
        let state = activeEditState
        // Set *before* the write, not after (see `persistToDisk`'s own doc
        // comment) — several call sites fire this from an un-awaited `Task {
        // }` (``resetPhoto()``, ``setToggle(_:in:to:)``, …), so two
        // commits can genuinely race. Marking the state "spoken for" here,
        // synchronously, is what stops the second one from reading a stale
        // `lastSavedEditState` and pushing the same undo point twice.
        lastSavedEditState = state
        await persistToDisk(state)
    }

    /// Steps the shot's history back one entry — a slider edit **or** a brush
    /// stroke, whichever came last: one timeline per shot (docs/ADR-0025).
    /// Whatever it changes is written immediately — unlike a slider, undo has
    /// nothing left to "release", so there is no preview-only half.
    public func undo() async {
        await stepHistory { history, snapshot in history.undo(&snapshot) }
    }

    /// The exact inverse of ``undo()``.
    public func redo() async {
        await stepHistory { history, snapshot in history.redo(&snapshot) }
    }

    /// The open shot's half of a batch undo / redo: its own next step when that
    /// is the one, otherwise a new edit (see `ProjectStore.stepEditState`).
    func stepOpenShot(to state: EditState, forward: Bool) async {
        if (forward ? history.redoSteps.last : history.undoSteps.last) == .edit(state) {
            await (forward ? redo() : undo())
        } else {
            replaceActiveEditState(state)
            await commitEditState()
        }
    }

    /// `true` while there is a step to undo. The history is **per shot and
    /// persisted** (`history/<shot id>.json`, docs/ADR-0025): switching shots
    /// and reopening the project both bring a shot's history back, so undo walks
    /// back past the reopen, as far as ``ShotHistory/maximumSteps``.
    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }

    /// The active shot's undo/redo timeline.
    private var history = ShotHistory()

    private func stepHistory(
        _ step: (inout ShotHistory, inout ShotSnapshot) -> Bool
    ) async {
        guard activeShot != nil else { return }
        // An open preset "Cường độ" session blends from a baseline that undo
        // is about to move out from under it; the next touch starts afresh.
        presetSession = nil
        var snapshot = ShotSnapshot(editState: activeEditState, strokes: activeStrokes)
        let before = snapshot
        guard step(&history, &snapshot) else { return }
        persistHistory()
        if snapshot.strokes != before.strokes {
            activeStrokes = snapshot.strokes
            live?.setManualMaskStrokes(activeStrokes)
            persistStrokes()
        }
        if snapshot.editState != before.editState {
            activeEditState = snapshot.editState
            live?.update(editState: activeEditState)
            lastSavedEditState = snapshot.editState
            await persistToDisk(snapshot.editState)
        }
    }

    // MARK: - Brush strokes (the document half the canvas paints)

    /// A stroke the canvas just finished (in mask pixels of a `maskSize`
    /// preview) becomes part of the shot's document: appended to
    /// ``activeStrokes``, saved, and made one undo step.
    public func recordBrushStroke(
        _ stroke: BrushStroke, maskSize: CGSize, target: ManualMaskStroke.Target = .limit,
        maskID: LocalMask.ID? = nil
    ) {
        guard activeShot != nil, !stroke.isEmpty else { return }
        var recorded = stroke.normalized(imageSize: maskSize, target: target)
        recorded.maskID = maskID
        activeStrokes.append(recorded)
        if target.retouches { showSkinPaint() }
        history.record(.removeLastStroke)
        live?.setManualMaskStrokes(activeStrokes)
        // History first: the undo step lands before the change it undoes.
        persistHistory()
        persistStrokes()
    }

    /// Painting with a brush whose group is off switches the group on.
    func showSkinPaint() {
        guard activeEditState.hides(EditState.skinPaint) else { return }
        activeEditState.showGroups { $0 == EditState.skinPaint }
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    /// "Xoá mask": every stroke goes, **undoably** — the whole list is the one
    /// history step that has to carry data, because it exists nowhere else
    /// afterwards.
    public func clearBrushStrokes() { removeStrokes(painting: .limit) }

    /// "Về vùng tự nhận": the skin area is the one the app found again.
    public func resetSkinArea() { removeStrokes(painting: .skin) }

    public var hasSkinStrokes: Bool { hasStrokes(of: .skin) }

    public func hasStrokes(of target: ManualMaskStroke.Target) -> Bool {
        activeStrokes.contains { $0.target == target }
    }

    /// Every stroke of one brush goes, in one undo step.
    public func removeStrokes(painting target: ManualMaskStroke.Target) {
        let kept = activeStrokes.filter { $0.target != target }
        guard activeShot != nil, kept.count != activeStrokes.count else { return }
        history.record(.replaceStrokes(activeStrokes))
        activeStrokes = kept
        live?.setManualMaskStrokes(kept)
        // History first: the undo step lands before the change it undoes.
        persistHistory()
        persistStrokes()
    }

    // MARK: - Per-shot writes (edits, strokes, history) — one ordered queue

    /// Every per-shot file write — `edits/<id>.json`, the strokes file and the
    /// history — goes through this one queue, each after the one before it,
    /// off the main actor. Two quick strokes can never land out of order, and
    /// (review of fb27550) **a commit's history step is always on disk before
    /// the edit it undoes**: ``commitEditState()`` enqueues the history first
    /// and the document second, so a crash between the two leaves at worst an
    /// undo step for an edit that never landed (undoing it is a no-op), never
    /// an edit on disk that cannot be undone.
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    nonisolated static let log = Logger(subsystem: "com.duynguyen.RetouchPro", category: "project")

    /// Queues `body` and returns a task that finishes when it has run, with its
    /// error (also logged) or `nil`.
    @discardableResult
    private func enqueueWrite(
        _ label: String, _ body: @escaping @Sendable () throws -> Void
    ) -> Task<(any Error)?, Never> {
        let previous = pendingWrite
        let write = Task.detached(priority: .utility) { () -> (any Error)? in
            await previous?.value
            do {
                try body()
                return nil
            } catch {
                Self.log.error(
                    "\(label, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
                return error
            }
        }
        pendingWrite = Task { _ = await write.value }
        return write
    }

    /// Waits for every queued side-file write — an export reads other shots'
    /// strokes from disk, and a test reads what was written.
    public func flushPendingWrites() async {
        await pendingWrite?.value
    }

    private func persistStrokes() {
        guard let id = activeShot?.id else { return }
        let store = self.store
        let strokes = activeStrokes
        enqueueWrite("strokes") { try store.saveManualMaskStrokes(strokes, for: id) }
    }

    private func persistHistory() {
        guard let id = activeShot?.id else { return }
        let store = self.store
        let history = self.history
        enqueueWrite("history") { try store.saveShotHistory(history, for: id) }
    }

    /// The actual file write ``commitEditState()`` and undo/redo all funnel
    /// through, once each has already updated ``lastSavedEditState``
    /// synchronously and decided the history stacks. This step is only I/O —
    /// it does not touch `lastSavedEditState` itself, so two overlapping
    /// calls (see ``commitEditState()``'s doc comment) each still write their
    /// own state, they just cannot each *decide* to push an undo point for
    /// the same change.
    private func persistToDisk(_ state: EditState) async {
        guard let shot = activeShot else { return }
        let store = self.store
        let id = shot.id
        // Through the same ordered queue as the history (see `enqueueWrite`):
        // whatever history step the caller recorded is already queued ahead.
        let failure = await enqueueWrite("edits") { try store.saveEditState(state, for: id) }.value
        if let failure {
            lastErrorMessage = "Could not save edits for \(shot.originalFileName): \(failure)"
        } else {
            indexEdits(state, for: id)
        }
    }

    /// The document as it currently is on disk, so ``commitEditState()`` can skip
    /// a write that would change nothing.
    private var lastSavedEditState: EditState?

    /// Replaces the active shot's document and repaints, without writing.
    ///
    /// The one seam `EditorModel+Presets` needs: ``activeEditState`` is
    /// `private(set)` so that only this file can decide what "the document"
    /// is, and applying a preset is the single case that replaces it wholesale
    /// rather than one slider at a time. It follows ``setSlider(_:in:to:)``'s
    /// contract — memory and GPU now, disk on the caller's
    /// ``commitEditState()``.
    func replaceActiveEditState(_ state: EditState) {
        activeEditState = state.showingGroups(changedSince: activeEditState)
        live?.update(editState: activeEditState)
    }

    // MARK: - The eye: one group on and off (docs/ADR-0046)

    /// `true` when the open photo has something of this panel to switch off.
    public func hasEdits(in section: SliderSectionDescriptor) -> Bool {
        section.activeParameterCount(in: activeEditState) > 0
            || (section.hiddenContents.contains(EditState.skinPaint)
                && activeStrokes.contains { $0.target.retouches })
            || (section.hiddenContents.contains(EditState.SectionKey.look) && activeEditState.hasLook)
    }

    public func isHidden(_ section: SliderSectionDescriptor) -> Bool {
        activeEditState.isHidden(section.key)
    }

    /// Leaves a panel's edits out of the picture, or puts them back. One undo step.
    public func setHidden(_ isHidden: Bool, _ section: SliderSectionDescriptor) {
        if isHidden {
            activeEditState.hide(section.key, section.hiddenContents)
        } else {
            activeEditState.show(section.key)
        }
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    // MARK: - "Đã chỉnh" index (library filter)

    /// Shots whose `edits/<id>.json` carries at least one slider.
    ///
    /// Kept as a set rather than recomputed per cell: the library's "Đã chỉnh"
    /// filter asks the question once per thumbnail, and the answer is a file
    /// read. Refreshed by ``refreshEditedIndex()`` when a library appears and
    /// whenever the active shot's edits are written, which is every place it can
    /// change from inside the app.
    public private(set) var editedShotIDs: Set<ShotID> = []
    /// The colour and lens sections and crop of each shot that has any, as last written:
    /// what the thumbnails draw.
    private var colourEdits: [ShotID: EditState] = [:]

    private func indexEdits(_ state: EditState, for id: ShotID) {
        if state.isDefault { editedShotIDs.remove(id) } else { editedShotIDs.insert(id) }
        let colour = Self.colourOnly(state)
        if colourEdits[id] != colour { colourEdits[id] = colour }
    }

    nonisolated static func colourOnly(_ state: EditState) -> EditState? {
        let state = state.visible
        var colour = EditState()
        for name in [
            EditState.SectionKey.color, EditState.SectionKey.look, EditState.SectionKey.lens,
        ] {
            colour[section: name] = state[section: name]
        }
        colour.crop = state.crop
        colour.correctsInRAW = state.correctsInRAW
        return colour.isDefault ? nil : colour
    }

    /// A grid or filmstrip cell: the photo with its saved colour edits
    /// (``RPEngine/EditedThumbnailRenderer``).
    public func thumbnailRequest(
        for shot: Shot, maxPixelSize: Int = RPTheme.Metrics.thumbnailPixelSize
    ) -> PreviewRequest {
        PreviewRequest(
            originalURL: thumbnailURL(for: shot), editState: colourEdits[shot.id] ?? EditState(),
            maxPixelSize: maxPixelSize)
    }

    public func isEdited(_ shot: Shot) -> Bool {
        if shot.id == activeShot?.id { return !activeEditState.isDefault }
        return editedShotIDs.contains(shot.id)
    }

    public func refreshEditedIndex() async {
        let store = self.store
        let ids = project.shots.map(\.id)
        let (edited, colours) = await Task.detached { () -> (Set<ShotID>, [ShotID: EditState]) in
            var edited: Set<ShotID> = []
            var colours: [ShotID: EditState] = [:]
            for id in ids {
                guard let state = try? store.loadEditState(for: id), !state.isDefault else {
                    continue
                }
                edited.insert(id)
                colours[id] = Self.colourOnly(state)
            }
            return (edited, colours)
        }.value
        editedShotIDs = edited
        colourEdits = colours
        // The open photo may have been written while the files were being read.
        if let id = activeShot?.id, let saved = lastSavedEditState { indexEdits(saved, for: id) }
    }

    // MARK: - Face selection (Phase 2, docs/ADR-0013)

    /// Which detected face the face-dependent groups act on.
    public var faceSelection: FaceSelection {
        FaceSelection(activeEditState).resolved(faceCount: detectedFaceCount)
    }

    /// Number of faces RPVision found in the active shot. 0 when face analysis
    /// did not run (no models, no Metal, or the flag is off).
    public var detectedFaceCount: Int { live?.detectedFaceCount ?? 0 }

    /// `true` when the open shot shows skin the "Da" sliders can work on: a face,
    /// a part of one, or what the user painted in (docs/ADR-0039).
    public var hasSkin: Bool {
        live?.faces.isEmpty == false
            || activeStrokes.contains { $0.target == .skin && $0.mode == .add }
    }

    /// Faces found in `shot`, or `nil` when nobody has analysed it yet.
    ///
    /// Face analysis runs **once per opened shot** on the canvas (ADR-0013), so
    /// the only shot with an answer is the one the GPU preview currently holds.
    /// The library's info panel says "—" for the rest rather than triggering 36 ms
    /// of Core ML per thumbnail, which is the cost this design exists to avoid.
    public func detectedFaceCount(for shot: Shot) -> Int? {
        guard let live, live.faceAnalysisRan,
            live.openContentHash == (shot.contentHash ?? shot.id.rawValue)
        else { return nil }
        return live.detectedFaceCount
    }

    /// The mockup's "Đồng bộ" toggle: `true` when a slider edit applies to
    /// **every** detected face rather than to one chosen face.
    ///
    /// It is not a new piece of state — it is exactly the absence of
    /// `EditState.perImage["selectedFace"]` (docs/ADR-0013), which is what makes
    /// the face-dependent nodes see all faces. docs/design/SPEC.md left the
    /// semantics open and said not to invent an `EditState` field for it; this
    /// is the reading that needs none, and with a single detected face it is
    /// inert exactly as the spec expects.
    public var isSyncingAllFaces: Bool { faceSelection.selectedIndex == nil }

    /// Turning sync **on** clears the face selection; turning it **off** pins
    /// the sliders to the face that is already highlighted, or to the first one.
    public func setSyncingAllFaces(_ isOn: Bool) {
        if isOn {
            selectFace(nil)
        } else if detectedFaceCount > 0 {
            selectFace(faceSelection.selectedIndex ?? 0)
        }
    }

    /// Selects a face, or `nil` for "all faces". Persisted immediately: unlike a
    /// slider drag it is a single discrete choice, and it changes what every
    /// face-dependent slider means.
    public func selectFace(_ index: Int?) {
        let selection =
            index.map { FaceSelection(target: .face(index: $0)) } ?? FaceSelection()
        selection.write(into: &activeEditState)
        live?.update(editState: activeEditState)
        Task { await commitEditState() }
    }

    // MARK: - Rating and flag (filmstrip writes)

    /// Writes a 0–5 rating for `shotID` and saves the manifest.
    public func setRating(_ rating: Int, for shotID: ShotID) async {
        await setRating(rating, for: [shotID])
    }

    func setRating(_ rating: Int, for shotIDs: [ShotID]) async {
        guard !shotIDs.isEmpty else { return }
        await mutate { project, store in
            for id in shotIDs { project.updateShot(id: id) { $0.rating = rating } }
            project = try store.save(project, touchingModifiedAt: Date())
        }
    }

    /// A second tap on the same star clears the rating, the way Lightroom and
    /// Capture One behave.
    public func toggleRating(_ rating: Int, for shotID: ShotID) async {
        let current = project.shot(id: shotID)?.rating ?? 0
        await setRating(current == rating ? 0 : rating, for: shotID)
    }

    public func setFlag(_ flag: ShotFlag, for shotID: ShotID) async {
        await setFlag(flag, for: [shotID])
    }

    func setFlag(_ flag: ShotFlag, for shotIDs: [ShotID]) async {
        guard !shotIDs.isEmpty else { return }
        await mutate { project, store in
            for id in shotIDs { project.updateShot(id: id) { $0.flag = flag } }
            project = try store.save(project, touchingModifiedAt: Date())
        }
    }

    /// Toggling to the flag it already has clears it back to `.unflagged`.
    public func toggleFlag(_ flag: ShotFlag, for shotID: ShotID) async {
        let current = project.shot(id: shotID)?.flag ?? .unflagged
        await setFlag(current == flag ? .unflagged : flag, for: shotID)
    }

    // MARK: - Removing a shot

    /// Takes `shotID` out of the project — the filmstrip's "Xoá ảnh khỏi dự án".
    ///
    /// The work itself is `ProjectStore.removeShot`, which drops the shot from
    /// the manifest, deletes its `edits/<id>.json` and its cached preview, and
    /// records a tombstone so the next `load()` does not re-adopt the file. The
    /// imported file under `originals/` is deliberately **left alone**: reclaiming
    /// it is a separate, explicit call (`deleteOriginalFile`) that nothing in the
    /// UI makes, so a mis-click in the filmstrip can never destroy a RAW. The
    /// confirmation text says exactly that.
    ///
    /// Selection is not decided here: ``refresh()`` runs
    /// `FilmstripSelection.synchronize`, which keeps the active shot when it
    /// survived and otherwise lands on whatever now sits at the removed shot's
    /// index — i.e. the **next** frame, or the new last one when the removed shot
    /// was at the end, or nothing at all when the project is now empty. When that
    /// moves the selection this reloads the new shot's `EditState` and resets the
    /// viewport, the same two things ``select(shotID:)`` does, so the canvas never
    /// keeps drawing the removed shot's document.
    public func removeShot(_ shotID: ShotID) async {
        let previousSelection = selection.activeShotID
        // No `commitEditState()` first: either the shot being removed is the
        // active one — and writing its document a moment before `removeShot`
        // deletes it is pointless — or it is not, and the active document is
        // untouched by the removal.
        let removed = await mutate { project, store in
            try store.removeShot(id: shotID, from: &project)
        }
        if removed {
            indexEdits(EditState(), for: shotID)
        }
        if selection.activeShotID != previousSelection {
            viewport = CanvasViewport()
            await loadActiveEditState()
        }
    }

    // MARK: - Presets (read-only in Phase 1)

    /// Lists `presets/`. Applying a preset is Phase 3 — nothing in RPUI writes
    /// an `EditState` from a preset yet.
    public func reloadPresets() async {
        do {
            let store = self.store
            presets = try await Task.detached { try store.listPresets() }.value
        } catch {
            presets = []
            lastErrorMessage = "Could not read presets: \(error)"
        }
    }

    /// Presets in `Project.presetOrder` first, then the rest by name — the
    /// order `Project.presetOrder` documents.
    public var orderedPresets: [Preset] {
        let byID = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0) })
        var ordered = project.presetOrder.compactMap { byID[$0] }
        let placed = Set(ordered.map(\.id))
        ordered += presets.filter { !placed.contains($0.id) }
        return ordered
    }

    // MARK: - Import

    /// Whether the import controls should be shown at all.
    public var canImport: Bool { importer != nil }

    /// Copies the files the user picked into `originals/` and shows them in the
    /// filmstrip.
    ///
    /// The whole run goes through ``importer`` — RPImport's `FilesImporter`
    /// in the app — which writes through `ProjectMutating`, i.e. through the
    /// same `ProjectSession` actor as every other write (docs/ADR-0003 §12). No
    /// second writer, no last-save-wins.
    @discardableResult
    public func importFiles(at urls: [URL]) async -> ShotImportSummary {
        guard let importer, !urls.isEmpty else { return .empty }
        return await runImport { host in
            await importer.importFiles(at: urls, into: host)
        }
    }

    /// Same for assets picked in `PhotosPicker`, by `PHAsset.localIdentifier`.
    @discardableResult
    public func importPhotos(withLocalIdentifiers identifiers: [String]) async -> ShotImportSummary {
        guard let importer, !identifiers.isEmpty else { return .empty }
        return await runImport { host in
            await importer.importPhotos(withLocalIdentifiers: identifiers, into: host)
        }
    }

    public func dismissImportMessage() { lastImportMessage = nil }

    /// The picker itself failed (not one file inside a run). Surfaced through
    /// the same banner as everything else that goes wrong.
    public func reportImportFailure(_ message: String) {
        lastErrorMessage = "Could not open the picker: \(message)"
    }

    /// The bit both paths share: run it, pull the snapshot, land on something.
    private func runImport(
        _ body: (any ProjectMutating) async -> ShotImportSummary
    ) async -> ShotImportSummary {
        isImporting = true
        defer { isImporting = false }

        let previousSelection = selection.activeShotID
        let summary = await body(self)
        // `refresh()` re-synchronises the selection, which is what selects the
        // first shot of a project that was empty until a second ago.
        await refresh()
        // …and that new selection has an `EditState` nobody has read yet, and a
        // texture the GPU canvas has not been given. `refresh()` deliberately
        // does not do this (a rating change must not reload the document), so
        // the import path asks for it explicitly when the shot actually moved.
        if selection.activeShotID != previousSelection {
            await loadActiveEditState()
        }
        lastImportMessage = summary.isEmpty ? nil : summary.message
        if summary.failedCount > 0 {
            lastErrorMessage = "Import: \(summary.message)"
        }
        return summary
    }

    // MARK: - Reload

    /// Pulls a fresh snapshot out of the session. Call after an importer has
    /// added shots through `ProjectMutating`.
    public func refresh() async {
        project = await session.current
        selection.synchronize(with: project.shots)
    }

    /// Loads the active shot's whole snapshot: its slider document, its brush
    /// strokes and its undo history (docs/ADR-0025).
    ///
    /// History is **per shot and persisted** since 2026-09-23: switching to a
    /// shot brings back the history it was left with, so undo walks back past a
    /// shot switch and past reopening the project. (Until then history was in
    /// memory and reset here — the 2026-09-22 note in docs/PLAN.md.)
    ///
    /// A missing strokes or history file is the normal empty state; a corrupt
    /// or future-format one is logged and treated as empty — the shot must
    /// still open (the next write replaces it).
    public func loadActiveEditState() async {
        history = ShotHistory()
        activeStrokes = []
        guard let shot = activeShot else {
            activeEditState = EditState()
            lastSavedEditState = nil
            live?.update(editState: activeEditState)
            live?.setManualMaskStrokes([])
            return
        }
        let store = self.store
        let id = shot.id
        // Anything still queued for this shot (a stroke written a moment ago)
        // must land before it is read back.
        await flushPendingWrites()
        let loaded = await Task.detached {
            () -> (Result<EditState, any Error>, Result<[ManualMaskStroke], any Error>, Result<ShotHistory, any Error>) in
            (
                Result { try store.loadEditState(for: id) },
                Result { try store.loadManualMaskStrokes(for: id) },
                Result { try store.loadShotHistory(for: id) }
            )
        }.value
        // The selection may have moved again while that ran.
        guard activeShot?.id == id else { return }
        switch loaded.0 {
        case .success(let state): activeEditState = state
        case .failure(let error):
            activeEditState = EditState()
            lastErrorMessage = "Could not read edits for \(shot.originalFileName): \(error)"
        }
        switch loaded.1 {
        case .success(let strokes): activeStrokes = strokes
        case .failure(let error):
            Self.log.error(
                "strokes for \(id.rawValue, privacy: .public) unreadable, opening without: \(String(describing: error), privacy: .public)")
        }
        switch loaded.2 {
        case .success(let history): self.history = history
        case .failure(let error):
            Self.log.error(
                "history for \(id.rawValue, privacy: .public) unreadable, starting empty: \(String(describing: error), privacy: .public)")
        }
        lastSavedEditState = activeEditState
        live?.update(editState: activeEditState)
        live?.setManualMaskStrokes(activeStrokes)
    }

    public func dismissError() { lastErrorMessage = nil }

    /// Puts a failure raised by an extension of this type into the same banner
    /// everything else uses. ``lastErrorMessage`` is `private(set)` so that the
    /// banner has exactly one writer per file; this is that writer.
    func report(_ message: String) { lastErrorMessage = message }

    // MARK: - Mutation plumbing

    /// One place where a `Project` write happens: through the session, then the
    /// snapshot and the selection are re-synchronised. Errors become
    /// `lastErrorMessage` instead of a `try` at every call site, because a
    /// failed star rating must not tear down the editor.
    @discardableResult
    private func mutate(
        _ body: @Sendable @escaping (inout Project, ProjectStore) throws -> Void
    ) async -> Bool {
        isWriting = true
        defer { isWriting = false }
        do {
            try await session.withProject { project, store in
                try body(&project, store)
            }
            await refresh()
            return true
        } catch {
            lastErrorMessage = String(describing: error)
            await refresh()
            return false
        }
    }
}

/// `EditorModel` *is* the project owner while a project is open, so an importer
/// started from the editor can be handed the model itself.
///
/// The conformance forwards to the session rather than duplicating state: the
/// actor stays the serialisation point (ADR-0003 §12), and callers on the main
/// actor should follow a mutation with ``EditorModel/refresh()`` to pull the new
/// snapshot — which is exactly what ``EditorModel/mutate(_:)`` does.
extension EditorModel: ProjectMutating {
    nonisolated public func withProject<T: Sendable>(
        _ body: @Sendable (inout Project, ProjectStore) throws -> T
    ) async rethrows -> T {
        try await session.withProject(body)
    }
}
