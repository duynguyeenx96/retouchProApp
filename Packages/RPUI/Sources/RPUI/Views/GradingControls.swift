import RPCore
import RPEngine
import SwiftUI

/// How a row differs from a plain one inside its group.
struct ColorRowStyle {
    var label: String?
    var colours: [Color]?
    var unit: SliderValueUnit?
}

/// The "Màu" sliders under headings that fold (docs/ADR-0032, 0035). Which
/// headings are open is remembered between photos and launches.
struct ColorGroupList<Row: View>: View {
    @Bindable var model: EditorModel
    let section: SliderSectionDescriptor
    var chrome: EditorChrome?
    @ViewBuilder let row: (SliderParameter, ColorRowStyle) -> Row

    @AppStorage("colorPanel.openGroups") private var openGroups = ColorPanelGroup.basic.rawValue
    @AppStorage("colorPanel.hslAxis") private var axis = HSLAxis.saturation

    enum HSLAxis: String, CaseIterable {
        case hue, saturation, luminance
        var title: String {
            switch self {
            case .hue: "Tông màu"
            case .saturation: "Độ đậm"
            case .luminance: "Độ sáng"
            }
        }

        func key(_ band: HueBand) -> String {
            switch self {
            case .hue: band.hueKey
            case .saturation: band.key
            case .luminance: band.luminanceKey
            }
        }

        func colours(_ band: HueBand) -> [Color] {
            let hue = band.centreDegrees
            switch self {
            case .hue: return [-30, 0, 30].map { Color(degrees: hue + $0) }
            case .saturation: return [Color(degrees: hue, saturation: 0), Color(degrees: hue)]
            case .luminance:
                return [Color(degrees: hue, brightness: 0.25), Color(degrees: hue, saturation: 0.35)]
            }
        }
    }

    var body: some View {
        ForEach(ColorPanelGroup.allCases, id: \.self) { group in
            let isOpen = openGroups.split(separator: ",").contains(Substring(group.rawValue))
            header(group, isOpen: isOpen)
            if isOpen { content(group) }
        }
    }

