import CoreGraphics
import Foundation
import OSLog
import Observation
import RPCore
import RPEngine

/// The seam between the export UI and `RPEngine.ExportRenderer`, in the same
/// shape as ``ShotImporting`` (docs/ADR-0014): a protocol so the wiring can be
/// tested with no GPU, no Metal and no 24 MP file.
///
/// It is deliberately the **whole** job, not a stream of callbacks: one export is
/// one blocking call that either produces a file or throws, and ``BatchQueue`` is
/// a loop over jobs around this same call.
public protocol ExportRunning: Sendable {
    /// Blocking. Callers run it off the main actor.
    func run(_ job: ExportJob) throws -> ExportResult
}

/// The shipping runner: one `ExportRenderer` per process, built on first use.
///
/// Lazy on purpose. Building it compiles the Metal library and prewarms every
/// pipeline the graph can use (236 ms on macOS, 1798 ms in the Simulator —
/// docs/ADR-0007), and an app that pays that at launch for a user who never
/// exports has simply made launch slower. Paying it inside the first export is
/// the right place: that call is already off the main actor and already shows a
/// progress row.
public final class MetalExportRunner: ExportRunning, @unchecked Sendable {
    private let context: MetalContext
    private let lock = NSLock()
    private var storage: ExportRenderer?

    public init(context: MetalContext) {
        self.context = context
    }

    public func run(_ job: ExportJob) throws -> ExportResult {
        try renderer().export(job)
    }

    private func renderer() throws -> ExportRenderer {
        lock.lock()
        defer { lock.unlock() }
        if let storage { return storage }
        let created = try ExportRenderer(context: context)
        try created.prewarm()
        storage = created
        return created
    }
}

/// Where a finished file goes.
///
/// **The default is the app's own Documents folder, not `~/Pictures`.** Both
/// builds are sandboxed (`App/RetouchPro*.entitlements`) and neither carries
/// `com.apple.security.assets.pictures.read-write`, so a write to `~/Pictures`
/// fails on macOS; on iOS there is no such folder at all. `FileManager`'s
/// `.documentDirectory` resolves to the container on both, which is a path the
/// app can actually write to — and on macOS the user can still point the export
/// somewhere else with the dialog's folder row, whose `NSOpenPanel` URL comes
/// with its own sandbox extension.
public enum ExportDestination {
    /// Folder name inside Documents. Plain ASCII: it ends up in a path the user
    /// may type.
    public static let folderName = "RetouchPro Exports"

    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let documents =
            fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return documents.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The folder an export with these options writes to.
    public static func resolve(
        _ options: ExportOptions, fileManager: FileManager = .default
    ) -> URL {
        options.destinationFolder ?? defaultDirectory(fileManager: fileManager)
    }

    /// Tilde-shortened path for the dialog's folder row — of the folder that
    /// will actually be written to, not of a placeholder.
    ///
    /// In the sandbox `home` is the app's container. A folder in there is said
    /// to be the app's own: "~/Documents/…" sent people to the Mac's Documents,
    /// where there was nothing.
    public static func displayPath(
        _ url: URL?, fileManager: FileManager = .default, home: String = NSHomeDirectory()
    ) -> String {
        let path = (url ?? defaultDirectory(fileManager: fileManager)).path
        func below(_ folder: String) -> String? {
            guard folder.count > 1, path.hasPrefix(folder + "/") else { return nil }
            return String(path.dropFirst(folder.count))
        }
        guard let container = home.range(of: "/Library/Containers/") else {
            return below(home).map { "~" + $0 } ?? path
        }
        if let inside = below(home + "/Documents") ?? below(home) {
            return "Thư mục riêng của app" + inside
        }
        return below(String(home[..<container.lowerBound])).map { "~" + $0 } ?? path
    }
}

/// What the last finished export produced, for the row the dialog shows
/// afterwards.
public struct ExportSummary: Hashable, Sendable {
    public var url: URL
    public var byteCount: Int
    public var pixelSize: CGSize
    public var milliseconds: Double
    /// `ExportResult.notes` — the places the file is not quite what was asked
    /// for (a 16-bit JPEG, a RAW that came back as its embedded preview).
    public var notes: [String]

    public init(
        url: URL, byteCount: Int, pixelSize: CGSize, milliseconds: Double, notes: [String]
    ) {
        self.url = url
        self.byteCount = byteCount
        self.pixelSize = pixelSize
        self.milliseconds = milliseconds
        self.notes = notes
    }

