import CoreGraphics
import Metal
import RPCore
import RPEngine
import SwiftUI

/// The picture itself: the selected shot, zoomable and pannable, with the
/// before/after comparison and — Phase 2 — the **live GPU preview**.
///
/// ## Two pictures, two paths, on purpose
///
/// * **Sau (after)** — an `MTKView` running `RPEngine.RenderGraph` over a texture
///   uploaded once per shot (``LivePreviewMetalView``). A slider drag re-runs
///   the graph only; it does not decode, upload or re-analyse anything.
/// * **Trước (before)** — the file under `originals/` decoded by
///   `PassthroughPreviewRenderer`. That renderer ignoring `EditState` is exactly
///   what the "before" side wants, so it stayed (docs/ADR-0013).
///
/// With no Metal device, or when the graph will not build, the canvas shows the
/// decoded original for both sides and says so in a small pill rather than
/// pretending the sliders are doing something.
///
/// ## Chrome lives outside this view
///
/// Screens 1a and 1b put different things on top of the same picture — the
/// phone's face chips sit top-left of the whole canvas, the Mac's sit
/// bottom-left of the *Sau* pane only. So this view draws the photo, the
/// Trước/Sau badges and the tappable face outlines, and takes the rest as
/// ``afterPaneOverlay``; the sync / subject / compare pills belong to
/// ``PhoneEditorView``.
struct CanvasView: View {
    @Bindable var model: EditorModel
    let cache: PreviewImageCache
    /// Draw the mockup's "Trước" / "Sau" badges (screen 1b). Off on the phone,
    /// whose canvas is a single full-bleed pane.
    var showsPaneBadges = false
    /// Corner radius of each pane — 4 pt on the Mac, square on the phone.
    var paneCornerRadius: CGFloat = 0
    /// Extra chrome for the *edited* pane, e.g. the Mac's face chips.
    var afterPaneOverlay: AnyView?
    /// What the Mac editor's side panels read off this canvas. `nil` on the phone.
    var mirror: CanvasMirror?
    /// The shell's chrome, for the one thing the canvas needs from it: whether
    /// a brush is armed and what it is set to. Optional because the smoke tests and SwiftUI previews build the
    /// canvas on its own, and a canvas with no chrome simply never paints.
    var chrome: EditorChrome?

    /// The decoded original: the "before" side, the geometry everything is laid
    /// out from, and the CPU fallback when there is no live preview.
    @State private var original: PreviewImage?
    @State private var loadFailure: String?
    /// Only the preview inside the file could be read (``UnreadableDNG``).
    @State private var isPreviewOnly = false
    /// The canvas shows the camera's picture while the RAW file is still being opened.
    @State private var showsCameraPreview = false
    /// Live pinch scale on iOS, applied on top of `viewport.zoom`.
    @State private var gestureZoomBaseline: CGFloat?
    /// The stroke the finger is drawing, kept here because ``ManualMaskSession``
    /// deliberately does not expose its in-flight stroke: this view is the one
    /// that produced the points, so it already has them, and a second copy
    /// inside the session would be a second thing to keep in step with undo.
    /// It exists only to draw the overlay before the stroke is committed.
    @State private var liveStroke: BrushStroke?
    /// The line being drawn with "Xoá vật thể", in the view.
    @State private var lasso: [CGPoint] = []
    @State private var strokeTarget = ManualMaskStroke.Target.limit
    /// Main-thread milliseconds spent in `beginStroke`/`extendStroke` for the
    /// stroke in flight — the brush's half of the measurement ADR-0019 asks for
    /// before the flag goes on. Logged once per stroke, not per event.
    @State private var strokePaintMilliseconds: Double = 0
    /// Where the pointer is over the canvas while "Tẩy vết" is selected, for
    /// the brush circle. `nil` when it is elsewhere.
    @State private var healHover: CGPoint?
    @State private var retouching = RetouchHand()
    /// ⌥ and ⌘, for the outlines of "Tẩy vết".
    @State private var heldKeys: EventModifiers = []
    /// Why the last white-picker click did nothing. The Màu panel says it too, but
    /// the tool is on the toolbar and that panel may be shut.
    @State private var whiteRefusal: String?

    var body: some View {
        GeometryReader { geometry in
            let content = contentSize(in: geometry.size)
            ZStack {
                RPTheme.imageBackground

                if model.activeShot == nil {
                    emptyState
                } else if let failure = loadFailure {
                    failureState(failure)
                } else if let original {
                    imageLayer(original: original, size: geometry.size, paneSize: content)
                } else {
                    ProgressView().controlSize(.small).tint(RPTheme.accent)
                }

                if model.beforeAfter.mode == .split, original != nil, !isCropping,
                    !model.beforeAfter.showsOriginalFullFrame
                {
                    SplitHandle(
                        fraction: model.beforeAfter.splitFraction,
                        width: geometry.size.width
                    ) { x in
                        model.beforeAfter.setSplit(fromX: x, width: geometry.size.width)
                    }
                }
            }
            .contentShape(Rectangle())
            .modifier(
                CanvasInputModifier(
                    viewSize: content,
                    afterPaneOriginX: paneOriginX(in: geometry.size),
                    imageSize: layout?.size ?? .zero,
                    viewport: $model.viewport,
                    gestureZoomBaseline: $gestureZoomBaseline,
                    holdOriginal: { isHolding in
                        guard model.activeShot != nil else { return }
                        // Two panes show the original already, and a slow start
                        // to a pan must not close them.
                        if isHolding, isDualPane { return }
                        model.beforeAfter.holdOriginal(isHolding)
                    },
                    step: { delta in
                        // Two fingers, a held original and the crop are not a swipe.
                        guard gestureZoomBaseline == nil, !isCropping,
                            !model.beforeAfter.isHoldingOriginal
                        else { return }
                        Task {
                            if delta > 0 {
                                await model.selectNextShot()
                            } else {
                                await model.selectPreviousShot()
                            }
                        }
                    },
                    isBrushing: isBrushing,
                    brush: { phase, point in
                        handleBrush(
                            phase, at: point, paneSize: content,
                            paneOriginX: paneOriginX(in: geometry.size))
                    },
                    isHealing: isPickingWhite,
                    heal: { point in
                        pickWhite(at: point, size: geometry.size, paneSize: content)
                    },
                    isRetouching: isHealing,
                    retouch: { press in
                        handleRetouch(press, size: geometry.size, paneSize: content)
                    },
                    hover: { point in healHover = point }
                )
            )
            // Everything below is applied **after** the input modifier, because
            // on macOS `CanvasEventCatcher` is an `NSView` overlay that would
            // otherwise swallow every click on a face outline or a chip.
            .overlay { blemishMarksOverlay(size: geometry.size, paneSize: content) }
            .overlay { healOverlay(size: geometry.size, paneSize: content) }
            #if os(macOS)
                .onModifierKeysChanged(mask: [.option, .command]) { _, keys in heldKeys = keys }
            #endif
            .overlay { brushRing(size: geometry.size, paneSize: content) }
            .overlay { lassoLine(size: geometry.size) }
            .overlay(alignment: .top) {
                // The phone's panel is under the hand that just drew.
                if model.live?.isErasing == true {
                    canvasHint("Đang xoá vật thể…")
                } else if isDrawingLasso, lasso.isEmpty, let message = model.live?.pickMessage {
                    canvasHint(message)
                }
            }
            .overlay { cropOverlay(size: geometry.size) }
            .overlay(alignment: .top) {
                if isPickingWhite {
                    canvasHint(
                        whiteRefusal ?? "Chấm điểm trắng · bấm vào chỗ đáng lẽ phải trắng hoặc xám"
                    )
                    .onDisappear { whiteRefusal = nil }
                }
            }
            .overlay { faceOutlines(size: geometry.size, paneSize: content) }
            .overlay(alignment: .bottomLeading) {
                // Masks have their own people.
                if let afterPaneOverlay, !model.beforeAfter.showsOriginalFullFrame,
                    chrome?.macTool != .mask, chrome?.macTool != .erase
                {
                    afterPaneOverlay
                        .padding(.leading, isDualPane ? content.width + gap + 12 : 12)
                        .padding(.bottom, 12)
                }
            }
            // Clear of the face chips in the corner below.
            .overlay(alignment: .bottom) {
                livePreviewWarning.padding(.bottom, afterPaneOverlay == nil ? 0 : 34)
            }
            .onAppear { adopt(size: content) }
            .onChange(of: content) { _, size in adopt(size: size) }
            .onChange(of: layout?.size) { _, _ in adopt(size: content) }
            .onChange(of: layout, initial: true) { _, layout in mirror?.layout = layout }
            // The crop tool shows the whole photo, and what is left of it after.
            .onChange(of: isCropping) { _, _ in
                if let layout { model.viewport.fit(imageSize: layout.size, in: fitArea(content)) }
            }
            // Opening a photo resets the viewport to "fit, 100 %". Shots from one
            // camera share a pixel size, so neither line above would fire then.
            .onChange(of: model.viewport) { _, viewport in
                if viewport.isFittingToWindow { adopt(size: content) }
            }
        }
        .task(id: taskKey) { await load() }
        .onChange(of: model.activeShot?.id) { _, _ in
            retouching.press = nil
            chrome?.forgetRetouching()
        }
        .onChange(of: chrome?.tintsSkin ?? false, initial: true) { _, tints in
            model.live?.showsSkinArea = tints
        }
        .onChange(of: chrome?.macTool) { _, tool in
            if tool != .erase { model.live?.forgetPick() }
        }
        .onChange(of: chrome?.tintedMask, initial: true) { _, mask in
            model.live?.tintedMask = mask
        }
        .onChange(of: chrome?.tintsMakeup ?? false, initial: true) { _, tints in
            model.live?.showsMakeupArea = tints
        }
        .onChange(of: chrome?.tintedSkinPaint, initial: true) { _, target in
            model.live?.showsSkinPaint = target
        }
    }

