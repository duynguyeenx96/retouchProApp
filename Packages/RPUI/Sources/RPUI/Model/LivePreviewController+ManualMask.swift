import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// The canvas's half of "Cọ mask thủ công" (docs/PLAN.md §6.1, docs/ADR-0019):
/// the calls a touch handler makes, and the one rule they all share — **after
/// the session's `generation` moves, the canvas has to redraw.**
///
/// ## Why the redraw is driven by `generation` and not by the call
///
/// `ManualMaskSession` bumps `generation` on every mutation and documents it as
/// *the* signal that the painted pixels changed (`ManualMaskCoverage.generation`
/// / `RenderGateMask.gateGeneration`). Some calls move it and some do not — an
/// `extendStroke` whose point produced no new stamp paints nothing, `undo()` on
/// an empty history does nothing — so these methods compare it around the call
/// and only then bump ``LivePreviewController/version``. Redrawing
/// unconditionally would run the whole graph for a finger that moved two points,
/// and *not* redrawing would leave the last stamp of every stroke invisible
/// until the next slider move.
///
/// ## Why the paint API is here rather than in a brush controller of its own
///
/// The session is per shot and so is this class; it already owns every other
/// per-shot mask (`bodySkinMask`, `subjectMask`, `backgroundLockGate`) and it is
/// the object that assembles `RenderRequest`. A second owner would have to be
/// kept in step with `open`/`close` — which is exactly the bug class
/// `openContentHash` exists to prevent.
///
/// It is an extension in its own file so the paint surface can grow without
/// growing `LivePreviewController.swift`, which several Phase 6 features write
/// into.
///
/// ## Who owns the strokes (2026-09-23)
///
/// Not this class. The **document** is `EditorModel.activeStrokes` — stored as
/// `edits/<shot id>.strokes.json`, undone through the shot's one history
/// (docs/ADR-0025). A finished stroke comes out of ``endManualMaskStroke()`` in
/// mask pixels and the canvas hands it to `EditorModel.recordBrushStroke`; undo,
/// redo and "Xoá mask" go the other way, through ``setManualMaskStrokes(_:)``.
/// The session here is the rasterised view of that list and keeps no history of
/// its own that anything reads.
extension LivePreviewController {

    // MARK: - State the brush UI reads

    /// `true` when this shot can be painted on: the feature flag is on and a
    /// session was built for the picture that is on screen.
    public var canPaintManualMask: Bool { observingPaint { manualMask != nil } }

    /// Finished strokes, oldest first. The brush overlay draws these; the
    /// in-flight one belongs to the view that is capturing the drag, because
    /// only it knows where the finger is between two events.
    public var manualMaskStrokes: [BrushStroke] { observingPaint { manualMask?.strokes ?? [] } }

    /// Pixel size of the open shot's mask (the decoded preview), or `nil` when
    /// there is no session — the size a finished stroke is normalised against.
    public var manualMaskPixelSize: CGSize? {
        manualMask.map { CGSize(width: $0.width, height: $0.height) }
    }
    /// `true` once anything is painted — the same condition that decides whether
    /// a gate reaches `RenderRequest.gateMasks`.
    public var hasManualMask: Bool {
        observingPaint {
            guard let manualMask else { return false }
            return !manualMask.isEmpty
        }
    }
    public var manualMaskStrokeCount: Int { observingPaint { manualMask?.strokeCount ?? 0 } }

    /// Reads ``version`` before answering, and that read is the whole point.
    ///
    /// ``ManualMaskSession`` is a plain class, not `@Observable`: it is driven
    /// from a touch handler and is deliberately lock-based rather than
    /// observation-based (an `@Observable` mutation per touch-moved event would
    /// invalidate the whole editor hierarchy sixty times a second). So SwiftUI
    /// cannot see a stroke land by watching the session — but every call that
    /// changes it goes through ``paint(_:)`` or ``endManualMaskStroke()``, both
    /// of which bump `version`, which *is* observed. Touching it here is what
    /// re-evaluates the brush bar's undo button and the canvas's overlay.
    private func observingPaint<T>(_ body: () -> T) -> T {
        _ = version
        return body()
    }

    // MARK: - Painting