    public var fileName: String { url.lastPathComponent }

    /// "4.2 MB · 4000×6000 · 3.1 s"
    public var detailText: String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        let size = "\(Int(pixelSize.width.rounded()))×\(Int(pixelSize.height.rounded()))"
        let seconds = String(format: "%.1f s", milliseconds / 1000)
        return "\(bytes) · \(size) · \(seconds)"
    }
}

/// Which photos the export dialog's button acts on.
public enum ExportScope: String, CaseIterable, Hashable, Sendable {
    /// The filmstrip's batch selection (`FilmstripSelection.selectedShotIDs`),
    /// which always contains the open photo — so with nothing extra selected
    /// this is exactly the old one-photo export.
    case selection
    /// Every shot in the project.
    case allShots

    public var title: String {
        switch self {
        case .selection: "Ảnh đã chọn"
        case .allShots: "Cả project"
        }
    }

    /// The shots this scope covers, in **project order** (reproducible file
    /// order, and the order `{n}` numbers them in).
    @MainActor
    public func shots(in model: EditorModel) -> [Shot] {
        switch self {
        case .selection: model.selection.selectedShots(in: model.shots)
        case .allShots: model.shots
        }
    }
}

/// The canvas-sized picture of one photo, decoded at most once: a RAW file takes a few
/// tenths of a second, and both its faces and its masks are measured on this picture.
/// Made for one photo and dropped with it.
public actor ExportPreview {
    public nonisolated let url: URL
    /// `RenderQuality.preview.preferredLongEdge` — the size the canvas decodes at, so
    /// faces and masks agree with what the user saw.
    public nonisolated let longEdge: Int
    private let decode: @Sendable (URL, Int) throws -> PreviewImage
    private var decoded: PreviewImage?

    public init(
        url: URL,
        longEdge: Int = RenderQuality.preview.preferredLongEdge ?? 2048,
        decode: @escaping @Sendable (URL, Int) throws -> PreviewImage = {
            try ImageDecoder.decode(contentsOf: $0, maxPixelSize: $1)
        }
    ) {
        self.url = url
        self.longEdge = longEdge
        self.decode = decode
    }

    public func image() throws -> PreviewImage {
        if let decoded { return decoded }
        let image = try decode(url, longEdge)
        decoded = image
        return image
    }
}

/// Faces for a shot that is **not** open on the canvas.
///
/// The canvas's faces come from `LivePreviewController`, which measured them on
/// the 2048 px preview it decoded. A batch has to produce the same faces for
/// every other shot, and the only way to get *the same* numbers is the same
/// input: decode the preview at the same size, hand it to the same
/// `FaceInputProviding` under the same content hash (the provider caches by
/// hash + size, so a shot the user already looked at costs nothing).
public protocol ExportFaceSource: Sendable {
    /// Faces in the returned image's pixel grid, and that grid's size — which
    /// is what `ExportJob.faceReferenceSize` wants. Throws only when the
    /// preview itself cannot be decoded; an analysis failure is an empty list
    /// plus a note, the same thing the canvas falls back to.
    func faces(for shot: Shot, preview: ExportPreview) async throws -> ExportFaces
}

public struct ExportFaces: Sendable {
    public var faces: [FaceRenderInput]
    public var referenceSize: CGSize
    public var notes: [String]

    public init(faces: [FaceRenderInput], referenceSize: CGSize, notes: [String] = []) {
        self.faces = faces
        self.referenceSize = referenceSize
        self.notes = notes
    }

    public static let none = ExportFaces(faces: [], referenceSize: .zero)
}

/// The shipping ``ExportFaceSource``: the canvas's own decode + provider.
public struct PreviewFaceSource: ExportFaceSource {
    public let provider: any FaceInputProviding

    public init(provider: any FaceInputProviding) {
        self.provider = provider
    }

    public func faces(for shot: Shot, preview: ExportPreview) async throws -> ExportFaces {
        let image = try await preview.image()
        do {
            let faces = try await provider.faceInputs(
                for: image, contentHash: shot.contentHash ?? shot.id.rawValue,
                kinds: RenderMaskRequirements.forEnabledGroups())
            return ExportFaces(faces: faces, referenceSize: image.pixelSize)
        } catch {
            return ExportFaces(
                faces: [], referenceSize: image.pixelSize,
                notes: ["face analysis failed, exported without faces: \(error)"])
        }
    }
}