    /// The size one pane gets. In the Mac's dual-pane comparison the picture is
    /// fitted into **half** the canvas, so "Fit" means fit inside the pane the
    /// user is actually looking at — not inside the whole canvas and then
    /// clipped.
    private func contentSize(in size: CGSize) -> CGSize {
        guard isDualPane else { return size }
        return CGSize(
            width: max(1, (size.width - RPTheme.Metrics.macCanvasGap) / 2), height: size.height)
    }

    private var isDualPane: Bool {
        model.beforeAfter.mode == .sideBySide && !isCropping
    }

    /// `true` while the crop tool shows the whole photo with the rectangle on it.
    private var isCropping: Bool {
        chrome?.macTool == .crop && model.activeShot != nil
    }

    /// What the canvas shows of the photo: its crop, or all of it while the crop
    /// tool is on (docs/ADR-0031). Everything is laid out from `size`; a point on
    /// the photo goes through ``CropFrame/imagePoint(_:)`` or its inverse.
    private var layout: CropFrame? {
        guard let original else { return nil }
        let size = original.pixelSize
        let lens = LensSettings(model.activeEditState.visible).warp(
            profile: model.live?.lensProfile, imageSize: size)
        return isCropping
            ? .whole(model.crop, imageSize: size, lens: lens)
            : .cropped(model.crop, imageSize: size, lens: lens)
    }

    /// Where ``layout`` sits in a pane.
    private func layoutFrame(_ layout: CropFrame, in paneSize: CGSize) -> CGRect {
        model.viewport.imageFrame(imageSize: layout.size, viewSize: paneSize)
    }

    private var gap: CGFloat { RPTheme.Metrics.macCanvasGap }

    // MARK: - Layers

