import RPCore
import RPEngine
import SwiftUI

/// The app's scene content: Projects → Editor.
///
/// A `NavigationStack` here (unlike inside ``EditorView``) because this *is* a
/// hierarchy: you are in the projects list or in one project, never both.
/// One `PreviewImageCache` is owned at this level so moving between projects
/// does not throw away decoded thumbnails.
public struct RetouchProRootView: View {
    @State private var projects: ProjectsModel
    @State private var route: Route?
    private let cache: PreviewImageCache
    private let renderer: any PreviewRendering
    private let live: LivePreviewController?
    private let importer: (any ShotImporting)?
    private let opener: ExternalOpenCoordinator?
    private let log: @MainActor (String) -> Void

    /// - Parameters:
    ///   - renderer: decodes the file under `originals/` for the filmstrip and
    ///     for the canvas's "before" side. It ignores `EditState` on purpose —
    ///     see ``EditorModel/renderer``.
    ///   - live: the GPU canvas (Phase 2). One per process, because it owns the
    ///     open shot's textures and only one project is open at a time. `nil`
    ///     falls back to showing the decoded original, which is what happens on
    ///     a machine with no Metal device.
    ///   - importer: the Files / Photos import seam (docs/ADR-0014). `nil` hides
    ///     the import controls; the app target passes `RPImportShotImporter`.
    ///   - opener: photos handed over from outside the app — the iOS Share
    ///     Extension (docs/ADR-0017). `nil` on a build with no such entry point.
    ///   - log: where the opening of a project is written down.
    public init(
        projects: ProjectsModel = ProjectsModel(),
        renderer: any PreviewRendering = PassthroughPreviewRenderer(),
        live: LivePreviewController? = nil,
        importer: (any ShotImporting)? = nil,
        opener: ExternalOpenCoordinator? = nil,
        log: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        _projects = State(initialValue: projects)
        self.renderer = renderer
        self.live = live
        self.importer = importer
        self.opener = opener
        self.log = log
        self.cache = PreviewImageCache(renderer: EditedThumbnailRenderer(original: renderer))
    }

    fileprivate struct Route: Hashable {
        var bundleURL: URL
        /// Files to ingest as soon as the editor has opened the bundle. Empty
        /// for every ordinary navigation; non-empty only on the Share Extension
        /// path, which is the one case where opening a project and importing
        /// into it are a single user action (docs/ADR-0017).
        var pendingImport: [URL] = []
        /// Whether those files are a hand-off buffer to delete afterwards.
        var removesSourcesAfterImport: Bool = false
    }

    public var body: some View {
        NavigationStack {
            ProjectsView(cache: cache) { url in
                route = Route(bundleURL: url)
            }
            .environment(projects)
            .navigationDestination(item: $route) { route in
                ProjectScreen(
                    route: route, cache: cache, renderer: renderer, live: live,
                    importer: importer, opener: opener, log: log
                ) { self.route = nil }
            }
        }
        // Once, here, rather than by each screen (docs/ADR-0064).
        .followsAppAppearance()
        .tint(RPTheme.accent)
        .background(RPTheme.canvas)
        // Leaving a project releases its textures **whoever popped the stack**.
        // `EditorView`'s own "Projects" button is one way; a platform-supplied
        // back control is another (iOS's is hidden — see
        // `EditorView.navigationBarBackButtonHidden` — but macOS's chrome is the
        // system's to draw). Hanging the cleanup off the route rather than off
        // one button means no path out of the editor can skip it.
        .onChange(of: route) { _, newRoute in
            if newRoute == nil { live?.close() }
        }
        // The Share Extension hand-off. `initial: true` is what covers the two
        // cases the feature has to get right, without either one knowing which
        // happened: on a **cold start** the request is already pending the first
        // time this view is evaluated (the URL reaches `AppContainer` before any
        // view exists, which is why the coordinator holds it), and on a **warm
        // start** `onOpenURL` sets it while the view is already on screen and
        // the value changes.
        //
        // Deliberately *not* `.task(id: opener?.pending?.id)`: taking the
        // request clears `pending`, which changes that id, which makes SwiftUI
        // cancel the very task doing the work — halfway through creating the
        // project. An unstructured `Task` is owned by the hand-off, not by a
        // view update. `take()` still guarantees once-only.
        .onChange(of: opener?.pending?.id, initial: true) { _, _ in
            guard let opener, let request = opener.take() else { return }
            Task { await openSharedPhotos(request) }
        }
    }