/// Whole-frame masks for a shot, the way the canvas would build them.
///
/// The open shot's come from `LivePreviewController` (``LivePreviewController/exportMasks(forContentHash:)``);
/// this is for every other shot in a batch, and for the open one's
/// subject/body masks when the canvas has not finished them yet.
public protocol ExportMaskSource: Sendable {
    /// - Parameter editState: the document that will be rendered — used only
    ///   to skip work whose result the export would throw away (a subject mask
    ///   for a shot whose "Khoá nền" and "Sửa da" switches are both off).
    func masks(
        for shot: Shot, preview: ExportPreview, editState: EditState
    ) async throws -> ExportMaskResult
}

public struct ExportMaskResult: Sendable {
    public var masks: ExportMasks
    /// Anything that went wrong but did not stop the export (a Vision failure,
    /// an unreadable mask file) — the canvas's own fallbacks, logged.
    public var notes: [String]

    public init(masks: ExportMasks, notes: [String] = []) {
        self.masks = masks
        self.notes = notes
    }
}

/// The shipping ``ExportMaskSource``: exactly the canvas's inputs.
///
/// * **Brush**: the shot's strokes, `edits/<shot id>.strokes.json` — the
///   document the canvas replays on open (docs/ADR-0019 addendum 2026-09-23).
///   Carried as strokes, rasterised by the export at render size. Only read
///   while `RPEngineFeatureFlags.manualMask` is on, the flag the canvas's
///   session is built under.
/// * **Subject** ("Khoá nền", and the prior "Sửa da" multiplies in): the 2048 px
///   preview decoded the way the canvas decodes it, handed to the canvas's own
///   `SubjectMaskProviding` under the same content hash — so the provider's
///   cache and quality level (``LivePreviewController/subjectMaskQuality``) are
///   the canvas's too. The `PreviewFaceSource` pattern.
/// * **Body skin**: `BodySkinFinder.mask` over that same preview with that same
///   subject prior, as `LivePreviewController.prepareShotMasks` runs it.
///
/// Subject and body are only built when a flag *and* the document's switch
/// would let them reach the render; with the shipping flags (both off) this
/// never decodes a preview at all, it only reads the strokes file.
public struct PreviewMaskSource: ExportMaskSource {
    public let store: ProjectStore
    public let subjectProvider: any SubjectMaskProviding
    /// The face in the photo is what "Sửa da" learns the skin from.
    public let faceProvider: any FaceInputProviding

    public init(
        store: ProjectStore,
        subjectProvider: any SubjectMaskProviding = NoSubjectMaskProvider(),
        faceProvider: any FaceInputProviding = NoFaceInputProvider()
    ) {
        self.store = store
        self.subjectProvider = subjectProvider
        self.faceProvider = faceProvider
    }