    /// Starts a stroke at `point` (mask pixels).
    public func beginManualMaskStroke(at point: CGPoint, settings: ManualMaskBrushSettings) {
        paint { session in
            session.beginStroke(
                radius: settings.radiusInMaskPixels,
                hardness: settings.hardnessFraction,
                flow: settings.flowFraction,
                mode: settings.mode,
                at: BrushPoint(location: point))
        }
    }

    /// Extends the in-flight stroke. Ignored when there is none, which is what
    /// makes a stray move event after a cancelled gesture harmless.
    public func extendManualMaskStroke(to point: CGPoint) {
        paint { $0.extendStroke(to: BrushPoint(location: point)) }
    }

    /// Ends the in-flight stroke and returns it, in mask pixels, for the
    /// document (`EditorModel.recordBrushStroke`).
    ///
    /// This one redraws even though the **pixels** did not move — the last stamp
    /// was already painted by the final `extendStroke` — because what moved is
    /// the stroke list: the overlay has to start drawing the stroke from the
    /// session instead of from the view's in-flight copy.
    @discardableResult
    public func endManualMaskStroke() -> BrushStroke? {
        guard let manualMask else { return nil }
        let finished = manualMask.endStroke()
        invalidate()
        if let finished {
            manualMaskDocument.append(
                finished.normalized(
                    imageSize: CGSize(width: manualMask.width, height: manualMask.height)))
        }
        return finished
    }

    /// For a gesture the system took away mid-drag (a call arriving, a window
    /// deactivating). The stroke is thrown away and the mask repainted without
    /// it, rather than left half-drawn.
    public func cancelManualMaskStroke() {
        paint { $0.cancelStroke() }
    }

    /// Makes `strokes` (the document's stored form) the whole mask and
    /// re-rasterises it — undo, redo, "Xoá mask", and a shot's strokes arriving
    /// after its picture. A no-op, and no redraw, when the session already
    /// shows exactly this list.
    public func setManualMaskStrokes(_ strokes: [ManualMaskStroke]) {
        guard strokes != manualMaskDocument else { return }
        let old = manualMaskDocument
        manualMaskDocument = strokes
        guard let manualMask else { return }
        if old.painting(.skin) != strokes.painting(.skin) {
            replaySkinStrokes()
            invalidate()
        }
        if old.filter(\.target.retouches) != strokes.filter(\.target.retouches) {
            replaySkinPaint()
            invalidate()
        }
        if old.painting(.region) != strokes.painting(.region) {
            replayMaskCorrections()
            invalidate()
        }
        guard old.painting(.limit) != strokes.painting(.limit) else { return }
        let before = manualMask.generation
        replayManualMaskDocument(into: manualMask)
        if manualMask.generation != before { invalidate() }
    }

    // MARK: - "Thêm vùng da" / "Bớt vùng da" (docs/ADR-0039)

    public var canPaintSkin: Bool { canPaintManualMask }

    public func beginSkinStroke(
        at point: CGPoint, mode: BrushMode, settings: ManualMaskBrushSettings
    ) {
        guard let session = skinSession() else { return }
        session.beginStroke(
            radius: settings.radiusInMaskPixels, hardness: settings.hardnessFraction,
            flow: settings.flowFraction, mode: mode, at: BrushPoint(location: point))
        invalidate()
    }

    public func extendSkinStroke(to point: CGPoint) {
        guard let skinRegion else { return }
        skinRegion.extendStroke(to: BrushPoint(location: point))
        invalidate()
    }

    /// The finished stroke, in mask pixels, for `EditorModel.recordBrushStroke`.
    public func endSkinStroke() -> BrushStroke? {
        guard let skinRegion, let finished = skinRegion.endStroke() else { return nil }
        manualMaskDocument.append(
            finished.normalized(imageSize: skinRegion.pixelSize, target: .skin))
        invalidate()
        return finished
    }

    private func skinSession() -> SkinRegionSession? {
        if let skinRegion { return skinRegion }
        guard let size = manualMaskPixelSize else { return nil }
        do {
            skinRegion = try SkinRegionSession(
                context: renderer.context, width: Int(size.width), height: Int(size.height))
        } catch {
            Self.log.error(
                "skin area session failed: \(String(describing: error), privacy: .public)")
        }
        return skinRegion
    }