    /// Creates a project for a handed-over photo and routes straight into the
    /// editor for it — no project picker, no stop at the library
    /// (docs/HANDOFF-remaining-features-2026-09-10.md §4.1).
    private func openSharedPhotos(_ request: ExternalOpenRequest) async {
        // Whatever was open has to go first: `createProject` may take a moment
        // on a slow volume, and leaving the previous project's textures alive
        // behind a new one is how the canvas ends up showing the wrong picture.
        // This is the warm-start case — on a cold start there is nothing open.
        route = nil
        guard let bundleURL = await projects.createProject(named: request.projectName) else {
            opener?.report(
                projects.lastErrorMessage
                    ?? "Không tạo được dự án cho ảnh vừa chia sẻ.")
            return
        }
        route = Route(
            bundleURL: bundleURL,
            pendingImport: request.fileURLs,
            removesSourcesAfterImport: request.removesSourcesAfterImport)
    }
}

/// One project: "Đang mở…", then the editor.
///
/// It keeps the opened project itself. While the root view did, an iPhone whose interface
/// colours had been changed could stay on "Đang mở…" for good: nothing guarantees that a
/// pushed screen is drawn again when only the state of the view that pushed it changes.
private struct ProjectScreen: View {
    let route: RetouchProRootView.Route
    let cache: PreviewImageCache
    let renderer: any PreviewRendering
    let live: LivePreviewController?
    let importer: (any ShotImporting)?
    let opener: ExternalOpenCoordinator?
    let log: @MainActor (String) -> Void
    let close: () -> Void

    @State private var editor: EditorModel?
    @State private var failure: String?
    @State private var isSlow = false

    var body: some View {
        Group {
            if let editor, editor.store.bundleURL == route.bundleURL.standardizedFileURL {
                // A hand-off route opens straight on the canvas; every other
                // route keeps the project's library as its first screen.
                EditorView(
                    model: editor, cache: cache, opensInEditor: !route.pendingImport.isEmpty,
                    close: close)
            } else if let failure {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(RPTheme.warning)
                    Text("Không mở được dự án này")
                        .font(RPTheme.text(15, weight: .semibold))
                        .foregroundStyle(RPTheme.textPrimary)
                    Text(failure)
                        .font(RPTheme.text(11.5))
                        .foregroundStyle(RPTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    RPSecondaryButton(title: "Về danh sách dự án", action: close)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RPTheme.canvas)
            } else {
                ProgressView("Đang mở…")
                    .tint(RPTheme.accent)
                    .overlay(alignment: .bottom) {
                        // The iPhone has no other way back from here.
                        if isSlow {
                            RPSecondaryButton(title: "Về danh sách dự án", action: close)
                                .fixedSize()
                                .offset(y: 56)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RPTheme.canvas)
            }
        }
        #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: route) { await open() }
        .task(id: route) {
            isSlow = false
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { isSlow = true }
        }
    }

    private func open() async {
        failure = nil
        editor = nil
        // Leaving a project must give back the previous shot's textures —
        // a 2048 px source + output is ~50 MB and there is no reason to
        // hold it while the projects list is on screen.
        live?.close()
        let started = ContinuousClock.now
        log("open project: started")
        do {
            let model = try await EditorModel.open(
                bundleURL: route.bundleURL, renderer: renderer, live: live, importer: importer)
            log("open project: ready after \(started.duration(to: .now))")
            // Left meanwhile: this one is nobody's any more.
            guard !Task.isCancelled else { return }
            editor = model
            await ingest(into: model)
        } catch {
            log("open project: failed, \(error)")
            guard !Task.isCancelled else { return }
            failure = String(describing: error)
        }
    }

    /// Copies a hand-off's files into the freshly created project and selects
    /// the first of them.
    ///
    /// Deliberately the **same** path as every other import: `EditorModel
    /// .importFiles` → RPUI's `ShotImporting` seam → RPImport's `FilesImporter`
    /// → `ShotIngestor` (docs/ADR-0003 / ADR-0014). De-duplication, the
    /// extension allow-list and RAW preservation are therefore identical to a
    /// Files import, and no second ingest path exists to keep in sync.
    private func ingest(into model: EditorModel) async {
        guard !route.pendingImport.isEmpty else { return }
        let summary = await model.importFiles(at: route.pendingImport)
        if let first = summary.importedShotIDs.first {
            await model.select(shotID: first)
        }
        opener?.report(summary.message)
        if route.removesSourcesAfterImport {
            ShareHandoff.discard(route.pendingImport)
        }
    }
}