    public func masks(
        for shot: Shot, preview: ExportPreview, editState: EditState
    ) async throws -> ExportMaskResult {
        var notes: [String] = []

        var strokes: [ManualMaskStroke] = []
        if RPEngineFeatureFlags.manualMask {
            do {
                strokes = try store.loadManualMaskStrokes(for: shot.id)
            } catch {
                // The canvas logs and opens the shot unmasked on the same
                // failure (`EditorModel.loadActiveEditState`); the export does
                // the same.
                notes.append("brush strokes unreadable, exported without them: \(error)")
            }
        }

        let wantsSkin = BodySkinSync.isNeeded(for: editState, strokes: strokes)
        let wantsLock =
            RPEngineFeatureFlags.backgroundLock
            && BackgroundLock(editState).isOn
        let wantsHair = RPEngineFeatureFlags.hairSliders && !HairSliders(editState).isIdentity
        let wantsLocal = editState.localMasks.contains { !$0.isNeutral }
        guard wantsSkin || wantsHair || wantsLock || wantsLocal else {
            // Only the brush: strokes are normalised and need no reference.
            return ExportMaskResult(
                masks: ExportMasks(referenceSize: .zero, brushStrokes: strokes), notes: notes)
        }

        let image = try await preview.image()
        var subject: RenderMask?
        do {
            subject = try await subjectProvider.subjectMask(
                for: image, contentHash: shot.contentHash ?? shot.id.rawValue,
                quality: LivePreviewController.subjectMaskQuality)
        } catch {
            notes.append("subject mask failed, exported without it: \(error)")
        }
        var body: RenderMask?
        var hair: RenderMask?
        var clothes: RenderMask?
        if wantsSkin || wantsHair {
            do {
                let faces = try await faceProvider.faceInputs(
                    for: image, contentHash: shot.contentHash ?? shot.id.rawValue,
                    kinds: RenderMaskRequirements.forEnabledGroups())
                let parts = try await BodySkinFinder.parts(
                    from: subjectProvider, image: image, faces: faces, subject: subject)
                hair = HairRenderNode.usable(parts?.hair)
                if wantsSkin { clothes = parts?.covering }
                if wantsSkin, BodySkinSync(editState).isOn {
                    body = try BodySkinFinder.mask(
                        image: image.cgImage, faces: faces, subject: subject, parts: parts
                    ).mask
                }
            } catch {
                notes.append("body skin or hair mask failed, exported without it: \(error)")
            }
        }
        var local: [LocalMask.ID: RenderMask] = [:]
        if wantsLocal {
            let hash = shot.contentHash ?? shot.id.rawValue
            let faces = try await faceProvider.faceInputs(
                for: image, contentHash: hash, kinds: RenderMaskRequirements.forEnabledGroups())
            let sources = await LocalMaskSources.find(
                in: image, contentHash: hash, faces: faces, subject: subject,
                provider: subjectProvider)
            local = LocalMaskBuilder(sources, erased: ErasedArea(editState)).coverage(of: editState)
        }
        return ExportMaskResult(
            masks: ExportMasks(
                referenceSize: image.pixelSize,
                brushStrokes: strokes,
                subjectMask: subject,
                bodySkinMask: body, hairMask: hair, clothesMask: clothes,
                localCoverage: local),
            notes: notes)
    }
}

/// Runs exports — one photo or a batch — and holds what the sheet and the
/// dialog draw: is it running (and how far), what did it produce, what went
/// wrong.
///
/// ## One path for one photo and for N
///
/// ``exportActiveShot(of:options:)`` is a batch of one through ``BatchQueue``,
/// the same loop ``export(_:of:options:)`` runs for a selection or the whole
/// project. That queue owns the policy (sequential through the one runner =
/// the GPU memory bound, thermal pause, stop-after-current); this type owns
/// the part that needs `EditorModel`: turning shots into jobs.
///
/// ## What a batch-exported photo carries — and what it does not
///
/// Each job is the shot's `EditState` (the open shot's is committed first and
/// taken from memory; every other shot's is read from `edits/<id>.json` when
/// its turn comes) plus its faces (``ExportFaceSource``) plus its whole-frame
/// masks (2026-09-23): the brush, the "Khoá nền" subject and the "Sửa da" body
/// mask. The open shot's are the canvas's own
/// (``LivePreviewController/exportMasks(forContentHash:)``); every other
/// shot's are rebuilt from the same inputs the canvas uses
/// (``PreviewMaskSource``: the saved brush PNG, the same subject provider over
/// the same preview decode). A batch photo therefore matches both exporting it
/// alone and what the canvas showed.
///
/// ## Why the work leaves the main actor
///
/// `ExportRenderer.export` blocks on the GPU and on the file system; at 24 MP
/// that is seconds. ``BatchQueue`` runs each photo in a detached task and only
/// the observable properties come back to the main actor.
@MainActor
@Observable
public final class ExportController {

    /// `nil` on a machine with no Metal device — the export button is then
    /// disabled and says why, the same rule ``LivePreviewController`` follows
    /// for the canvas.
    @ObservationIgnored
    private let runner: (any ExportRunning)?
    @ObservationIgnored
    private let queue: BatchQueue?
    /// Overrides the face source derived from `model.live`. Tests only.
    @ObservationIgnored
    private let faceSourceOverride: (any ExportFaceSource)?
    /// Overrides the mask source derived from `model`. Tests only.
    @ObservationIgnored
    private let maskSourceOverride: (any ExportMaskSource)?
    /// On the phone finished photos go into the photo library (docs/ADR-0067).
    @ObservationIgnored
    private let saver: (any PhotoSaving)?
    public var savesToPhotos: Bool { saver != nil }