    @ViewBuilder
    private func imageLayer(original: PreviewImage, size: CGSize, paneSize: CGSize) -> some View {
        let frame = layout.map { layoutFrame($0, in: paneSize) } ?? .zero

        let isPeeking = model.beforeAfter.showsOriginalFullFrame

        if isDualPane {
            HStack(spacing: RPTheme.Metrics.macCanvasGap) {
                pane(badge: .before) { picture(original, frame: frame, in: paneSize) }
                pane(badge: .after) { editedPicture(original, frame: frame, in: paneSize) }
            }
        } else if model.beforeAfter.mode == .split && !isCropping && !isPeeking {
            ZStack {
                editedPicture(original, frame: frame, in: size)
                picture(original, frame: frame, in: size)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: size.width * model.beforeAfter.splitFraction)
                    }
                    .overlay(alignment: .topLeading) {
                        if showsPaneBadges { badge(.before).padding(10) }
                    }
            }
        } else {
            pane(badge: isPeeking ? .before : nil) { peekable(original, frame: frame, in: size) }
        }
    }

    /// The edited picture, with the original laid over it in the same place while
    /// it is held up. The edited one stays underneath: neither its size nor its
    /// zoom moves, and it is there again at once.
    private func peekable(_ original: PreviewImage, frame: CGRect, in size: CGSize) -> some View {
        ZStack {
            editedPicture(original, frame: frame, in: size)
            if model.beforeAfter.showsOriginalFullFrame {
                picture(original, frame: frame, in: size).background(RPTheme.imageBackground)
            }
        }
    }

    private enum PaneBadge { case before, after }

    @ViewBuilder
    private func pane(badge kind: PaneBadge?, @ViewBuilder content: () -> some View) -> some View {
        content()
            .background(RPTheme.imageBackground)
            .clipShape(RoundedRectangle(cornerRadius: paneCornerRadius))
            .overlay(alignment: .topLeading) {
                if showsPaneBadges || model.beforeAfter.showsOriginalFullFrame, let kind {
                    badge(kind).padding(10)
                }
            }
    }

    private func badge(_ kind: PaneBadge) -> some View {
        Text(kind == .before ? "Trước" : "Sau")
            .font(RPTheme.text(11.5, weight: .medium))
            .foregroundStyle(kind == .before ? RPTheme.textPrimary : RPTheme.onAccent)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                kind == .before ? AnyShapeStyle(RPTheme.overlayBadge)
                    : AnyShapeStyle(RPTheme.accent.opacity(0.9)),
                in: RoundedRectangle(cornerRadius: 6))
    }

    /// The edited side. An `MTKView` when the GPU path is up, otherwise the
    /// decoded original — never a fake.
    @ViewBuilder
    private func editedPicture(_ fallback: PreviewImage, frame: CGRect, in size: CGSize)
        -> some View
    {
        if let live = model.live, live.isReady {
            // `live.version` is read *here*, in the body, so that a slider move
            // re-evaluates this view and the representable's `update` fires.
            // See `LivePreviewMetalView.version`.
            LivePreviewMetalView(
                controller: live, version: live.version, imageFrame: frame, crop: layout,
                onDidRender: mirror.map { mirror in { mirror.didRender($0) } }
            )
            .frame(width: size.width, height: size.height)
            .clipped()
        } else {
            picture(fallback, frame: frame, in: size)
        }
    }

    private func picture(_ image: PreviewImage, frame: CGRect, in size: CGSize) -> some View {
        // The photo at the canvas's scale, then turned and moved so the shown
        // part lands on `frame`.
        let layout = layout ?? .cropped(PhotoCrop(), imageSize: image.pixelSize)
        let scale = max(frame.width / max(1, layout.size.width), 0.0001)
        let place = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
            .concatenating(layout.toImage.inverted())
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        return Image(decorative: image.cgImage, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(
                width: max(1, layout.imageSize.width * scale),
                height: max(1, layout.imageSize.height * scale)
            )
            .transformEffect(place)
            .frame(
                width: max(1, frame.width), height: max(1, frame.height), alignment: .topLeading
            )
            .clipped()
            .position(x: frame.midX, y: frame.midY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }

    // MARK: - The mask brush (docs/PLAN.md §6.1, docs/ADR-0019)

    /// `true` when a drag on this canvas paints instead of panning.
    ///
    /// Four conditions, and each one removes a way for the brush to be armed
    /// over something it cannot paint: the user asked for it, the flag is on and
    /// a session exists for this shot, there is a picture, and the canvas is not
    /// showing the untouched original (painting a mask onto the "Trước" side
    /// would be painting onto a picture the mask does not change).
    private var isBrushing: Bool { isPaintingMask || isDrawingLasso }

    /// `true` while a drag draws round something to delete (docs/ADR-0066).
    private var isDrawingLasso: Bool {
        chrome?.macTool == .erase && original != nil && model.live?.isReady == true
            && !model.beforeAfter.showsOriginalFullFrame
    }

    private var isPaintingMask: Bool {
        guard chrome?.isPainting == true, original != nil,
            !model.beforeAfter.showsOriginalFullFrame
        else { return false }
        return model.live?.canPaintManualMask ?? false
    }

    /// x of the *edited* pane inside the canvas — half a canvas plus the gap in
    /// the Mac's dual-pane comparison, 0 everywhere else. The same origin the
    /// face outlines use, for the same reason.
    private func paneOriginX(in size: CGSize) -> CGFloat {
        isDualPane ? (size.width + RPTheme.Metrics.macCanvasGap) / 2 : 0
    }

    /// One touch / pointer event of a stroke, translated into mask pixels and
    /// handed to the session.
    ///
    /// The conversion is the UI's job and only the UI can do it: the session
    /// takes points in **mask pixels** (ADR-0019 §1) and only this view knows the
    /// zoom, the pan and which pane the picture is in.
    private func handleBrush(
        _ phase: CanvasBrushPhase, at viewPoint: CGPoint, paneSize: CGSize,
        paneOriginX: CGFloat
    ) {
        guard let live = model.live, let chrome, let layout else { return }
        if !lasso.isEmpty || isDrawingLasso {
            drawLasso(phase, at: viewPoint, live: live, layout: layout, chrome: chrome) {
                layoutFrame(layout, in: paneSize).offsetBy(dx: paneOriginX, dy: 0)
            }
            return
        }
        if phase == .ended {
            endStroke(live: live)
            return
        }
        guard
            let shown = ManualMaskBrushGeometry.maskPoint(
                viewPoint: viewPoint, paneOriginX: paneOriginX,
                imageSize: layout.size, frame: layoutFrame(layout, in: paneSize))
        else { return }
        // The mask works on the face before it is reshaped.
        let traced = layout.imagePoint(shown)
        let point = live.warpMap?.original(traced) ?? traced

        let start = CFAbsoluteTimeGetCurrent()
        switch phase {
        case .began:
            let settings = chrome.brushInHand
            if let target = chrome.skinPaint {
                strokeTarget = target
                model.showSkinPaint()
                live.beginSkinPaint(at: point, painting: target, settings: settings)
            } else if let mode = chrome.skinBrush {
                strokeTarget = .skin
                live.beginSkinStroke(at: point, mode: mode, settings: settings)
            } else if let mode = chrome.maskBrush, let mask = chrome.pickedMask {
                strokeTarget = .region
                var brush = settings
                brush.mode = mode
                live.beginMaskCorrection(at: point, of: mask, settings: brush)
            } else {
                return
            }
            var stroke = BrushStroke(
                radius: settings.radiusInMaskPixels, hardness: settings.hardnessFraction,
                flow: settings.flowFraction, mode: settings.mode)
            stroke.points = [BrushPoint(location: point)]
            liveStroke = stroke
            strokePaintMilliseconds = 0
        case .moved:
            // A move with no stroke in flight is a drag that started somewhere
            // the brush refused (the "Trước" pane): ignored rather than started
            // half-way through.
            guard liveStroke != nil else { return }
            switch strokeTarget {
            case .skin: live.extendSkinStroke(to: point)
            case .limit: break
            case .smooth, .redness, .evenTone, .lighten, .darken, .fuzz: live.extendSkinPaint(to: point)
            case .region: live.extendMaskCorrection(to: point)
            }
            liveStroke?.points.append(BrushPoint(location: point))
        case .ended:
            return
        }
        strokePaintMilliseconds += (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    /// A line round something, or a click on it.
    private func drawLasso(
        _ phase: CanvasBrushPhase, at viewPoint: CGPoint, live: LivePreviewController,
        layout: CropFrame, chrome: EditorChrome, frame: () -> CGRect
    ) {
        switch phase {
        case .began: lasso = [viewPoint]
        case .moved:
            // Every pixel of a slow hand is no better a line.
            if let last = lasso.last, hypot(last.x - viewPoint.x, last.y - viewPoint.y) >= 2 {
                lasso.append(viewPoint)
            }
        case .ended:
            let drawn = lasso
            lasso = []
            let (frame, size) = (frame(), live.sourceSize)
            guard let first = drawn.first, frame.width > 0, frame.height > 0, size.width > 0 else { return }
            let warp = live.warpMap
            let points = drawn.map { point -> CGPoint in
                // Past the edge of the photo is its edge.
                let shown = CGPoint(
                    x: min(max((point.x - frame.minX) / frame.width, 0), 1) * layout.size.width,
                    y: min(max((point.y - frame.minY) / frame.height, 0), 1) * layout.size.height)
                let traced = layout.imagePoint(shown)
                let at = warp?.original(traced) ?? traced
                return CGPoint(
                    x: min(max(at.x / size.width, 0), 1), y: min(max(at.y / size.height, 0), 1))
            }
            let reach = drawn.map { hypot($0.x - first.x, $0.y - first.y) }.max() ?? 0
            if reach < 6 {
                guard chrome.eraseLasso == .things, frame.contains(first) else { return }
                Task { await live.pick(at: points[0]) }
            } else if points.count > 2 {
                Task { await live.pick(inside: points, as: chrome.eraseLasso) }
            }
        }
    }

    @ViewBuilder
    private func lassoLine(size: CGSize) -> some View {
        if lasso.count > 1 {
            let line = Path { path in
                path.addLines(lasso)
                path.closeSubpath()
            }
            ZStack {
                line.fill(.white.opacity(0.08))
                line.stroke(.black.opacity(0.5), lineWidth: 3)
                line.stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.4, dash: [5, 3]))
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    private func endStroke(live: LivePreviewController) {
        guard let stroke = liveStroke else { return }
        // The finished stroke becomes part of the shot's document — saved to
        // `edits/<id>.strokes.json` and one step of the shot's history
        // (docs/ADR-0025) — not something the canvas keeps to itself.
        if let size = live.manualMaskPixelSize {
            if strokeTarget == .region {
                if let (finished, mask) = live.endMaskCorrection() {
                    model.recordBrushStroke(
                        finished, maskSize: size, target: .region, maskID: mask)
                }
            } else if let finished = strokeTarget == .skin
                ? live.endSkinStroke() : live.endSkinPaint()
            {
                model.recordBrushStroke(finished, maskSize: size, target: strokeTarget)
            }
        }
        live.logManualMaskStroke(
            points: stroke.points.count, paintMilliseconds: strokePaintMilliseconds)
        liveStroke = nil
        strokePaintMilliseconds = 0
    }

    // MARK: - "Tẩy vết" (docs/PLAN.md Phase 5 M2, docs/ADR-0028)

    /// `true` when a click on this canvas adds / removes a spot. The mask
    /// brush wins if both are somehow armed (``EditorChrome`` keeps them
    /// exclusive), and there must be a picture that is not the full-frame
    /// original peek.
    private var isHealing: Bool {
        guard chrome?.macTool == .heal, original != nil,
            model.activeShot != nil, !model.beforeAfter.showsOriginalFullFrame
        else { return false }
        return true
    }

    /// The radius (long-side fraction) the next click will use.
    private var healRadius: Double {
        chrome.map(model.retouchRadius) ?? model.defaultBlemishRadius
    }

    /// One mouse event of "Tẩy vết" (docs/ADR-0053). A plain press always paints,
    /// also on top of what was painted before. ⌥ picks the source, or with Xoá takes
    /// a stroke away; ⌘ picks a stroke, whose source can then be dragged.
    private func handleRetouch(_ press: RetouchPress, size: CGSize, paneSize: CGSize) {
        guard let chrome, let original else { return }
        func photo(_ at: CGPoint) -> CGPoint? {
            photoPixel(at: at, size: size, paneSize: paneSize).flatMap {
                BlemishBrush.normalized($0, imageSize: original.pixelSize)
            }
        }
        /// Kept in its pane: past the gap lies the same photo again.
        func photo(_ at: CGPoint, paneX: CGFloat) -> CGPoint? {
            photo(CGPoint(x: min(paneX + paneSize.width, max(paneX, at.x)), y: at.y))
        }
        switch press {
        case .began(let at, let key):
            guard let point = photo(at) else { return }
            let edited = paneOriginX(in: size)
            let paneX = at.x >= edited ? edited : 0
            chrome.retouchMessage = nil
            let strokes = model.retouchStrokes
            // A button of the panel instead of a key.
            let tap = key == .none ? chrome.retouchTap : .none
            let key = tap == .none ? key : tap
            chrome.retouchTap = .none
            switch key {
            case .option:
                retouching.press = .done
                if !chrome.retouchMode.picksSource {
                    chrome.pickedRetouch = nil
                    Task {
                        if await !model.removeRetouching(at: point), tap != .none {
                            chrome.retouchTap = tap
                            chrome.retouchMessage = RetouchWords.nothingThere
                        }
                    }
                } else {
                    chrome.pickedRetouch = nil
                    chrome.retouchAnchor = point
                }
                return
            case .command, .none:
                // Of a stroke of Vá it can be dragged at once: that is what it is for.
                if let index = chrome.pickedRetouch, strokes.indices.contains(index),
                    strokes[index].sourceContains(point),
                    key == .command || chrome.changesPickedRetouch || strokes[index].mode == .heal
                {
                    retouching.press = .movingSource(
                        index, from: strokes[index].offset, grabbed: point, paneX: paneX)
                    return
                }
                if key == .command {
                    retouching.press = .done
                    chrome.pickRetouch(RetouchStrokes.index(at: point, in: strokes))
                    if let index = chrome.pickedRetouch {
                        chrome.retouchMode = strokes[index].mode
                    } else if tap != .none {
                        chrome.retouchTap = tap
                        chrome.retouchMessage = RetouchWords.nothingThere
                    }
                    return
                }
            }
            beginPainting(at: point, paneX: paneX)
        case .moved(let at):
            switch retouching.press {
            case .painting(var points, let paneX):
                guard let point = photo(at, paneX: paneX) else { return }
                points.append(point)
                retouching.press = .painting(points, paneX: paneX)
            case .copying(let index, let shot, var points, let paneX):
                guard model.activeShot?.id == shot, let point = photo(at, paneX: paneX)
                else { return }
                points.append(point)
                retouching.press = .copying(index, shot: shot, points, paneX: paneX)
                model.changeRetouchStroke(at: index) {
                    $0.points = RetouchStroke.simplified(points, radius: $0.radius)
                }
            case .movingSource(let index, let from, let grabbed, let paneX):
                guard let point = photo(at, paneX: paneX) else { return }
                let whole = original.pixelSize
                let longSide = max(whole.width, whole.height)
                model.moveRetouchSource(
                    at: index,
                    to: CGVector(
                        dx: from.dx + point.x - grabbed.x, dy: from.dy + point.y - grabbed.y),
                    in: CGSize(width: whole.width / longSide, height: whole.height / longSide))
            case .done, nil: break
            }
        case .ended(let moved):
            let press = retouching.press
            retouching.press = nil
            switch press {
            case .painting(let points, _):
                paintRetouch(moved ? points : [points[0]])
            case .copying(let index, let shot, _, _):
                if model.activeShot?.id == shot {
                    chrome.pickedRetouch = index
                    Task { await model.commitEditState() }
                }
            case .movingSource(_, _, let grabbed, let paneX):
                // A click that only happened to fall on the source is one like any other.
                if moved {
                    Task { await model.commitEditState() }
                } else {
                    beginPainting(at: grabbed, paneX: paneX)
                    handleRetouch(.ended(moved: false), size: size, paneSize: paneSize)
                }
            case .done, nil: break
            }
        case .cancelled:
            switch retouching.press {
            case .movingSource: Task { await model.commitEditState() }
            case .copying(let index, let shot, _, _):
                if model.activeShot?.id == shot { model.dropRetouchStroke(at: index) }
            default: break
            }
            retouching.press = nil
        }
    }

    /// With a source from ⌥ the stroke shows as it is painted; without one the source
    /// is looked for once the shape is known.
    private func beginPainting(at point: CGPoint, paneX: CGFloat) {
        guard let chrome else { return }
        chrome.pickedRetouch = nil
        guard let anchor = chrome.retouchAnchor, let shot = model.activeShot?.id else {
            if chrome.retouchMode == .clone {
                retouching.press = .done
                chrome.retouchMessage = RetouchWords.needsSource()
            } else {
                retouching.press = .painting([point], paneX: paneX)
            }
            return
        }
        let way =
            (chrome.retouchMode == .clone ? chrome.retouchAnchorWay : nil)
            ?? CGVector(dx: anchor.x - point.x, dy: anchor.y - point.y)
        let index = model.beginRetouchStroke(
            RetouchStroke(
                mode: chrome.retouchMode, points: [point], radius: healRadius, offset: way,
                feather: chrome.retouchFeather, opacity: chrome.retouchOpacity))
        guard let index else {
            retouching.press = .done
            chrome.retouchMessage = Self.tooManyStrokes
            return
        }
        if chrome.retouchMode == .clone { chrome.retouchAnchorWay = way }
        retouching.press = .copying(index, shot: shot, [point], paneX: paneX)
    }

    private static let tooManyStrokes =
        "Ảnh này đã có \(RetouchStrokes.maximumCount) vết, là mức nhiều nhất."

    private func paintRetouch(_ points: [CGPoint]) {
        guard let chrome else { return }
        let id = UUID()
        retouching.waiting[id] = points
        Task {
            let result = await model.addRetouchStroke(
                points, mode: chrome.retouchMode, radius: healRadius,
                feather: chrome.retouchFeather, opacity: chrome.retouchOpacity,
                takesAll: chrome.hairTakesAll, picture: original?.cgImage)
            retouching.waiting[id] = nil
            switch result {
            case .added(let index): chrome.pickedRetouch = index
            case .noSource:
                chrome.retouchMessage =
                    "Ảnh không còn chỗ nào đủ rộng để lấy mẫu cho vết này. Thu nhỏ cọ rồi tô lại từng đoạn ngắn."
            case .full:
                chrome.retouchMessage = Self.tooManyStrokes
            case .gone: break
            }
        }
    }

    /// The photo pixel under a click on either pane, or `nil` off the picture.
    /// On the edited one the lens correction and a reshaped face have moved it,
    /// so the click is traced back.
    private func photoPixel(at viewPoint: CGPoint, size: CGSize, paneSize: CGSize) -> CGPoint? {
        guard let layout else { return nil }
        let isEdited = viewPoint.x >= paneOriginX(in: size)
        let point = BlemishBrush.imagePoint(
            viewPoint: viewPoint, paneWidth: paneSize.width,
            afterPaneOriginX: paneOriginX(in: size), imageSize: layout.size,
            frame: layoutFrame(layout, in: paneSize)
        ).map((isEdited ? layout : layout.withoutLens).imagePoint)
        guard let point, isEdited, let warp = model.live?.warpMap else { return point }
        return warp.original(point)
    }

    /// The brush circle under the pointer, and what was painted before while ⌥ or ⌘
    /// is held to point at it (``EditorChrome/outlinesRetouching(option:command:)``). Drawn over the "Sau" pane and, in the dual-pane comparison, over
    /// "Trước" too (a click there means the same image point —
    /// ``BlemishBrush/imagePoint(viewPoint:paneWidth:afterPaneOriginX:imageSize:frame:)``).
    @ViewBuilder
    private func healOverlay(size: CGSize, paneSize: CGSize) -> some View {
        if isHealing, let original, let layout {
            let imageSize = layout.size
            let frame = layoutFrame(layout, in: paneSize)
            let longSide = max(original.pixelSize.width, original.pixelSize.height)
            let origins: [CGFloat] = isDualPane ? [0, paneOriginX(in: size)] : [0]
            let spots = outlinesRetouching ? model.blemishSpots : []
            let warp = spots.isEmpty ? nil : model.live?.warpMap
            ZStack(alignment: .topLeading) {
                ForEach(Array(origins.enumerated()), id: \.offset) { index, originX in
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(spots.enumerated()), id: \.offset) { _, spot in
                            let point = CGPoint(x: spot.x * longSide, y: spot.y * longSide)
                            let isEdited = index == origins.count - 1
                            let shown = isEdited ? warp?.edited(point) : nil
                            let centre = ManualMaskBrushGeometry.viewPoint(
                                maskPoint: (isEdited ? layout : layout.withoutLens)
                                    .outputPoint(ofImage: shown ?? point),
                                imageSize: imageSize, frame: frame)
                            let r = ManualMaskBrushGeometry.viewLength(
                                maskLength: spot.radius * Double(longSide), imageSize: imageSize,
                                frame: frame)
                            Circle()
                                .stroke(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .frame(width: max(4, 2 * r), height: max(4, 2 * r))
                                .position(x: originX + centre.x, y: centre.y)
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipShape(PaneRect(x: originX, width: paneSize.width))
                }
                retouchOverlay(size: size, paneSize: paneSize, layout: layout, longSide: longSide)
                if let hover = healHover {
                    let r = ManualMaskBrushGeometry.viewLength(
                        maskLength: healRadius * Double(longSide), imageSize: imageSize,
                        frame: frame)
                    Circle()
                        .stroke(.black.opacity(0.5), lineWidth: 3)
                        .overlay(Circle().stroke(.white.opacity(0.95), lineWidth: 1.2))
                        .frame(width: max(4, 2 * r), height: max(4, 2 * r))
                        .position(hover)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                // Top, not bottom: the bottom edge already carries the face
                // chips ("Mặt 1") and the live-preview warning.
                canvasHint(chrome?.retouchMessage ?? retouchHint)
            }
        }
    }

    private var outlinesRetouching: Bool {
        chrome?.outlinesRetouching(
            option: heldKeys.contains(.option), command: heldKeys.contains(.command)) ?? false
    }

    private var retouchHint: String {
        RetouchWords.hint(
            mode: chrome?.retouchMode ?? .remove, hasSource: chrome?.retouchAnchor != nil,
            tap: chrome?.retouchTap ?? .none)
    }

    /// Where the brush would take its picture from: it goes along with the pointer
    /// once a stroke has tied the two together.
    private func retouchSource(size: CGSize, paneSize: CGSize, longSide: CGFloat) -> CGPoint? {
        guard let chrome, let anchor = chrome.retouchAnchor else { return nil }
        var way = chrome.retouchMode == .clone ? chrome.retouchAnchorWay : nil
        if case .copying(let index, _, _, _) = retouching.press,
            model.retouchStrokes.indices.contains(index)
        {
            way = model.retouchStrokes[index].offset
        }
        guard let way, let hover = healHover,
            let pixel = photoPixel(at: hover, size: size, paneSize: paneSize)
        else { return anchor }
        return CGPoint(x: pixel.x / longSide + way.dx, y: pixel.y / longSide + way.dy)
    }

    private func retouchOverlay(
        size: CGSize, paneSize: CGSize, layout: CropFrame, longSide: CGFloat
    ) -> some View {
        let frame = layoutFrame(layout, in: paneSize)
        let origins: [CGFloat] = isDualPane ? [0, paneOriginX(in: size)] : [0]
        let warp = model.live?.warpMap
        var painting = Array(retouching.waiting.values)
        if case .painting(let points, _) = retouching.press { painting.append(points) }
        let source = retouchSource(size: size, paneSize: paneSize, longSide: longSide)
        // The result shows under the brush; its outline would be in the way.
        var hidden: Int?
        if case .copying(let index, _, _, _) = retouching.press { hidden = index }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(origins.enumerated()), id: \.offset) { index, originX in
                let isEdited = index == origins.count - 1
                RetouchOverlay(
                    strokes: model.retouchStrokes, picked: chrome?.pickedRetouch,
                    outlinesPicked: chrome?.changesPickedRetouch ?? false,
                    outlinesAll: outlinesRetouching,
                    hidden: hidden, painting: painting, paintRadius: healRadius, source: source,
                    map: { point in
                        let pixel = CGPoint(x: point.x * longSide, y: point.y * longSide)
                        let shown = isEdited ? warp?.edited(pixel) : nil
                        let at = ManualMaskBrushGeometry.viewPoint(
                            maskPoint: (isEdited ? layout : layout.withoutLens)
                                .outputPoint(ofImage: shown ?? pixel),
                            imageSize: layout.size, frame: frame)
                        return CGPoint(x: originX + at.x, y: at.y)
                    },
                    scale: ManualMaskBrushGeometry.viewLength(
                        maskLength: Double(longSide), imageSize: layout.size, frame: frame)
                )
                .frame(width: size.width, height: size.height)
                .clipShape(PaneRect(x: originX, width: paneSize.width))
            }
        }
    }

    /// Where "Mụn" healed (docs/ADR-0034): red over each mark on "Trước", an
    /// open ring on "Sau" so that the healed skin inside it stays visible. Only
    /// while that panel is open; "Tẩy vết" draws its own rings.
    @ViewBuilder
    private func blemishMarksOverlay(size: CGSize, paneSize: CGSize) -> some View {
        if model.showsBlemishMarks, chrome?.activeGroupKey == SliderPanelLayout.PanelKey.acne,
            chrome?.isPainting != true, chrome?.tintsSkin != true, chrome?.presetLibrary == nil,
            chrome?.macTool != .crop, chrome?.macTool != .mask, chrome?.macTool != .erase,
            !isHealing, let original, let layout, let spots = model.autoBlemishes?.spots,
            !spots.isEmpty
        {
            let frame = layoutFrame(layout, in: paneSize)
            let longSide = max(original.pixelSize.width, original.pixelSize.height)
            let origins: [CGFloat] = isDualPane ? [0, paneOriginX(in: size)] : [0]
            let onlyOriginal = model.beforeAfter.showsOriginalFullFrame
            let warp = onlyOriginal ? nil : model.live?.warpMap
            ZStack(alignment: .topLeading) {
                ForEach(Array(origins.enumerated()), id: \.offset) { index, originX in
                    let isEdited = index == origins.count - 1 && !onlyOriginal
                    Canvas { context, _ in
                        for spot in spots {
                            let point = CGPoint(x: spot.x * longSide, y: spot.y * longSide)
                            let shown = isEdited ? warp?.edited(point) : nil
                            let centre = ManualMaskBrushGeometry.viewPoint(
                                maskPoint: (isEdited ? layout : layout.withoutLens)
                                    .outputPoint(ofImage: shown ?? point),
                                imageSize: layout.size, frame: frame)
                            let r = max(
                                5,
                                ManualMaskBrushGeometry.viewLength(
                                    maskLength: spot.radius * Double(longSide),
                                    imageSize: layout.size, frame: frame))
                            let circle = Path(
                                ellipseIn: CGRect(
                                    x: originX + centre.x - r, y: centre.y - r,
                                    width: 2 * r, height: 2 * r))
                            if !isEdited {
                                context.fill(circle, with: .color(.red.opacity(0.35)))
                            }
                            context.stroke(circle, with: .color(.red.opacity(0.9)), lineWidth: 1.2)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(PaneRect(x: originX, width: paneSize.width))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    /// How far the brush in hand reaches, round the pointer.
    @ViewBuilder
    private func brushRing(size: CGSize, paneSize: CGSize) -> some View {
        if isPaintingMask, let layout, let chrome, let hover = healHover,
            hover.x >= paneOriginX(in: size)
        {
            let r = ManualMaskBrushGeometry.viewLength(
                maskLength: chrome.brushInHand.radiusInMaskPixels, imageSize: layout.size,
                frame: layoutFrame(layout, in: paneSize))
            Circle()
                .stroke(.black.opacity(0.5), lineWidth: 3)
                .overlay(Circle().stroke(.white.opacity(0.95), lineWidth: 1.2))
                .frame(width: max(4, 2 * r), height: max(4, 2 * r))
                .position(hover)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .allowsHitTesting(false)
        }
    }

    private func canvasHint(_ text: String) -> some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RPTheme.overlayPill, in: RoundedRectangle(cornerRadius: 8))
            // Below the "Trước" / "Sau" badges (10 pt inset, ~24 pt tall); the phone
            // has none.
            .padding(.top, showsPaneBadges ? 44 : 12)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
    }

    // MARK: - "Chấm điểm trắng" (docs/ADR-0029)

    private var isPickingWhite: Bool {
        chrome?.macTool == .whitePicker && original != nil
            && model.activeShot != nil && !model.beforeAfter.showsOriginalFullFrame
    }

    /// Reads the clicked spot off the untouched original. The tool puts itself
    /// away once it worked and stays armed when the spot was no use.
    private func pickWhite(at viewPoint: CGPoint, size: CGSize, paneSize: CGSize) {
        guard let original,
            let pixel = photoPixel(at: viewPoint, size: size, paneSize: paneSize)
        else { return }
        Task {
            if await model.pickWhite(at: pixel, in: original.cgImage) {
                chrome?.macTool = .pan
            } else {
                whiteRefusal = model.lightMessage
            }
        }
    }

    // MARK: - Crop (docs/ADR-0031)

    @ViewBuilder
    private func cropOverlay(size: CGSize) -> some View {
        if isCropping, let layout, let chrome, !model.beforeAfter.showsOriginalFullFrame {
            CropOverlay(
                model: model, aspect: chrome.cropAspect, whole: layout,
                frame: layoutFrame(layout, in: size)
            )
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    // MARK: - Face outlines

    /// One tappable outline per detected face, shown only when the choice
    /// matters (more than one face) and only in "after" modes — a face box over
    /// the untouched original would suggest the selection changes that too.
    ///
    /// The chips in ``FaceChipsView`` are the primary control (the mockup's);
    /// these outlines say *which* face a chip means.
    ///
    /// On a phone they only show: the face is where the finger goes to see the original,
    /// and the chips choose.
    @ViewBuilder
    private func faceOutlines(size: CGSize, paneSize: CGSize) -> some View {
        if let live = model.live, live.detectedFaceCount > 1, let layout, !isCropping, !isBrushing,
            chrome?.macTool != .mask,
            !model.beforeAfter.showsOriginalFullFrame
        {
            let frame = layoutFrame(layout, in: paneSize)
            // In the dual-pane comparison the outlines belong over the *Sau*
            // pane, which starts half a canvas to the right.
            let originX = isDualPane ? (size.width + RPTheme.Metrics.macCanvasGap) / 2 : 0
            let selected = model.faceSelection.selectedIndex
            ZStack(alignment: .topLeading) {
                ForEach(Array(live.faces.indices), id: \.self) { index in
                    if let box = live.faceBox(index) {
                        let rect = FaceOverlayGeometry.viewRect(
                            imageRect: layout.outputRect(ofImage: box), imageSize: layout.size,
                            frame: frame)
                        FaceTarget(
                            number: index + 1,
                            isSelected: selected == index,
                            isDimmed: selected != nil && selected != index
                        ) {
                            // Tapping the selected face clears the selection —
                            // the same "second tap undoes it" rule the filmstrip
                            // uses for ratings and flags.
                            model.selectFace(selected == index ? nil : index)
                        }
                        .frame(width: max(8, rect.width), height: max(8, rect.height))
                        .position(x: originX + rect.midX, y: rect.midY)
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipShape(PaneRect(x: originX, width: paneSize.width))
            // These tools take clicks on the faces themselves.
            .allowsHitTesting(outlinesTakeClicks)
        }
    }

    private var outlinesTakeClicks: Bool {
        #if os(macOS)
            !isHealing && !isPickingWhite
        #else
            false
        #endif
    }

    // MARK: - States

    /// Only shown when something is actually wrong: the GPU path is down and the
    /// sliders therefore cannot change the picture. The mockup has no status
    /// bar, and a permanently-visible HUD would be chrome the design does not
    /// have — but silently showing the unedited file is worse (docs/ADR-0015).
    @ViewBuilder private var livePreviewWarning: some View {
        if model.activeShot != nil, showsCameraPreview {
            Label("Đang mở ảnh… đang xem tạm ảnh của máy", systemImage: "hourglass")
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(RPTheme.overlayPill, in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, 14)
        } else if model.activeShot != nil, let live = model.live, !live.isReady, !live.isPreparing {
            Label(
                live.failureMessage ?? "Không có preview GPU — đang hiện ảnh gốc",
                systemImage: "exclamationmark.triangle"
            )
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RPTheme.overlayPill, in: RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 14)
        } else if model.activeShot != nil, model.live == nil {
            Label("Không có preview GPU — đang hiện ảnh gốc", systemImage: "exclamationmark.triangle")
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(RPTheme.overlayPill, in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, 14)
        } else if model.activeShot != nil, isPreviewOnly, let original {
            let size = original.sourcePixelSize ?? original.pixelSize
            Label(
                "macOS không đọc được DNG nén kiểu này, đang dùng ảnh xem trước trong file (\(Int(size.width))×\(Int(size.height)))",
                systemImage: "info.circle"
            )
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RPTheme.overlayPill, in: RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 14)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 40))
                .foregroundStyle(RPTheme.textTertiary)
            Text("Chưa chọn ảnh")
                .font(RPTheme.text(14, weight: .medium))
                .foregroundStyle(RPTheme.textSecondary)
            Text("Nhập ảnh vào dự án, rồi chọn một khung trong thư viện.")
                .font(RPTheme.text(11.5))
                .foregroundStyle(RPTheme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private func failureState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 34))
                .foregroundStyle(RPTheme.warning)
            Text("Không mở được ảnh này")
                .font(RPTheme.text(14, weight: .medium))
                .foregroundStyle(RPTheme.textSecondary)
            Text(message)
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
    }

    // MARK: - Loading

    /// **Only the shot identity.** The `EditState` is deliberately *not* in the
    /// key any more: an edit now repaints the GPU canvas from the texture that
    /// is already uploaded, and re-decoding the file on every slider tick is the
    /// thing this whole item exists to stop.
    private var taskKey: String {
        model.activeShot?.id.rawValue ?? "-"
    }

    private func load() async {
        guard let shot = model.activeShot,
            let request = model.previewRequest(
                maxPixelSize: RenderQuality.preview.preferredLongEdge ?? 2048)
        else {
            original = nil
            model.live?.close()
            return
        }
        loadFailure = nil
        model.live?.beginOpening()
        defer { model.live?.endOpening() }
        #if os(iOS)
            let stopgap = Task { await showCameraPreview(of: shot, at: request.originalURL) }
            defer { stopgap.cancel() }
        #endif
        #if os(macOS)
            // The previous shot's reading describes the previous shot. Dropped
            // before the new one is decoded, so the overlay disappears rather
            // than briefly plotting the wrong picture.
            if let histogram = mirror?.histogram {
                histogram.reset()
                if let context = model.live?.renderer.context {
                    histogram.prepare(context: context)
                }
            }
        #endif
        do {
            // `request.original` — the "before" side and the geometry source is
            // always the untouched file.
            let decoded = try await cache.image(for: request.original)
            let raw = await model.live?.rawDeveloper(
                for: request.originalURL, image: decoded, editState: model.activeEditState)
            guard !Task.isCancelled else { return }
            #if os(iOS)
                stopgap.cancel()
                showsCameraPreview = false
            #endif
            original = decoded
            isPreviewOnly = UnreadableDNG.contains(request.originalURL)
            await model.live?.open(
                decoded,
                contentHash: shot.contentHash ?? shot.id.rawValue,
                editState: model.activeEditState,
                manualMaskStrokes: model.activeStrokes,
                rawURL: request.originalURL, raw: raw, photoURL: request.originalURL)
        } catch {
            guard !Task.isCancelled else { return }
            showsCameraPreview = false
            original = nil
            loadFailure = String(describing: error)
        }
    }

    #if os(iOS)
        /// Only for a photo that is slow to open: the camera's colours are not the
        /// photo's, and a flash of them would be worse than a short wait.
        private func showCameraPreview(of shot: Shot, at url: URL) async {
            showsCameraPreview = false
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let longEdge = RenderQuality.preview.preferredLongEdge ?? 2048
            let picture = await Task.detached(priority: .userInitiated) {
                ImageDecoder.cameraPreview(contentsOf: url, longEdge: longEdge)
            }.value
            guard !Task.isCancelled, model.activeShot?.id == shot.id else { return }
            // Or the photo before this one would stay on screen.
            model.live?.close()
            original = picture
            showsCameraPreview = picture != nil
        }
    #endif

    private func adopt(size: CGSize) {
        mirror?.paneSize = size
        guard let layout else { return }
        model.viewport.refitIfFollowingWindow(imageSize: layout.size, in: fitArea(size))
        model.viewport.clampOffset(imageSize: layout.size, viewSize: size)
    }

    /// What a fitted photo fills. The phone's crop handles need room round it: a
    /// finger at the very edge of the screen would swipe back instead.
    private func fitArea(_ size: CGSize) -> CGSize {
        #if os(iOS)
            guard isCropping else { return size }
            return CGSize(width: max(1, size.width - 48), height: max(1, size.height - 48))
        #else
            return size
        #endif
    }
}

/// The mockup's face-selection chips: "Mặt 1", "Mặt 2", the selected one filled
/// white. Tapping the selected chip clears the selection, i.e. goes back to
/// "every face" — which is the same thing the "Đồng bộ" toggle says.
struct FaceChipsView: View {
    @Bindable var model: EditorModel

    var body: some View {
        if model.detectedFaceCount > 0 {
            let selected = model.faceSelection.selectedIndex
            HStack(spacing: 8) {
                ForEach(0..<model.detectedFaceCount, id: \.self) { index in
                    Button {
                        model.selectFace(selected == index ? nil : index)
                    } label: {
                        RPOverlayPill(isSelected: selected == index) {
                            Text("Mặt \(index + 1)")
                                .font(RPTheme.text(11.5, weight: .medium))
                                .foregroundStyle(
                                    selected == index ? RPTheme.onAccent : RPTheme.textBright)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mặt \(index + 1)")
                    .accessibilityAddTraits(
                        selected == index ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
    }
}

/// One tappable face outline.
private struct FaceTarget: View {
    let number: Int
    let isSelected: Bool
    let isDimmed: Bool
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    .white.opacity(isSelected ? 1 : isDimmed ? 0.2 : 0.45),
                    lineWidth: isSelected ? 2 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Khung mặt \(number)")
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// The draggable divider for `.split` mode.
private struct SplitHandle: View {
    let fraction: CGFloat
    let width: CGFloat
    let move: (CGFloat) -> Void

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.9))
            .frame(width: 1)
            .overlay {
                Circle()
                    .fill(.white.opacity(0.9))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Image(systemName: "arrow.left.and.right")
                            .font(.caption2)
                            .foregroundStyle(.black)
                    }
            }
            .frame(maxHeight: .infinity)
            .position(x: width * fraction)
            .contentShape(Rectangle().size(width: 40, height: 10_000))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { move($0.location.x) }
            )
            .allowsHitTesting(true)
    }
}

/// One pane of the canvas, full height: what is drawn over a zoomed photo must
/// not run on into the pane beside it.
private struct PaneRect: Shape {
    let x: CGFloat
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: x, y: rect.minY, width: width, height: rect.height))
    }
}

/// Platform input. AppKit events on macOS (scroll = pan, ⌥scroll / pinch =
/// zoom, drag = pan, double click = fit ⇄ 100 %, **press and hold = show the
/// original**); SwiftUI gestures on iOS, where the hold is a
/// `LongPressGesture` sequenced into a zero-distance drag so the *release* is
/// observable — `onLongPressGesture(pressing:)` reports the press starting, not
/// the finger lifting after the threshold.
///
/// Holding the picture replaced a toolbar eye button and a split-view toggle,
/// on both platforms: the picture is the control.
private struct CanvasInputModifier: ViewModifier {
    let viewSize: CGSize
    /// Where the "Sau" pane starts, 0 with one pane. Zoom anchors arrive in the
    /// whole canvas's coordinates and the viewport works in one pane's.
    var afterPaneOriginX: CGFloat = 0
    let imageSize: CGSize
    @Binding var viewport: CanvasViewport
    @Binding var gestureZoomBaseline: CGFloat?
    let holdOriginal: (Bool) -> Void
    /// A swipe across a photo that is not zoomed in: 1 is the next one. Phone only.
    var step: (Int) -> Void = { _ in }
    /// `true` while a brush is armed: a drag paints instead of
    /// panning, and the press-and-hold peek is off — a slow start to a stroke
    /// must not flash the original.
    ///
    /// Zoom is deliberately **not** taken away: painting a mask at 100 % is the
    /// normal way to use a brush, so pinch (and ⌥scroll on the Mac) keep
    /// working while the brush is armed. What the user loses is one-finger pan,
    /// which is the gesture the stroke needs.
    var isBrushing = false
    var brush: (CanvasBrushPhase, CGPoint) -> Void = { _, _ in }
    /// `true` while the white picker is selected: a click is the tool's, a drag
    /// still pans (on the phone two fingers do).
    var isHealing = false
    var heal: (CGPoint) -> Void = { _ in }
    /// `true` while "Tẩy vết" is selected.
    var isRetouching = false
    var retouch: (RetouchPress) -> Void = { _ in }
    var hover: (CGPoint?) -> Void = { _ in }

    func body(content: Content) -> some View {
        #if os(macOS)
            content.overlay {
                CanvasEventCatcher(
                    onPan: { delta in
                        viewport.pan(by: delta, imageSize: imageSize, viewSize: viewSize)
                    },
                    onZoom: { factor, anchor in
                        viewport.zoom(
                            by: factor,
                            anchor: CanvasViewport.paneAnchor(
                                anchor, afterPaneOriginX: afterPaneOriginX),
                            viewSize: viewSize)
                        viewport.clampOffset(imageSize: imageSize, viewSize: viewSize)
                    },
                    onDoubleClick: { anchor in
                        if viewport.isFittingToWindow {
                            viewport.setZoom(
                                1,
                                anchor: CanvasViewport.paneAnchor(
                                    anchor, afterPaneOriginX: afterPaneOriginX),
                                viewSize: viewSize)
                        } else {
                            viewport.fit(imageSize: imageSize, in: viewSize)
                        }
                        viewport.clampOffset(imageSize: imageSize, viewSize: viewSize)
                    },
                    onHoldOriginal: holdOriginal,
                    isBrushing: isBrushing,
                    onBrush: brush,
                    isHealing: isHealing,
                    onHeal: heal,
                    isRetouching: isRetouching,
                    onRetouch: retouch,
                    onHover: hover
                )
            }
        #else
            content
                // `simultaneousGesture`, not `gesture`: the pan below is
                // attached further out and would otherwise win the arbitration
                // and the hold would never fire. They do not fight — the hold
                // needs the finger still for 0.1 s, the pan needs 2 pt of
                // movement — and a hold that then drags legitimately does both.
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.1)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            if case .second(true, _) = value { holdOriginal(true) }
                        }
                        .onEnded { _ in holdOriginal(false) }
                )
                .gesture(
                    SimultaneousGesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                // Leaves a fitted photo fitted: the swipe below asks.
                                viewport.pan(
                                    by: CGSize(
                                        width: value.translation.width - lastPan.width,
                                        height: value.translation.height - lastPan.height),
                                    imageSize: imageSize, viewSize: viewSize)
                                lastPan = value.translation
                            }
                            .onEnded { value in
                                lastPan = .zero
                                let across = value.translation.width
                                if viewport.isFittingToWindow, abs(across) > 60,
                                    abs(across) > 2 * abs(value.translation.height)
                                {
                                    step(across < 0 ? 1 : -1)
                                }
                            },
                        MagnifyGesture(minimumScaleDelta: 0.005)
                            .onChanged { value in
                                // The first finger of a pinch looks like a hold.
                                holdOriginal(false)
                                let baseline = gestureZoomBaseline ?? viewport.zoom
                                if gestureZoomBaseline == nil { gestureZoomBaseline = baseline }
                                let anchor = CGPoint(
                                    x: value.startLocation.x, y: value.startLocation.y)
                                viewport.setZoom(
                                    baseline * value.magnification,
                                    anchor: anchor, viewSize: viewSize)
                                viewport.clampOffset(imageSize: imageSize, viewSize: viewSize)
                            }
                            .onEnded { _ in gestureZoomBaseline = nil }
                    )
                )
                .onTapGesture(count: 2) {
                    let anchor = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
                    if viewport.isFittingToWindow {
                        viewport.setZoom(1, anchor: anchor, viewSize: viewSize)
                    } else {
                        viewport.fit(imageSize: imageSize, in: viewSize)
                    }
                    viewport.clampOffset(imageSize: imageSize, viewSize: viewSize)
                }
                // A tool takes every finger: one is its own, two move the photo.
                .allowsHitTesting(!takesTouches)
                .overlay {
                    if takesTouches { ToolTouchSurface(handle: handleTouch) }
                }
        #endif
    }

    #if !os(macOS)
        @State private var lastPan: CGSize = .zero

        private var takesTouches: Bool { isBrushing || isHealing || isRetouching }

        private func handleTouch(_ event: ToolTouch.Event) {
            switch event {
            case .press(let point):
                hover(point)
                if isBrushing {
                    brush(.began, point)
                } else if isRetouching {
                    retouch(.began(point, .none))
                }
            case .drag(let point):
                hover(point)
                if isBrushing {
                    brush(.moved, point)
                } else if isRetouching {
                    retouch(.moved(point))
                }
            case .lift(let start, let moved):
                hover(nil)
                if isBrushing {
                    brush(.ended, .zero)
                } else if isRetouching {
                    retouch(.ended(moved: moved))
                } else if isHealing, !moved {
                    heal(start)
                }
            case .cancel:
                hover(nil)
                if isBrushing {
                    brush(.ended, .zero)
                } else {
                    retouch(.cancelled)
                }
            case .pan(let delta):
                viewport.pan(by: delta, imageSize: imageSize, viewSize: viewSize)
            case .zoom(let factor, let anchor):
                viewport.zoom(by: factor, anchor: anchor, viewSize: viewSize)
                viewport.clampOffset(imageSize: imageSize, viewSize: viewSize)
            }
        }
    #endif
}

/// What the hand on "Tẩy vết" is doing. An object rather than `@State` values:
/// one mouse event has to see what the one before it wrote, even when both come
/// before SwiftUI has updated.
@MainActor
@Observable
final class RetouchHand {
    enum Press {
        /// In the pane it began in, whatever the pointer does later.
        case painting([CGPoint], paneX: CGFloat)
        case movingSource(Int, from: CGVector, grabbed: CGPoint, paneX: CGFloat)
        /// With a source already chosen, so the stroke is on the photo as it grows.
        case copying(Int, shot: ShotID, [CGPoint], paneX: CGFloat)
        /// Nothing more until the button is up.
        case done
    }

    var press: Press?
    /// Painted, and waiting for a source.
    var waiting: [UUID: [CGPoint]] = [:]
}

/// One press of the mouse with "Tẩy vết" (docs/ADR-0053), in canvas points.
enum RetouchPress: Sendable {
    case began(CGPoint, Key)
    case moved(CGPoint)
    /// `moved` is `false` for a click.
    case ended(moved: Bool)
    /// The tool was put away with the button down.
    case cancelled

    enum Key: Sendable { case none, option, command }
}

/// Which end of a stroke an event is. The canvas's own vocabulary, so the two
/// platform input paths (SwiftUI's `DragGesture`, AppKit's mouse events) hand
/// the same three things to the same handler.
enum CanvasBrushPhase: Sendable {
    case began, moved, ended
}
