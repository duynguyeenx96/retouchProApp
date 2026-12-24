import CoreGraphics
import RPCore
import SwiftUI

/// The crop rectangle over the whole photo: drag a corner or an edge to resize,
/// drag inside to move. The photo behind it is already turned and tilted, so
/// the rectangle is always upright.
struct CropOverlay: View {
    let model: EditorModel
    let aspect: CropAspect
    /// The whole photo as shown, and where it sits in this view.
    let whole: CropFrame
    let frame: CGRect

    /// Distance from a handle that still grabs it, and how big it is drawn.
    #if os(iOS)
        private static let reach: CGFloat = 30
        private static let handleSize: CGFloat = 12
    #else
        private static let reach: CGFloat = 16
        private static let handleSize: CGFloat = 8
    #endif

    /// What a press took hold of, and the rectangle at that moment.
    private struct Grab {
        var handle: CropFrame.Handle?
        var start: CGRect
    }
    @State private var grab: Grab?

    private var scale: CGFloat { whole.size.width > 0 ? frame.width / whole.size.width : 1 }

    private var shown: CGRect {
        Self.viewRect(whole.rect(of: model.crop), frame: frame, scale: scale)
    }

    static func viewRect(_ rect: CGRect, frame: CGRect, scale: CGFloat) -> CGRect {
        CGRect(
            x: frame.minX + rect.minX * scale, y: frame.minY + rect.minY * scale,
            width: rect.width * scale, height: rect.height * scale)
    }

    /// The handle under `point`, corners first; `.some(nil)` is the inside.
    static func target(at point: CGPoint, of rect: CGRect) -> CropFrame.Handle?? {
        let corners: [CropFrame.Handle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
        for handle in corners {
            let p = handle.point(on: rect)
            if hypot(p.x - point.x, p.y - point.y) <= reach { return .some(handle) }
        }
        let along = rect.insetBy(dx: -reach / 2, dy: -reach / 2)
        guard along.contains(point) else { return nil }
        if abs(point.y - rect.minY) <= reach / 2 { return .some(.top) }
        if abs(point.y - rect.maxY) <= reach / 2 { return .some(.bottom) }
        if abs(point.x - rect.minX) <= reach / 2 { return .some(.left) }
        if abs(point.x - rect.maxX) <= reach / 2 { return .some(.right) }
        return .some(nil)
    }

    var body: some View {
        let rect = shown
        Canvas { context, size in
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(rect)
            context.fill(outside, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))

            var thirds = Path()
            for step in 1...2 {
                let x = rect.minX + rect.width * CGFloat(step) / 3
                let y = rect.minY + rect.height * CGFloat(step) / 3
                thirds.move(to: CGPoint(x: x, y: rect.minY))
                thirds.addLine(to: CGPoint(x: x, y: rect.maxY))
                thirds.move(to: CGPoint(x: rect.minX, y: y))
                thirds.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(thirds, with: .color(.white.opacity(0.35)), lineWidth: 0.75)
            context.stroke(Path(rect), with: .color(.white.opacity(0.95)), lineWidth: 1)
            for handle in CropFrame.Handle.allCases {
                let p = handle.point(on: rect)
                context.fill(
                    Path(
                        CGRect(x: p.x, y: p.y, width: 0, height: 0)
                            .insetBy(dx: -Self.handleSize / 2, dy: -Self.handleSize / 2)),
                    with: .color(.white))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if grab == nil {
                        guard let handle = Self.target(at: value.startLocation, of: rect) else {
                            return
                        }
                        grab = Grab(handle: handle, start: whole.rect(of: model.crop))
                    }
                    guard let grab, scale > 0 else { return }
                    let delta = CGSize(
                        width: value.translation.width / scale,
                        height: value.translation.height / scale)
                    let ratio = aspect.ratio(
                        landscape: grab.start.width >= grab.start.height,
                        whole: model.crop.orientedSize(of: whole.imageSize))
                    model.setCrop(
                        whole.crop(
                            model.crop,
                            movedTo: whole.dragged(
                                grab.start, handle: grab.handle, by: delta, ratio: ratio)))
                }
                .onEnded { _ in
                    guard grab != nil else { return }
                    grab = nil
                    Task { await model.commitEditState() }
                }
        )
        .accessibilityLabel("Khung cắt")
    }
}

/// "Xong" in the header of a tool in the phone's sheet.
struct ToolDoneButton: View {
    let chrome: EditorChrome

    var body: some View {
        RPPrimaryButton(title: "Xong", horizontalPadding: 16, verticalPadding: 6, cornerRadius: 999) {
            chrome.macTool = .pan
        }
    }
}

/// "Cắt & xoay", in the panel slot on the right while the crop tool is on.
struct CropPanel: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    /// In the phone's sheet: "Xong" goes into the header, there is no footer.
    var isCompact = false