    /// What this platform does with finished photos.
    public nonisolated static var platformSaver: (any PhotoSaving)? {
        #if os(iOS)
            PhotosSaver()
        #else
            nil
        #endif
    }

    /// Unified-log channel, so a real-device export can be followed with
    /// `devicectl device process launch --console` (docs/ADR-0015: a message
    /// that only exists inside a SwiftUI overlay is a message nobody reads).
    @ObservationIgnored
    nonisolated static let log = Logger(
        subsystem: "com.duynguyen.RetouchPro", category: "export")

    /// Non-nil while an export is running. Drives the dialog's progress card.
    public private(set) var progress: ExportProgress?
    /// The last file written by the last run (the single-photo row).
    public private(set) var lastSummary: ExportSummary?
    /// The whole last run: counts, failures, folder.
    public private(set) var lastBatch: BatchExportSummary?
    public private(set) var lastErrorMessage: String?

    public init(
        runner: (any ExportRunning)?,
        thermal: any ThermalStateProviding = SystemThermalState(),
        thermalPollInterval: Duration = .seconds(5),
        faceSource: (any ExportFaceSource)? = nil,
        maskSource: (any ExportMaskSource)? = nil,
        saver: (any PhotoSaving)? = nil
    ) {
        self.saver = saver
        self.runner = runner
        self.queue = runner.map {
            BatchQueue(runner: $0, thermal: thermal, thermalPollInterval: thermalPollInterval)
        }
        self.faceSourceOverride = faceSource
        self.maskSourceOverride = maskSource
    }

    /// The app's controller. `MetalContext.shared` is `nil` only where there is
    /// no GPU at all (a headless CI box); RPUITests and SwiftUI previews take
    /// that path and get a controller that refuses politely.
    public static func standard(context: MetalContext? = MetalContext.shared)
        -> ExportController
    {
        ExportController(
            runner: context.map { MetalExportRunner(context: $0) }, saver: platformSaver)
    }

    public var isExporting: Bool { progress != nil }
    /// `false` when there is no renderer behind the button at all.
    public var isAvailable: Bool { runner != nil }
    /// `true` from ``cancel()`` until the photo in flight is written and the
    /// batch returns. Stored (not read through to the queue) so SwiftUI sees it.
    public private(set) var isCancelling = false

    // MARK: - Running

    /// Renders and writes the editor's active shot — a batch of one.
    public func exportActiveShot(of model: EditorModel, options: ExportOptions) async {
        guard let shot = model.activeShot else {
            guard !isExporting else { return }
            lastErrorMessage = "Chưa có ảnh nào được chọn để xuất."
            return
        }
        await export([shot], of: model, options: options)
    }

    /// Exports what `scope` covers in `model`.
    public func export(
        scope: ExportScope, of model: EditorModel, options: ExportOptions
    ) async {
        let shots = scope.shots(in: model)
        guard !shots.isEmpty else {
            guard !isExporting else { return }
            lastErrorMessage = "Chưa có ảnh nào được chọn để xuất."
            return
        }
        await export(shots, of: model, options: options)
    }

