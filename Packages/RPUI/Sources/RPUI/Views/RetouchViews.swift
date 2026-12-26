import RPCore
import RPEngine
import SwiftUI

/// "Tẩy vết" in the panel slot while the tool is on, laid out like Lightroom's
/// (docs/ADR-0053). The sliders belong to the stroke picked with ⌘, and to the next
/// one when none is.
struct RetouchPanel: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    /// In the phone's sheet: "Xong" goes into the header, there is no footer, and
    /// buttons stand in for ⌥ and ⌘.
    var isCompact = false

    private var picked: (index: Int, stroke: RetouchStroke)? {
        let strokes = model.retouchStrokes
        guard let index = chrome.pickedRetouch, strokes.indices.contains(index) else { return nil }
        return (index, strokes[index])
    }

    /// The stroke the kind and the sliders belong to.
    private var changed: (index: Int, stroke: RetouchStroke)? {
        chrome.changesPickedRetouch ? picked : nil
    }

    private var mode: RetouchMode { changed?.stroke.mode ?? chrome.retouchMode }
    private var radius: Double {
        changed?.stroke.radius ?? model.retouchRadius(chrome)
    }
    private var longSide: Double {
        let size = model.live?.sourceSize ?? .zero
        return max(size.width, size.height)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: EditorChrome.MacTool.heal.systemImage)
                    .font(.system(size: 15))
                    .foregroundStyle(RPTheme.accent)
                Text(EditorChrome.MacTool.heal.title)
                    .font(RPTheme.text(14, weight: .semibold))
                    .foregroundStyle(RPTheme.textPrimary)
                Spacer()
                RPSecondaryButton(
                    title: "Đặt lại", horizontalPadding: 8, verticalPadding: 3, cornerRadius: 6,
                    fontSize: 12, isEnabled: model.hasRetouching
                ) {
                    chrome.pickedRetouch = nil
                    Task { await model.clearRetouching() }
                }
                .help("Bỏ hết các vết đã tẩy bằng tay. Các nốt do Mụn tìm ra vẫn còn")
                if isCompact { ToolDoneButton(chrome: chrome) }
            }
            .padding(.horizontal, 16)
            .padding(.top, isCompact ? 6 : 14)
            .padding(.bottom, isCompact ? 8 : 12)
            Divider().overlay(RPTheme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        ForEach(RetouchMode.allCases, id: \.self) { modeButton($0) }
                    }
                    if mode == .hair { reach }
                    if isCompact { taps } else { note(RetouchWords.help(mode)) }
                    RPSectionLabel(title: changed == nil ? "Cọ" : "Vết đang chọn")
                    sliders
                    if let picked { actions(picked.index) }
                    // The phone has it over the photo, and little room here.
                    if !isCompact, let message = chrome.retouchMessage {
                        Text(message)
                            .font(RPTheme.text(11.5))
                            .foregroundStyle(RPTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider().overlay(RPTheme.hairline)
                    if isCompact { note(RetouchWords.help(mode)) }
                    note(RetouchWords.keys(mode))
                }
                .padding(16)
            }
            if !isCompact {
                Divider().overlay(RPTheme.hairline)
                RPPrimaryButton(title: "Xong", fillsWidth: true) { chrome.macTool = .pan }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
    }

    /// How much "Tóc con" takes.
    private var reach: some View {
        let isAll = changed?.stroke.takesAll ?? chrome.hairTakesAll
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RPChoicePill(title: "Sợi lẻ", isSelected: !isAll) { setTakesAll(false) }
                RPChoicePill(title: "Cả chùm", isSelected: isAll) { setTakesAll(true) }
            }
            note(RetouchWords.reach(all: isAll))
        }
    }

    private func setTakesAll(_ all: Bool) {
        chrome.hairTakesAll = all
        change { $0.takesAll = all }
        commit()
    }

    private var taps: some View {
        HStack(spacing: 8) {
            tap(
                .option, title: mode.picksSource ? "Chọn nguồn" : "Bỏ một vết",
                isEnabled: mode.picksSource || model.hasRetouching || !model.blemishSpots.isEmpty)
            tap(.command, title: "Chọn vết", isEnabled: !model.retouchStrokes.isEmpty)
        }
    }

    private func tap(_ key: RetouchPress.Key, title: String, isEnabled: Bool) -> some View {
        RPChoicePill(title: title, isSelected: chrome.retouchTap == key) {
            chrome.retouchMessage = nil
            chrome.retouchTap = chrome.retouchTap == key ? .none : key
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func modeButton(_ mode: RetouchMode) -> some View {
        let isOn = mode == self.mode
        return Button {
            chrome.retouchMode = mode
            guard let changed else {
                // What was just painted stays as it is.
                chrome.pickedRetouch = nil
                // Nothing can be copied before that.
                if isCompact, mode == .clone, chrome.retouchAnchor == nil {
                    chrome.retouchTap = .option
                }
                return
            }
            model.changeRetouchStroke(at: changed.index) { $0.mode = mode }
            Task {
                // One of "Tóc con" never had a source.
                if mode.needsSource, !changed.stroke.mode.needsSource {
                    await chrome.findAnotherSource(for: changed.index, in: model)
                }
                await model.commitEditState()
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: mode.systemImage).font(.system(size: 15))
                Text(mode.title).font(RPTheme.text(11.5, weight: .medium))
            }
            .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .rpSelected(isOn, in: RoundedRectangle(cornerRadius: 8), idle: RPTheme.fillNeutral)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(RetouchWords.help(mode))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var sliders: some View {
        RPSliderRow(
            label: longSide > 0 ? "Cỡ · \(Int((2 * radius * longSide).rounded())) px" : "Cỡ",
            direction: "Phím [ và ] cũng đổi cỡ cọ",
            value: BlemishBrush.size(of: radius),
            onChange: { value in
                let radius = BlemishBrush.radius(ofSize: value)
                chrome.setRetouchRadius(radius, for: mode)
                change { $0.radius = radius }
            }, onCommit: commit)
        RPSliderRow(
            label: "Viền mềm", direction: "Càng cao thì viền càng tan dần vào xung quanh",
            value: (changed?.stroke.feather ?? chrome.retouchFeather) * 100,
            onChange: { value in
                chrome.retouchFeather = value / 100
                change { $0.feather = value / 100 }
            }, onCommit: commit)
        RPSliderRow(
            label: "Độ đậm", direction: "Thấp hơn thì vết cũ còn lộ ra một phần",
            value: (changed?.stroke.opacity ?? chrome.retouchOpacity) * 100,
            onChange: { value in
                chrome.retouchOpacity = value / 100
                change { $0.opacity = value / 100 }
            }, onCommit: commit)
    }

    private func change(_ edit: (inout RetouchStroke) -> Void) {
        guard let changed else { return }
        model.changeRetouchStroke(at: changed.index, edit)
    }

    private func commit() {
        guard changed != nil else { return }
        Task { await model.commitEditState() }
    }

    private func actions(_ index: Int) -> some View {
        HStack(spacing: 8) {
            if model.retouchStrokes[index].mode.needsSource {
                RPSecondaryButton(title: "Tìm nguồn khác", fontSize: 12) {
                    Task { await chrome.findAnotherSource(for: index, in: model) }
                }
                .help("Để máy tìm một chỗ lấy mẫu khác cho vết này")
            }
            RPSecondaryButton(title: "Bỏ vết này", fontSize: 12) {
                chrome.pickedRetouch = nil
                Task { await model.removeRetouchStroke(at: index) }
            }
        }
    }
}

extension EditorChrome {
    /// The way there from "Tóc".
    func openHairBrush() {
        retouchMode = .hair
        macTool = .heal
    }

    /// `mode` is that of the stroke in hand, or of the next one.
    func setRetouchRadius(_ radius: Double, for mode: RetouchMode? = nil) {
        if (mode ?? retouchMode) == .hair { hairRadius = radius } else { healRadius = radius }
    }

    func findAnotherSource(for index: Int, in model: EditorModel) async {
        let strokes = model.retouchStrokes
        guard strokes.indices.contains(index) else { return }
        triedSources.append(strokes[index].offset)
        if await model.findAnotherRetouchSource(for: index, tried: triedSources) {
            retouchMessage = nil
        } else {
            // Round again next time.
            triedSources = []
            retouchMessage = "Không còn chỗ nào khác hợp để lấy mẫu. Bấm lại để thử từ đầu, hoặc kéo vòng lấy mẫu bằng tay."
        }
    }

    /// Puts away what belongs to the photo that was open.
    func forgetRetouching() {
        pickedRetouch = nil
        retouchAnchor = nil
        retouchMessage = nil
        retouchTap = .none
    }
}

/// The strokes over the canvas. One that is finished has no outline, so that its result can
/// be seen: they come back while one is to be pointed at, and round the one picked with ⌘,
/// with its source and the line between them.
struct RetouchOverlay: View {
    let strokes: [RetouchStroke]
    let picked: Int?
    /// Picked with ⌘, and not just painted.
    let outlinesPicked: Bool
    let outlinesAll: Bool
    let hidden: Int?
    /// Being painted, or waiting for a source.
    let painting: [[CGPoint]]
    let paintRadius: Double
    /// Where the brush takes its picture from now.
    let source: CGPoint?
    /// Long-side fractions to the canvas.
    let map: (CGPoint) -> CGPoint
    /// Points of the canvas per long side.
    let scale: CGFloat

    var body: some View {
        Canvas { context, _ in
            for (index, stroke) in strokes.enumerated()
            where outlinesAll && index != hidden && !(outlinesPicked && index == picked) {
                let outline = shape(stroke.points, radius: stroke.radius, map)
                context.stroke(
                    outline, with: .color(.white.opacity(0.4)),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            for points in painting {
                let area = shape(points, radius: paintRadius, map)
                context.fill(area, with: .color(.white.opacity(0.35)))
            }
            if let picked, strokes.indices.contains(picked) {
                if outlinesPicked {
                    draw(strokes[picked], map, in: context)
                } else if strokes[picked].mode == .heal {
                    // Its source can be dragged at once.
                    line(source(of: strokes[picked]), in: context, dash: [5, 3])
                }
            }
            if let source {
                let at = map(source)
                line(shape([source], radius: paintRadius, map), in: context, dash: [5, 3])
                var cross = Path()
                cross.move(to: CGPoint(x: at.x - 8, y: at.y))
                cross.addLine(to: CGPoint(x: at.x + 8, y: at.y))
                cross.move(to: CGPoint(x: at.x, y: at.y - 8))
                cross.addLine(to: CGPoint(x: at.x, y: at.y + 8))
                line(cross, in: context)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func source(of stroke: RetouchStroke) -> Path {
        shape(
            stroke.points.map {
                CGPoint(x: $0.x + stroke.offset.dx, y: $0.y + stroke.offset.dy)
            }, radius: stroke.radius, map)
    }

    private func draw(
        _ stroke: RetouchStroke, _ map: (CGPoint) -> CGPoint, in context: GraphicsContext
    ) {
        let moved = stroke.points.map {
            CGPoint(x: $0.x + stroke.offset.dx, y: $0.y + stroke.offset.dy)
        }
        line(shape(stroke.points, radius: stroke.radius, map), in: context)
        guard stroke.mode.needsSource else { return }
        line(source(of: stroke), in: context, dash: [5, 3])
        let middle = stroke.points.count / 2
        let (from, to) = (map(moved[middle]), map(stroke.points[middle]))
        var link = Path()
        link.move(to: from)
        link.addLine(to: to)
        // The head points at what is covered.
        let angle = atan2(to.y - from.y, to.x - from.x)
        for turn in [-0.45, 0.45] {
            link.move(to: to)
            link.addLine(
                to: CGPoint(x: to.x - 8 * cos(angle + turn), y: to.y - 8 * sin(angle + turn)))
        }
        line(link, in: context)
    }

    private func line(_ path: Path, in context: GraphicsContext, dash: [CGFloat] = []) {
        context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 3)
        context.stroke(
            path, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 1.2, dash: dash))
    }

    private func shape(
        _ points: [CGPoint], radius: Double, _ map: (CGPoint) -> CGPoint
    ) -> Path {
        let r = max(2, radius * scale)
        let shown = points.map(map)
        guard let first = shown.first else { return Path() }
        guard shown.count > 1 else {
            return Path(ellipseIn: CGRect(x: first.x - r, y: first.y - r, width: 2 * r, height: 2 * r))
        }
        var path = Path()
        path.addLines(shown)
        return path.strokedPath(StrokeStyle(lineWidth: 2 * r, lineCap: .round, lineJoin: .round))
            .normalized(eoFill: false)
    }
}