    private var crop: PhotoCrop { model.crop }

    private var otherTargets: Int {
        model.pasteTargetIDs.filter { $0 != model.activeShot?.id }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "crop")
                    .font(.system(size: 15))
                    .foregroundStyle(RPTheme.accent)
                Text("Cắt & xoay")
                    .font(RPTheme.text(14, weight: .semibold))
                    .foregroundStyle(RPTheme.textPrimary)
                Spacer()
                RPSecondaryButton(
                    title: "Đặt lại", horizontalPadding: 8, verticalPadding: 3, cornerRadius: 6,
                    fontSize: 12, isEnabled: !crop.isIdentity
                ) {
                    chrome.cropAspect = .original
                    model.commitCrop(PhotoCrop())
                }
                if isCompact { ToolDoneButton(chrome: chrome) }
            }
            .padding(.horizontal, 16)
            .padding(.top, isCompact ? 6 : 14)
            .padding(.bottom, isCompact ? 8 : 12)
            Divider().overlay(RPTheme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RPSectionLabel(title: "Tỉ lệ")
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 62), spacing: 6)],
                        alignment: .leading, spacing: 6
                    ) {
                        ForEach(CropAspect.allCases, id: \.self) { aspect in
                            RPChoicePill(
                                title: aspect.title, isSelected: chrome.cropAspect == aspect
                            ) { choose(aspect) }
                        }
                    }
                    RPSecondaryButton(title: "Đổi dọc / ngang", fontSize: 12) { swapSides() }

                    RPSliderRow(
                        label: "Làm thẳng",
                        direction: "Kéo sang phải là xoay ảnh theo chiều kim đồng hồ",
                        value: crop.angle * 10, range: -150...150, unit: .tenthDegrees,
                        onChange: { value in
                            var next = crop
                            next.angle = value / 10
                            model.setCrop(next)
                        },
                        onCommit: { Task { await model.commitEditState() } })

                    HStack(spacing: 8) {
                        RPSecondaryButton(title: "Xoay trái 90°", fontSize: 12) {
                            model.commitCrop(crop.turned(clockwise: false))
                        }
                        RPSecondaryButton(title: "Xoay phải 90°", fontSize: 12) {
                            model.commitCrop(crop.turned(clockwise: true))
                        }
                    }

                    if otherTargets > 0 {
                        Divider().overlay(RPTheme.hairline)
                        RPSecondaryButton(
                            title: "Cắt \(otherTargets) ảnh đang chọn giống ảnh này", fontSize: 12
                        ) {
                            Task { await model.applyCropToSelection() }
                        }
                        .help("Chỉ chép phần cắt và góc xoay, không đụng tới màu hay retouch. Ảnh khác chiều dọc ngang thì chỉ lấy tỉ lệ.")
                    }
                }
                .padding(16)
                .disabled(model.cropImageSize == nil)
            }
            if !isCompact {
                Divider().overlay(RPTheme.hairline)
                RPPrimaryButton(title: "Xong", fillsWidth: true) { chrome.macTool = .pan }
                    .keyboardShortcut(.defaultAction)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        // Each photo opens on the shape it already has.
        .onChange(of: model.activeShot?.id, initial: true) { _, _ in matchAspect() }
        .onChange(of: model.cropImageSize) { _, _ in matchAspect() }
        // An undo can bring back another shape than the one lit.
        .onChange(of: model.crop) { _, _ in
            guard let size = model.cropImageSize else { return }
            let now = CropFrame.cropped(crop, imageSize: size).size
            if !chrome.cropAspect.fits(now, whole: crop.orientedSize(of: size)) { matchAspect() }
        }
    }

    private func matchAspect() {
        guard let size = model.cropImageSize else { return }
        chrome.cropAspect = CropAspect.matching(
            CropFrame.cropped(crop, imageSize: size).size, whole: crop.orientedSize(of: size))
    }

    private func choose(_ aspect: CropAspect) {
        chrome.cropAspect = aspect
        guard let size = model.cropImageSize else { return }
        let whole = crop.orientedSize(of: size)
        let now = CropFrame.cropped(crop, imageSize: size).size
        // A square has no side to keep; go with the photo's.
        let landscape = now.width == now.height ? whole.width >= whole.height : now.width > now.height
        guard let ratio = aspect.ratio(landscape: landscape, whole: whole) else { return }
        model.commitCrop(crop.fitted(to: ratio, imageSize: size))
    }

    private func swapSides() {
        guard let size = model.cropImageSize else { return }
        let now = CropFrame.cropped(crop, imageSize: size).size
        model.commitCrop(crop.fitted(to: now.height / now.width, imageSize: size))
    }
}