    /// Exports `shots` in the order given; `{n}` is the 1-based position.
    ///
    /// The open shot's document is read from `model` on the main actor
    /// **before** anything is detached, so a slider moved mid-export cannot
    /// change the file half way through: what is exported is what was on screen
    /// when the button was pressed. Every other shot's is read from disk when
    /// its turn comes.
    public func export(_ shots: [Shot], of model: EditorModel, options: ExportOptions) async {
        guard !isExporting else { return }
        guard !shots.isEmpty else {
            lastErrorMessage = "Chưa có ảnh nào được chọn để xuất."
            return
        }
        guard let queue else {
            lastErrorMessage = "Máy này không có GPU Metal nên chưa xuất được."
            return
        }

        lastErrorMessage = nil
        lastSummary = nil
        lastBatch = nil
        progress = ExportProgress(
            currentFileName: shots[0].originalFileName, completed: 0, total: shots.count)
        defer {
            progress = nil
            isCancelling = false
        }

        do {
            try await saver?.prepare()
        } catch {
            lastErrorMessage = String(describing: error)
            return
        }

        // The open document is still saved first: `commitEditState` is a
        // no-op when nothing changed, and when something did the file on disk
        // must agree with the pixels that were just exported.
        await model.commitEditState()
        // Same reason for the brush: a stroke on a shot the user left a moment
        // ago may still be in the write queue, and that shot's strokes are
        // about to be read from disk.
        await model.flushPendingWrites()

        let folder = ExportDestination.resolve(options)
        // Stop pressed while the document was being saved: the queue was not
        // running yet, so it never saw the request.
        guard !isCancelling else {
            lastBatch = BatchExportSummary(
                exported: [], failures: [], notStarted: shots.count, total: shots.count,
                folder: folder, milliseconds: 0)
            return
        }
        var settings = options.engineSettings
        // By its old time a photo would go far back in the library.
        if saver != nil { settings.dropsSourceInfo = true }
        let items = makeItems(
            shots, of: model, settings: settings, folder: folder,
            repeatPolicy: options.repeatPolicy)

        // An `NSOpenPanel` URL carries its own sandbox extension; bracketing is
        // what makes it survive into the detached tasks, and is a no-op for the
        // container folder (docs/ADR-0003 §5, the same bracket RPImport uses on
        // picked files). Held for the whole batch, not per photo.
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        var summary = await queue.run(items, folder: folder) { [weak self] update in
            self?.progress = update
        }
        summary.isInPhotos = saver != nil
        lastBatch = summary
        lastSummary = summary.exported.last
        // One photo that failed keeps the old single-export behaviour: the
        // reason is the message. A larger batch shows its failures in the
        // summary card instead, next to what did succeed.
        if summary.total == 1, let failure = summary.failures.first {
            lastErrorMessage = failure.reason
        }
    }

    /// Stops the running batch after the photo currently being rendered.
    public func cancel() {
        guard isExporting, let queue else { return }
        isCancelling = true
        queue.cancel()
    }

    public func dismissSummary() {
        lastSummary = nil
        lastBatch = nil
    }
    public func dismissError() { lastErrorMessage = nil }

    // MARK: - Shots → jobs