    private func header(_ group: ColorPanelGroup, isOpen: Bool) -> some View {
        Button {
            var open = Set(openGroups.split(separator: ",").map(String.init))
            if open.remove(group.rawValue) == nil { open.insert(group.rawValue) }
            openGroups = open.sorted().joined(separator: ",")
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(RPTheme.textTertiary)
                    .frame(width: 10)
                Text(group.title)
                    .font(RPTheme.text(12.5, weight: .semibold))
                    .foregroundStyle(RPTheme.textPrimary)
                if group.isActive(in: model.activeEditState) {
                    Circle().fill(RPTheme.accent).frame(width: 5, height: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(RPTheme.hairline).frame(height: 1) }
        .accessibilityLabel(group.title)
        .accessibilityValue(isOpen ? "Đang mở" : "Đang gập")
    }

    @ViewBuilder
    private func content(_ group: ColorPanelGroup) -> some View {
        switch group {
        case .basic:
            ForEach(ColorPanelGroup.basicParts, id: \.title) { part in
                RPSectionLabel(title: part.title)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                if part.keys.contains(ColorSliders.Key.wbTemperature) {
                    WhiteBalanceButtons(model: model, chrome: chrome)
                        .padding(.bottom, 4)
                }
                ForEach(part.keys, id: \.self) {
                    draw($0, ColorRowStyle(colours: Self.whiteBalanceColours[$0]))
                }
            }
            .padding(.bottom, 2)
        case .hsl:
            pills(HSLAxis.allCases, selected: axis, title: \.title) { axis = $0 }
            ForEach(HueBand.allCases, id: \.self) { band in
                draw(
                    axis.key(band),
                    ColorRowStyle(label: band.vietnameseName, colours: axis.colours(band)))
            }
        case .grade:
            ForEach(GradeZone.allCases, id: \.self) { zone in
                draw(
                    zone.hueKey,
                    ColorRowStyle(
                        colours: stride(from: 0, through: 360, by: 60).map { Color(degrees: $0) },
                        unit: .degrees))
                draw(
                    zone.saturationKey,
                    ColorRowStyle(colours: [
                        Color(degrees: 0, saturation: 0),
                        Color(degrees: model.slider(zone.hueKey, in: section.storageKey)),
                    ]))
            }
            draw(GradeZone.balanceKey, ColorRowStyle())
        case .curve:
            ToneCurveEditor(model: model).padding(.bottom, 6)
            draw(ColorSliders.Key.curves, ColorRowStyle())
        default:
            ForEach(group.keys, id: \.self) { draw($0, ColorRowStyle()) }
        }
    }

    private static var whiteBalanceColours: [String: [Color]] {
        [
            ColorSliders.Key.wbTemperature: [
                Color(degrees: 215), Color(degrees: 215, saturation: 0), Color(degrees: 45),
            ],
            ColorSliders.Key.wbTint: [
                Color(degrees: 120, brightness: 0.75), Color(degrees: 120, saturation: 0),
                Color(degrees: 300),
            ],
        ]
    }

    @ViewBuilder
    private func draw(_ key: String, _ style: ColorRowStyle) -> some View {
        if let parameter = section.parameters.first(where: { $0.key == key }) {
            row(parameter, style)
        }
    }
}

/// The small one-of-many pills both controls above and below use.
@MainActor
private func pills<Value: Hashable>(
    _ values: [Value], selected: Value, title: KeyPath<Value, String>,
    select: @escaping (Value) -> Void
) -> some View {
    HStack(spacing: 4) {
        ForEach(values, id: \.self) { value in
            let isOn = value == selected
            Button {
                select(value)
            } label: {
                Text(value[keyPath: title])
                    .font(RPTheme.text(11.5, weight: .medium))
                    .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textMuted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(isOn ? RPTheme.accentRail : .clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        }
        Spacer(minLength: 0)
    }
}

extension Color {
    fileprivate init(degrees: Double, saturation: Double = 0.75, brightness: Double = 0.9) {
        let turns = (degrees / 360).truncatingRemainder(dividingBy: 1)
        self.init(
            hue: turns < 0 ? turns + 1 : turns, saturation: saturation, brightness: brightness)
    }
}

/// The point curve: click the line to add a point, drag to move it, drag it out
/// of the box to remove it.
struct ToneCurveEditor: View {
    @Bindable var model: EditorModel
    @State private var channel = ToneCurve.Channel.rgb
    @State private var drag: (index: Int, before: ToneCurve)?

    private static let inset: CGFloat = 7
    /// How far outside the box a point is let go.
    private static let removeDistance: CGFloat = 24

    private var curve: ToneCurve { model.toneCurve(channel) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                pills(ToneCurve.Channel.allCases, selected: channel, title: \.title) { channel = $0 }
                Button("Thẳng lại") {
                    model.setToneCurve(.identity, channel)
                    Task { await model.commitEditState() }
                }
                .buttonStyle(.plain)
                .font(RPTheme.text(11.5))
                .foregroundStyle(RPTheme.textTertiary)
                .disabled(curve.isIdentity)
                .opacity(curve.isIdentity ? 0.5 : 1)
            }
            GeometryReader { geometry in
                box(geometry.size)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 280)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Đường cong \(channel.title)")
            .accessibilityValue(curve.isIdentity ? "Đường thẳng" : "\(curve.points.count) điểm")
            Text("Bấm lên đường để thêm điểm, kéo điểm ra ngoài khung để bỏ.")
                .font(RPTheme.text(11))
                .foregroundStyle(RPTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func box(_ size: CGSize) -> some View {
        let plot = CGRect(origin: .zero, size: size).insetBy(dx: Self.inset, dy: Self.inset)
        return Canvas { context, _ in
            var grid = Path()
            for i in 0...4 {
                let t = CGFloat(i) / 4
                grid.move(to: CGPoint(x: plot.minX + t * plot.width, y: plot.minY))
                grid.addLine(to: CGPoint(x: plot.minX + t * plot.width, y: plot.maxY))
                grid.move(to: CGPoint(x: plot.minX, y: plot.minY + t * plot.height))
                grid.addLine(to: CGPoint(x: plot.maxX, y: plot.minY + t * plot.height))
            }
            context.stroke(grid, with: .color(RPTheme.hairline), lineWidth: 1)
            var straight = Path()
            straight.move(to: CGPoint(x: plot.minX, y: plot.maxY))
            straight.addLine(to: CGPoint(x: plot.maxX, y: plot.minY))
            context.stroke(straight, with: .color(RPTheme.hairlineStrong), lineWidth: 1)

            let inputs = Array(stride(from: 0.0, through: ToneCurve.maximum, by: 3))
            var line = Path()
            line.addLines(
                zip(inputs, curve.values(at: inputs)).map {
                    Self.position(of: ToneCurve.Point($0, $1), in: plot)
                })
            context.stroke(line, with: .color(channel.colour), lineWidth: 1.5)
            for point in curve.points {
                let at = Self.position(of: point, in: plot)
                let dot = Path(ellipseIn: CGRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8))
                context.fill(dot, with: .color(.white))
            }
        }
        .background(RPTheme.fillFaint, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        #if os(iOS)
            // Off the line the finger scrolls the list the curve is in.
            .gesture(
                TouchPan(
                    isMine: { start, _ in Self.isNear(curve, start, in: plot) },
                    onChanged: { start, travelled in
                        move(
                            from: start,
                            to: CGPoint(
                                x: start.x + travelled.width, y: start.y + travelled.height),
                            in: plot)
                    },
                    onEnded: endMove)
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    guard Self.isNear(curve, tap.location, in: plot) else { return }
                    move(from: tap.location, to: tap.location, in: plot)
                    endMove()
                }
            )
        #else
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { move(from: $0.startLocation, to: $0.location, in: plot) }
                    .onEnded { _ in endMove() }
            )
        #endif
    }

    private func move(from start: CGPoint, to location: CGPoint, in plot: CGRect) {
        if drag == nil { drag = Self.grab(curve, at: start, in: plot) }
        guard let drag else { return }
        model.setToneCurve(
            Self.dragged(drag.before, drag.index, to: location, in: plot), channel)
    }

    private func endMove() {
        guard drag != nil else { return }
        drag = nil
        Task { await model.commitEditState() }
    }

    // MARK: - Geometry, without a view

    static func position(of point: ToneCurve.Point, in plot: CGRect) -> CGPoint {
        CGPoint(
            x: plot.minX + point.x / ToneCurve.maximum * plot.width,
            y: plot.maxY - point.y / ToneCurve.maximum * plot.height)
    }

    static func point(at location: CGPoint, in plot: CGRect) -> ToneCurve.Point {
        ToneCurve.Point(
            (location.x - plot.minX) / plot.width * ToneCurve.maximum,
            (plot.maxY - location.y) / plot.height * ToneCurve.maximum)
    }

    /// Whether a finger at `location` is on the line, give or take its own width.
    static func isNear(_ curve: ToneCurve, _ location: CGPoint, in plot: CGRect) -> Bool {
        let inputs = Array(stride(from: 0.0, through: ToneCurve.maximum, by: 3))
        return zip(inputs, curve.values(at: inputs)).contains { input, value in
            let at = position(of: ToneCurve.Point(input, value), in: plot)
            return hypot(at.x - location.x, at.y - location.y) <= 24
        }
    }

    /// The point under a press, or a new one on the line at that x.
    static func grab(_ curve: ToneCurve, at location: CGPoint, in plot: CGRect)
        -> (index: Int, before: ToneCurve)
    {
        let distances = curve.points.map { point in
            let at = position(of: point, in: plot)
            return hypot(at.x - location.x, at.y - location.y)
        }
        if let nearest = distances.indices.min(by: { distances[$0] < distances[$1] }),
            distances[nearest] < 12
        {
            return (nearest, curve)
        }
        var curve = curve
        let index = curve.insertPoint(at: point(at: location, in: plot).x)
        return (index, curve)
    }

    static func dragged(
        _ curve: ToneCurve, _ index: Int, to location: CGPoint, in plot: CGRect
    ) -> ToneCurve {
        var curve = curve
        if !plot.insetBy(dx: -removeDistance, dy: -removeDistance).contains(location),
            index > 0, index < curve.points.count - 1
        {
            curve.removePoint(index)
        } else {
            curve.movePoint(index, to: point(at: location, in: plot))
        }
        return curve
    }
}

extension ToneCurve.Channel {
    fileprivate var title: String {
        switch self {
        case .rgb: "Chung"
        case .red: "Đỏ"
        case .green: "Lục"
        case .blue: "Lam"
        }
    }

    fileprivate var colour: Color {
        switch self {
        case .rgb: RPTheme.textPrimary
        case .red: Color(degrees: 0)
        case .green: Color(degrees: 120)
        case .blue: Color(degrees: 215)
        }
    }
}