    func replaySkinStrokes() {
        let strokes = manualMaskDocument.painting(.skin)
        guard !strokes.isEmpty, let session = skinSession() else {
            skinRegion = nil
            return
        }
        do {
            try session.replaceStrokes(
                strokes.map { BrushStroke($0, imageSize: session.pixelSize) })
        } catch {
            Self.log.error(
                "skin area replay failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - "Cọ da" (docs/ADR-0040)

    public func beginSkinPaint(
        at point: CGPoint, painting target: ManualMaskStroke.Target,
        settings: ManualMaskBrushSettings
    ) {
        guard let session = skinPaintSession() else { return }
        do {
            try session.beginStroke(
                BrushStroke(
                    radius: settings.radiusInMaskPixels, hardness: settings.hardnessFraction,
                    flow: settings.flowFraction, mode: settings.mode,
                    points: [BrushPoint(location: point)]),
                painting: target)
        } catch {
            Self.log.error(
                "skin paint failed: \(String(describing: error), privacy: .public)")
        }
        invalidate()
    }

    public func extendSkinPaint(to point: CGPoint) {
        guard let skinPaint else { return }
        skinPaint.extendStroke(to: BrushPoint(location: point))
        invalidate()
    }

    /// The finished stroke, in mask pixels, for `EditorModel.recordBrushStroke`.
    public func endSkinPaint() -> BrushStroke? {
        guard let skinPaint, let (finished, target) = skinPaint.endStroke() else { return nil }
        manualMaskDocument.append(
            finished.normalized(imageSize: skinPaint.pixelSize, target: target))
        invalidate()
        return finished
    }

    private func skinPaintSession() -> SkinPaintSession? {
        if let skinPaint { return skinPaint }
        guard let size = manualMaskPixelSize else { return nil }
        skinPaint = SkinPaintSession(
            context: renderer.context, width: Int(size.width), height: Int(size.height))
        return skinPaint
    }

    func replaySkinPaint() {
        let strokes = manualMaskDocument.filter(\.target.retouches)
        guard !strokes.isEmpty, let session = skinPaintSession() else {
            skinPaint = nil
            return
        }
        do {
            try session.replaceStrokes(strokes)
        } catch {
            Self.log.error(
                "skin paint replay failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// One line per finished stroke, for the device console.
    ///
    /// This is how the brush gets the measurement ADR-0019 asked for and the
    /// session it landed in could not take (*"no per-frame device benchmark …
    /// a ms/frame on an A-series part is required before it is turned on"*):
    /// `paintMilliseconds` is the main-thread cost of the whole drag — every
    /// `begin`/`extend` call the finger produced — and ``medianRenderMilliseconds``
    /// is what the canvas actually redrew at **while a gate was attached**, next
    /// to the same number taken before the first stroke as the control.
    ///
    /// It logs rather than accumulating a statistic, because the file that gets
    /// filed is `Research/bench/p6-manual-mask-device.json`, written from the
    /// console output, not from a number the app kept in memory
    /// (docs/PLAN.md §5: never conclude from a screenshot).
    public func logManualMaskStroke(points: Int, paintMilliseconds: Double) {
        let paint = String(format: "%.2f", paintMilliseconds)
        let perPoint = String(format: "%.3f", points > 0 ? paintMilliseconds / Double(points) : 0)
        let render = String(format: "%.2f", medianRenderMilliseconds)
        Self.log.log(
            """
            manual mask stroke: \(points, privacy: .public) points, \
            paint \(paint, privacy: .public) ms (\(perPoint, privacy: .public) ms/point), \
            strokes \(self.manualMaskStrokeCount, privacy: .public), \
            gated redraw median \(render, privacy: .public) ms, \
            nodes \(self.lastNodes.joined(separator: "→"), privacy: .public)
            """)
    }

    /// Runs `body` on the session, then redraws **only if the pixels moved**.
    /// Returns whether they did.
    @discardableResult
    private func paint(_ body: (ManualMaskSession) -> Void) -> Bool {
        guard let manualMask else { return false }
        let before = manualMask.generation
        body(manualMask)
        guard manualMask.generation != before else { return false }
        invalidate()
        return true
    }
}