    private func makeItems(
        _ shots: [Shot], of model: EditorModel, settings: ExportSettings, folder: URL,
        repeatPolicy: ExportRepeatPolicy
    ) -> [BatchExportItem] {
        let store = model.store
        let ledger = ExportLedger(store: store, settings: settings, folder: folder)
        let faceSource = faceSourceOverride ?? Self.faceSource(for: model.live)
        let activeID = model.activeShot?.id
        let activeState = model.activeEditState
        // The canvas's faces, when they are for the shot being exported and
        // analysis actually finished; otherwise the face source measures them
        // the same way the canvas would have.
        var liveFaces: ExportFaces?
        if let live = model.live, live.faceAnalysisRan,
            let shot = model.activeShot,
            live.openContentHash == (shot.contentHash ?? shot.id.rawValue)
        {
            liveFaces = ExportFaces(faces: live.faces, referenceSize: live.sourceSize)
        }
        // The canvas's masks, snapshotted now (main actor, button press) like
        // the document: a stroke painted mid-export must not half-apply.
        let maskSource = maskSourceOverride ?? Self.maskSource(for: model)
        let eraser = model.live?.eraser
        let saver = self.saver
        // The open shot's brush is the document in memory — the freshest copy,
        // whether or not the canvas has a GPU session.
        let activeStrokes = model.activeStrokes
        var liveMasks: ExportMasks?
        var liveSubjectAndBodyReady = false
        if let live = model.live, let shot = model.activeShot {
            liveMasks = live.exportMasks(forContentHash: shot.contentHash ?? shot.id.rawValue)
            liveSubjectAndBodyReady =
                liveMasks != nil && live.shotMasksReady && live.localMasksReady
        }

        return shots.map { shot in
            let sourceURL = store.originalURL(for: shot)
            let isActive = shot.id == activeID
            let knownState: EditState? = isActive ? activeState : nil
            let knownFaces: ExportFaces? = isActive ? liveFaces : nil
            let knownMasks: ExportMasks? = isActive ? liveMasks : nil
            let knownMasksComplete = isActive && liveSubjectAndBodyReady
            let knownStrokes: [ManualMaskStroke]? = isActive ? activeStrokes : nil
            var item = BatchExportItem(shotID: shot.id, fileName: shot.originalFileName) { index in
                let editState = try knownState ?? store.loadEditState(for: shot.id)
                let preview = ExportPreview(url: sourceURL)
                let faces: ExportFaces
                let origin: String
                if let knownFaces {
                    faces = knownFaces
                    origin = "canvas"
                } else if let faceSource {
                    faces = try await faceSource.faces(for: shot, preview: preview)
                    origin = "analysed"
                } else {
                    faces = .none
                    origin = "no face source"
                }
                Self.log.log(
                    """
                    export [\(index, privacy: .public)] \(shot.originalFileName, privacy: .public): \
                    \(faces.faces.count, privacy: .public) face(s) on \
                    \(Int(faces.referenceSize.width), privacy: .public)×\
                    \(Int(faces.referenceSize.height), privacy: .public) (\(origin, privacy: .public))
                    """)
                for note in faces.notes {
                    Self.log.error(
                        "export \(shot.originalFileName, privacy: .public): \(note, privacy: .public)")
                }
                var masks = try await Self.masks(
                    for: shot, preview: preview, editState: editState,
                    known: knownMasks, knownComplete: knownMasksComplete,
                    knownStrokes: knownStrokes, source: maskSource, index: index)
                let erased = editState.visible.erasedObjects
                if !erased.isEmpty, let eraser {
                    // The canvas made these from the same file; then nothing is made twice.
                    masks.fills = try await eraser.fills(
                        for: erased, of: sourceURL, contentHash: shot.contentHash ?? shot.id.rawValue)
                }
                return ExportJob(
                    sourceURL: sourceURL,
                    editState: editState,
                    faces: faces.faces,
                    faceReferenceSize: faces.referenceSize,
                    masks: masks,
                    originalFileName: shot.originalFileName,
                    index: index,
                    settings: settings,
                    destinationDirectory: folder,
                    replacing: repeatPolicy == .replace ? ledger.replaceableFile(for: shot) : nil)
            }
            if let saver { item.deliver = { try await saver.save($0) } }
            item.finishedFile = {
                // Anything unreadable here means "not known to be finished":
                // the normal path runs and reports the problem itself.
                guard let state = try? knownState ?? store.loadEditState(for: shot.id),
                    let strokes = RPEngineFeatureFlags.manualMask
                        ? try? knownStrokes ?? store.loadManualMaskStrokes(for: shot.id) : []
                else { return nil }
                return ledger.finishedFile(for: shot, editState: state, strokes: strokes)
            }
            item.didExport = { job, result in
                do {
                    try ledger.record(job, result: result, for: shot)
                } catch {
                    // The photo is exported; only the memory of it is lost.
                    Self.log.error(
                        "export log not saved for \(shot.originalFileName, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
            return item
        }
    }

    /// The shot's masks: the canvas's when it is the open shot (topped up from
    /// `source` if its subject/body masks were still being computed), else
    /// `source`'s. The open shot's brush is always `knownStrokes` — the
    /// document in memory. Logged in the same shape as the face line.
    nonisolated private static func masks(
        for shot: Shot, preview: ExportPreview, editState: EditState,
        known: ExportMasks?, knownComplete: Bool, knownStrokes: [ManualMaskStroke]?,
        source: any ExportMaskSource, index: Int
    ) async throws -> ExportMasks {
        var masks: ExportMasks
        var notes: [String] = []
        let origin: String
        if let known, knownComplete {
            masks = known
            origin = "canvas"
        } else if let known {
            // Subject/body built now (the brush is the document's, below).
            let built = try await source.masks(
                for: shot, preview: preview, editState: editState)
            notes = built.notes
            let hasBuilt = built.masks.hasRasterMasks
            masks = ExportMasks(
                referenceSize: hasBuilt ? built.masks.referenceSize : known.referenceSize,
                subjectMask: built.masks.subjectMask,
                bodySkinMask: built.masks.bodySkinMask,
                hairMask: built.masks.hairMask,
                clothesMask: built.masks.clothesMask,
                localCoverage: built.masks.localCoverage)
            origin = "canvas brush + analysed"
        } else {
            let built = try await source.masks(
                for: shot, preview: preview, editState: editState)
            notes = built.notes
            masks = built.masks
            origin = "analysed"
        }
        if let knownStrokes {
            // The open shot: the document in memory, not whatever the disk or
            // the canvas session said.
            masks.brushStrokes = RPEngineFeatureFlags.manualMask ? knownStrokes : []
        }
        var present: [String] = []
        if !masks.brushStrokes.isEmpty { present.append("brush(\(masks.brushStrokes.count))") }
        if masks.subjectMask != nil { present.append("subject") }
        if masks.bodySkinMask != nil { present.append("bodySkin") }
        if masks.hairMask != nil { present.append("hair") }
        if !masks.localCoverage.isEmpty { present.append("local(\(masks.localCoverage.count))") }
        log.log(
            """
            export [\(index, privacy: .public)] \(shot.originalFileName, privacy: .public): \
            masks [\(present.joined(separator: ","), privacy: .public)] on \
            \(Int(masks.referenceSize.width), privacy: .public)×\
            \(Int(masks.referenceSize.height), privacy: .public) (\(origin, privacy: .public))
            """)
        for note in notes {
            log.error("export \(shot.originalFileName, privacy: .public): \(note, privacy: .public)")
        }
        return masks
    }

    private static func maskSource(for model: EditorModel) -> any ExportMaskSource {
        PreviewMaskSource(
            store: model.store,
            subjectProvider: model.live?.subjectProvider ?? NoSubjectMaskProvider(),
            faceProvider: model.live?.faceProvider ?? NoFaceInputProvider())
    }

    /// `nil` when there is no provider or it is the "no faces, ever" one —
    /// then decoding a preview per photo would buy nothing.
    private static func faceSource(for live: LivePreviewController?) -> (any ExportFaceSource)? {
        guard let provider = live?.faceProvider, !(provider is NoFaceInputProvider) else {
            return nil
        }
        return PreviewFaceSource(provider: provider)
    }

    // MARK: - Logging

    nonisolated static func logResult(_ result: ExportResult, position: Int, total: Int) {
        log.log(
            """
            export [\(position, privacy: .public)/\(total, privacy: .public)] wrote \
            \(result.url.path, privacy: .public) \
            (\(result.byteCount, privacy: .public) B, \
            \(Int(result.pixelSize.width), privacy: .public)×\
            \(Int(result.pixelSize.height), privacy: .public), \
            \(result.writtenBitsPerComponent, privacy: .public)-bit, \
            nodes \(result.nodes.joined(separator: "→"), privacy: .public), \
            masks \(result.appliedMasks.isEmpty ? "none" : result.appliedMasks.joined(separator: ","), privacy: .public)) in \
            \(String(format: "%.0f", result.timings.total), privacy: .public) ms \
            [decode \(String(format: "%.0f", result.timings.decode), privacy: .public) \
            upload \(String(format: "%.0f", result.timings.upload), privacy: .public) \
            graph \(String(format: "%.0f", result.timings.graph), privacy: .public) \
            readback \(String(format: "%.0f", result.timings.readback), privacy: .public) \
            finish \(String(format: "%.0f", result.timings.resizeAndSharpen), privacy: .public) \
            encode \(String(format: "%.0f", result.timings.encode), privacy: .public) \
            write \(String(format: "%.0f", result.timings.write), privacy: .public)]
            """)
        for note in result.notes {
            log.log("export note: \(note, privacy: .public)")
        }
    }
}

// MARK: - The sheet's pills, as engine settings

extension ExportOptions {
    /// The four pill rows, translated into what `ExportRenderer` takes.
    ///
    /// One choice the pills do not offer and this makes for them:
    ///
    /// * **Bit depth follows the container.** There is no depth row in the
    ///   mockup, and the only format that can hold 16 bits *and* is chosen for
    ///   that reason is TIFF. JPEG is 8 bits by definition; HEIF stays 8 because
    ///   a 16-bit request there is not honoured by the encoder anyway and would
    ///   only produce a note saying so.
    public var engineSettings: ExportSettings {
        ExportSettings(
            format: engineFormat,
            bitDepth: engineFormat == .tiff ? .sixteen : .eight,
            quality: quality.rawValue,
            resize: engineResize,
            sharpen: Double(sharpen.rawValue),
            colorProfile: colorSpace == .displayP3 ? .displayP3 : .sRGB,
            namingTemplate: ExportNaming.defaultTemplate)
    }

    private var engineFormat: ExportSettings.Format {
        switch format {
        case .jpeg: .jpeg
        case .heif: .heif
        case .tiff: .tiff
        }
    }

    private var engineResize: ExportSettings.Resize {
        switch size {
        case .original: .original
        case .long4000: .longestEdge(4000)
        case .long2048: .longestEdge(2048)
        case .long1080: .longestEdge(1080)
        }
    }
}
