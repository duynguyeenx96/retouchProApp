#if os(macOS)
    import MetalKit
    import RPCore
    import RPEngine
    import SwiftUI

    /// The small picture at the top of the left panel, as in Lightroom: the photo
    /// with its edits, live, with a frame round the part the canvas shows. Press
    /// or drag to look there. While the pointer is over a preset it shows the
    /// photo with that preset instead.
    struct NavigatorView: View {
        @Bindable var model: EditorModel
        let mirror: CanvasMirror
        let cache: PreviewImageCache
        /// The preset under the pointer.
        var hovered: Preset?

        @State private var hoverImage: CGImage?

        static let height: CGFloat = 168

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text(hovered == nil ? "Navigator" : "Xem thử")
                        .font(RPTheme.text(12.5, weight: .semibold))
                        .foregroundStyle(RPTheme.textPrimary)
                    Spacer(minLength: 4)
                    zoomButton("Fit", isOn: model.viewport.isFittingToWindow) {
                        model.viewport = CanvasViewport()
                    }
                    ForEach([1.0, 2.0], id: \.self) { zoom in
                        zoomButton(
                            "\(Int(zoom * 100))%",
                            isOn: !model.viewport.isFittingToWindow && model.viewport.zoom == zoom
                        ) { setZoom(zoom) }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)

                GeometryReader { geometry in
                    picture(in: geometry.size)
                }
                .frame(height: Self.height)
                .background(RPTheme.imageBackground)
            }
            .task(id: hoverRequest) { await loadHover() }
        }

        // MARK: - The picture

        @ViewBuilder
        private func picture(in size: CGSize) -> some View {
            if let layout = mirror.layout, let live = model.live, live.isReady {
                let frame = Self.frame(of: layout.size, in: size)
                ZStack(alignment: .topLeading) {
                    NavigatorMetalView(controller: live, mirror: mirror, imageFrame: frame, crop: layout)
                    if hovered != nil, let hoverImage {
                        Image(decorative: hoverImage, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(8)
                            .frame(width: size.width, height: size.height)
                            .background(RPTheme.imageBackground)
                    } else {
                        visibleFrame(of: layout, in: frame)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { look(at: $0.location, layout: layout, frame: frame) })
                .help("Bấm hoặc kéo để xem chỗ đó trên ảnh lớn")
                .accessibilityElement()
                .accessibilityLabel("Navigator")
                .accessibilityValue(model.viewport.zoomPercentText)
            } else {
                Color.clear
            }
        }

        @ViewBuilder
        private func visibleFrame(of layout: CropFrame, in frame: CGRect) -> some View {
            let seen = model.viewport.visibleFraction(
                imageSize: layout.size, viewSize: mirror.paneSize)
            if seen.width < 0.999 || seen.height < 0.999 {
                Rectangle()
                    .strokeBorder(.white, lineWidth: 1)
                    .shadow(color: .black, radius: 1)
                    .frame(
                        width: max(6, seen.width * frame.width),
                        height: max(6, seen.height * frame.height)
                    )
                    .offset(
                        x: frame.minX + seen.minX * frame.width,
                        y: frame.minY + seen.minY * frame.height)
                    .allowsHitTesting(false)
            }
        }

        /// The picture fitted into the box, in points.
        static func frame(of picture: CGSize, in size: CGSize) -> CGRect {
            let box = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
            guard picture.width > 0, picture.height > 0, box.width > 0, box.height > 0 else {
                return .zero
            }
            let scale = min(box.width / picture.width, box.height / picture.height)
            let fitted = CGSize(width: picture.width * scale, height: picture.height * scale)
            return CGRect(
                x: box.midX - fitted.width / 2, y: box.midY - fitted.height / 2,
                width: fitted.width, height: fitted.height)
        }

        // MARK: - Moving the canvas

        /// With the whole photo on the canvas there is nowhere to move, so the
        /// first press goes to 100 % there.
        private func look(at location: CGPoint, layout: CropFrame, frame: CGRect) {
            guard frame.width > 0, frame.height > 0, mirror.paneSize.width > 0 else { return }
            let point = CGPoint(
                x: min(1, max(0, (location.x - frame.minX) / frame.width)),
                y: min(1, max(0, (location.y - frame.minY) / frame.height)))
            var viewport = model.viewport
            let seen = viewport.visibleFraction(imageSize: layout.size, viewSize: mirror.paneSize)
            if seen.width >= 0.999, seen.height >= 0.999 { viewport.actualSize() }
            viewport.centre(on: point, imageSize: layout.size, viewSize: mirror.paneSize)
            model.viewport = viewport
        }

        private func setZoom(_ zoom: CGFloat) {
            guard let layout = mirror.layout else { return }
            let pane = mirror.paneSize
            model.viewport.setZoom(
                zoom, anchor: CGPoint(x: pane.width / 2, y: pane.height / 2), viewSize: pane)
            model.viewport.clampOffset(imageSize: layout.size, viewSize: pane)
        }

        private func zoomButton(
            _ title: String, isOn: Bool, action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Text(title)
                    .font(RPTheme.text(11, weight: .medium))
                    .foregroundStyle(isOn ? RPTheme.textPrimary : RPTheme.textTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.activeShot == nil)
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        }

        // MARK: - The preset under the pointer

        private var hoverRequest: PreviewRequest? { hovered.flatMap(model.previewRequest(trying:)) }

        private func loadHover() async {
            hoverImage = nil
            guard let request = hoverRequest else { return }
            // Running down the list is not a wish to see every preset on it.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let image = try? await cache.image(for: request),
                !Task.isCancelled
            else { return }
            hoverImage = image.cgImage
        }
    }

    /// The canvas's own render, small. It never runs the graph: it draws again
    /// when the canvas has (``CanvasMirror/onRender``).
    private struct NavigatorMetalView: NSViewRepresentable {
        let controller: LivePreviewController
        let mirror: CanvasMirror
        let imageFrame: CGRect
        let crop: CropFrame
        @Environment(\.colorScheme) private var colorScheme
        @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark

        func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

        func makeNSView(context: Context) -> MTKView {
            let view = MTKView(frame: .zero, device: controller.renderer.context.device)
            view.delegate = context.coordinator
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            // Same colour set-up as ``LivePreviewMetalView``.
            view.colorPixelFormat = .bgra8Unorm
            view.framebufferOnly = false
            view.layer?.isOpaque = true
            (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            mirror.onRender = { [weak view] in view?.needsDisplay = true }
            return view
        }

        func updateNSView(_ view: MTKView, context: Context) {
            context.coordinator.imageFrame = imageFrame
            context.coordinator.crop = crop
            context.coordinator.background = RPTheme.imageBackgroundPixel(
                colorScheme, isGrey: appearance == .grey)
            view.needsDisplay = true
        }

        @MainActor
        final class Coordinator: NSObject, MTKViewDelegate {
            let controller: LivePreviewController
            var imageFrame: CGRect = .zero
            var crop: CropFrame?
            var background = SIMD4<Float>(0, 0, 0, 1)

            init(controller: LivePreviewController) { self.controller = controller }

            func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

            func draw(in view: MTKView) {
                guard controller.isReady, view.bounds.width > 0,
                    let drawable = view.currentDrawable
                else { return }
                let scale = view.drawableSize.width / view.bounds.width
                var placement = PreviewPlacement(
                    destinationSize: view.drawableSize,
                    imageRect: imageFrame.applying(CGAffineTransform(scaleX: scale, y: scale)),
                    background: background)
                placement.crop = crop
                do {
                    let commandBuffer = try controller.renderer.makeThumbnailCommandBuffer(
                        into: drawable.texture, placement: placement)
                    commandBuffer.present(drawable)
                    commandBuffer.commit()
                } catch {
                    RPUILog.renderFailure(error)
                }
            }
        }
    }
#endif
