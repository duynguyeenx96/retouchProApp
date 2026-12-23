import RPCore
import SwiftUI

/// The controls the mockup draws by hand: a flat-track slider, pill buttons,
/// choice chips and a star rating.
///
/// They exist as their own types (rather than `SwiftUI.Slider` +
/// `.tint(RPTheme.accent)`) because the mockup's slider is a **2 px track with a
/// 13 px free-floating thumb** and no platform chrome at all: no macOS bezel, no
/// iOS shadowed capsule, and the same shape on both platforms. `SwiftUI.Slider`
/// draws a different control per platform and gives no way to reach that.

// MARK: - Toggle

/// One switch row: label + a line of explanation on the left, a switch on the
/// right. The panel's second kind of control (2026-09-21, "Sửa da",
/// docs/ADR-0021 §UI).
///
/// Hand-drawn like every other control in this file, and for the reason stated
/// at the top of it: `SwiftUI.Toggle` draws a different switch per platform, and
/// its `Binding` setter is `@isolated(any) @Sendable` while every call site here
/// reaches into the main-actor-bound `EditorModel` — which is a data-race
/// warning at best. A `Button` around a mint capsule is the same two states, on
/// both platforms, with the row's whole width as the hit target.
///
/// ``detail`` is **drawn**, not a tooltip, which is the opposite of a slider's
/// `direction` line: a slider's direction is visible in its track, and what a
/// scope switch changes is not visible anywhere.
struct RPToggleRow: View {
    let label: String
    let detail: String
    let isOn: Bool
    var isEnabled: Bool = true
    let onChange: (Bool) -> Void

    var body: some View {
        Button {
            onChange(!isOn)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label)
                        .font(RPTheme.text(12.5))
                        .foregroundStyle(RPTheme.textLabel)
                    Text(detail)
                        .font(RPTheme.text(11))
                        .foregroundStyle(RPTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                switchShape
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Bật" : "Tắt")
        .accessibilityHint(detail)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        #if os(macOS)
            .help(detail)
        #endif
    }

    private var switchShape: some View {
        Capsule()
            .fill(isOn ? RPTheme.accent : RPTheme.fillNeutralSoft)
            .frame(width: 34, height: 20)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: 16, height: 16)
                    .padding(.horizontal, 2)
            }
            .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

// MARK: - Slider

/// One slider row. On the phone: label + mono value on top, custom track below.
/// On the Mac: label, track and value on **one** line, as in Lightroom, so that
/// a whole group is in sight at once (docs/ADR-0041). There a double-click on
/// the label also resets the row, and dragging sideways on the number moves it
/// one unit every two points, for what a short track is too coarse for.
///
/// ``range`` is `0...100` for every group except "Màu", whose sixteen
/// bidirectional sliders are `-100...100` with the neutral 0 in the **middle**
/// of the track (docs/ADR-0016). Nothing here decides that — the range arrives
/// from `SliderParameter`, which reads it from `RPCore.Slider`, so the control
/// cannot offer a value the document would clamp away.
///
/// Dragging writes through ``onChange`` on every movement (memory + a GPU
/// repaint, `EditorModel.setSlider`) and calls ``onCommit`` once when the finger
/// lifts — the "one disk write per drag" rule from docs/ADR-0013.
///
/// ## The value is also a text field (2026-09-21)
///
/// Clicking / tapping the number turns it into a one-line field: a precise value
/// is typed, not hunted for with a 2 px track, the way Lightroom's and
/// Photoshop's readouts work. It commits on Return and on losing focus, reverts
/// on anything that is not a number, and clamps through the same
/// ``SliderValueEntry`` rounding a drag goes through — so there is no path into
/// the document that a drag could not also have produced. A disabled row is not
/// editable: the number stays plain text.
struct RPSliderRow: View {
    let label: String
    /// Which way the slider goes. Not drawn: it is the help text on macOS and
    /// the accessibility hint on iOS rather than a third line in a 250 pt sheet.
    var direction: String = ""
    let value: Double
    var range: ClosedRange<Double> = Slider.range
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb
    var isEnabled: Bool = true
    /// What this row's number *means* — see ``SliderValueUnit``. `.amount` for
    /// every row but "Nhiệt độ", which shows and accepts real Kelvin.
    var unit: SliderValueUnit = .amount
    /// Draws the track in the colours the value stands for.
    var trackColours: [Color]?
    /// The label's column on the Mac; every row of a list shares it, so the
    /// tracks line up.
    var labelWidth: CGFloat = RPTheme.Metrics.macSliderLabel
    let onChange: (Double) -> Void
    var onCommit: () -> Void = {}

    /// True while the number is a text field. Purely local: nothing outside the
    /// row needs to know, and the document is untouched until the commit.
    @State private var isEditingValue = false
    /// What has been typed so far. Never written through until it parses.
    @State private var draft = ""
    @FocusState private var isFieldFocused: Bool
    /// macOS only: the number gets a faint plate under the pointer, because
    /// "this text is clickable" is otherwise invisible.
    @State private var isHoveringValue = false
    /// The value when a sideways drag on the number began.
    @State private var scrubStart: Double?

    private var isBidirectional: Bool { range.lowerBound < 0 }

    /// Formatting and parsing in one place, built from the row's own range so a
    /// typed value clamps exactly where a dragged one does.
    private var entry: SliderValueEntry { SliderValueEntry(unit: unit, range: range) }

    /// "40", "+40", "5200K".
    private var valueText: String { entry.displayText(for: value) }

    var body: some View {
        Group {
            if isOneLine {
                HStack(spacing: 8) {
                    Text(label)
                        .font(RPTheme.text(12))
                        .foregroundStyle(RPTheme.textLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: labelWidth, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { reset() }
                    track
                    valueView.frame(width: RPTheme.Metrics.macSliderValue, alignment: .trailing)
                }
                .padding(.vertical, 1)
            } else {
                // The vertical padding is for the sheet's own scrolling: a short
                // row leaves almost no label-only band to start a scroll from, so
                // a flick keeps landing on the track.
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(label)
                            .font(RPTheme.text(13))
                            .foregroundStyle(RPTheme.textLabel)
                        Spacer(minLength: 8)
                        valueView
                    }
                    track
                }
                .padding(.vertical, 14)
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
        // `.ignore` is what makes the row *one* VoiceOver element with one
        // label, value and adjustable action — the shape every group has shipped
        // with. While the number is a text field that would hide the field from
        // VoiceOver entirely, so the container opens up for exactly that moment
        // and closes again on commit.
        .accessibilityElement(children: isEditingValue ? .contain : .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(
            unit != .amount
                ? valueText
                : isBidirectional
                    ? "\(valueText), từ -100 đến 100" : "\(Int(value.rounded())) trên 100")
        .accessibilityHint(direction.isEmpty ? "" : hintText)
        .accessibilityAdjustableAction { adjustment in
            guard isEnabled else { return }
            switch adjustment {
            case .increment: onChange(min(range.upperBound, value + 5))
            case .decrement: onChange(max(range.lowerBound, value - 5))
            @unknown default: break
            }
            onCommit()
        }
        // The way into the text field without a pointer: a rotor action, since
        // the field is invisible to VoiceOver until editing has begun.
        .accessibilityAction(named: Text("Nhập giá trị")) { beginEditingValue() }
        #if os(macOS)
            .help(direction.isEmpty ? label : "\(label) — \(hintText)")
        #endif
    }

    private var isOneLine: Bool { thumbSize <= RPTheme.Metrics.macSliderThumb }

    private var track: some View {
        RPSliderTrack(
            value: value, range: range, thumbSize: thumbSize, isEnabled: isEnabled,
            colours: trackColours, onChange: onChange, onCommit: onCommit)
    }

    private func reset() {
        guard isEnabled else { return }
        onChange(RPSliderTrack.neutral(in: range))
        onCommit()
    }

    private var hintText: String {
        isBidirectional || unit != .amount ? direction : "100 = \(direction)"
    }

    // MARK: - The number, and the field it becomes

    private var valueFont: Font { RPTheme.mono(isOneLine ? 11.5 : 12) }

    @ViewBuilder
    private var valueView: some View {
        if isEditingValue {
            valueField
        } else {
            Text(valueText)
                .font(valueFont)
                .foregroundStyle(value == 0 ? RPTheme.textTertiary : RPTheme.accent)
                .monospacedDigit()
                // Padded out for a finger, then padded back in, so the hit area
                // and the hover plate are bigger than the digits while the
                // digits stay exactly where they have always been drawn.
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    isHoveringValue ? RPTheme.fillNeutral : .clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
                .padding(.horizontal, -6)
                .padding(.vertical, -3)
                .onTapGesture { beginEditingValue() }
                #if os(macOS)
                    .gesture(scrub)
                    .onHover { hovering in isHoveringValue = hovering && isEnabled }
                    .help(isEnabled ? "Bấm để nhập giá trị, kéo ngang để chỉnh từng chút" : "")
                #endif
        }
    }

    #if os(macOS)
        private var scrub: some Gesture {
            DragGesture(minimumDistance: 3)
                .onChanged { drag in
                    guard isEnabled else { return }
                    let start = scrubStart ?? value
                    scrubStart = start
                    let moved = (start + drag.translation.width / 2).rounded()
                    onChange(min(range.upperBound, max(range.lowerBound, moved)))
                }
                .onEnded { _ in
                    guard scrubStart != nil else { return }
                    scrubStart = nil
                    onCommit()
                }
        }
    #endif

    private var valueField: some View {
        HStack(spacing: 1) {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .font(valueFont)
                .monospacedDigit()
                .foregroundStyle(RPTheme.textPrimary)
                .multilineTextAlignment(.trailing)
                .frame(width: isOneLine ? nil : unit == .amount ? 40 : 54)
                .focused($isFieldFocused)
                .submitLabel(.done)
                .onSubmit { commitDraft() }
                .accessibilityLabel("Giá trị \(label)")
                .accessibilityHint("Nhập số rồi nhấn Return")
                #if !os(macOS)
                    // Not `.decimalPad`: a "Màu" row goes to −100 and that
                    // keyboard has no minus sign.
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                #endif
            if !entry.unitSuffix.isEmpty {
                Text(entry.unitSuffix)
                    .font(valueFont)
                    .foregroundStyle(RPTheme.textTertiary)
            }
        }
        .padding(.horizontal, isOneLine ? 3 : 6)
        .padding(.vertical, 2)
        .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(RPTheme.accent.opacity(0.7), lineWidth: 1)
        )
        .onAppear { isFieldFocused = true }
        // Blur commits, the same as Return: clicking another row's number or
        // tapping the canvas must not quietly throw the typed value away.
        .onChange(of: isFieldFocused) { _, focused in
            if !focused { commitDraft() }
        }
        #if os(macOS)
            .onExitCommand { cancelEditing() }
        #endif
    }

    private func beginEditingValue() {
        guard isEnabled, !isEditingValue else { return }
        draft = entry.editText(for: value)
        isEditingValue = true
    }

    private func cancelEditing() {
        isEditingValue = false
        isFieldFocused = false
    }

    /// Return / blur. Anything that is not a number reverts — ``entry`` returns
    /// `nil` and nothing is written — and anything that is one arrives clamped
    /// and rounded exactly as a drag would have delivered it.
    private func commitDraft() {
        guard isEditingValue else { return }
        isEditingValue = false
        isFieldFocused = false
        guard isEnabled, let typed = entry.parse(draft), typed != value else { return }
        onChange(typed)
        onCommit()
    }
}

/// The track itself: 2 px line, mint fill up to the value, a round white thumb.
///
/// ## Living inside a `ScrollView` (the reason for the two thresholds)
///
/// On the phone this control is stacked eight-to-eighteen deep inside a 250 pt
/// scrolling sheet, and the first build made that sheet almost unscrollable: a
/// `DragGesture(minimumDistance: 0)` wins SwiftUI's gesture arbitration
/// immediately, so a finger landing anywhere near a track grabbed the *slider*
/// and the list would not move.
///
/// The fix is two-part, and both parts are needed:
///
/// 1. **`minimumDistance` > 0 on touch platforms.** The scroll view's own pan
///    recogniser starts within a couple of points; giving the slider a 12 pt
///    threshold lets the scroll win a flick before the slider ever activates.
///    macOS keeps 0 — a pointer has no scroll gesture to lose to, and a click
///    should set the value immediately.
/// 2. **A direction test on the first movement.** If the drag that *does* reach
///    the threshold is mostly vertical, the whole sequence is ignored, so a slow
///    vertical drag over a track cannot nudge a slider by accident.
///
/// Because (1) means a plain tap no longer reaches `onEnded` on iOS, tap-to-set
/// is a separate `SpatialTapGesture` there.
///
/// 3. **Double-click / double-tap resets to 0 without a third recogniser.**
///    (2026-09-21, user request.) The reset is detected from the click/tap ends
///    the two gestures above already deliver, by ``DoubleActivation`` — see that
///    type for why a `TapGesture(count: 2)` here would have cost either
///    tap-to-set's latency or the scroll view's flick.
///
/// ## The mint fill starts at the neutral value, not at the left edge
/// On a `0...100` row those are the same point and the drawing is unchanged. On
/// a `-100...100` row (the "Màu" group, docs/ADR-0016) the fill runs from the
/// **centre** to the thumb in whichever direction the value went, which is the
/// only way a flat 2 px track can show that 0 is neutral and that the value is
/// currently below it.
struct RPSliderTrack: View {
    let value: Double
    var range: ClosedRange<Double> = Slider.range
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb
    var isEnabled: Bool = true
    var colours: [Color]?
    let onChange: (Double) -> Void
    var onCommit: () -> Void = {}

    /// Nil until the first `onChanged` of a sequence has decided whether this
    /// drag belongs to the slider (`true`) or to the scroll view (`false`).
    @State private var isMine: Bool?

    /// Remembers the previous click/tap so the next one can be recognised as the
    /// second of a double — the reset to neutral.
    @State private var doubleActivation = DoubleActivation()

    /// 0 on macOS, 12 pt on touch — see the type's note.
    private var minimumDistance: CGFloat {
        #if os(macOS)
            0
        #else
            12
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fraction = Self.fraction(of: value, in: range)
            // Where "no change" sits on the track: the left edge on a 0…100 row,
            // the middle on a −100…100 one.
            let neutral = Self.fraction(of: Slider.defaultValue, in: range)
            ZStack(alignment: .leading) {
                if let colours {
                    Capsule()
                        .fill(
                            LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing)
                        )
                        .frame(height: 3)
                } else {
                    Capsule()
                        .fill(RPTheme.sliderTrack)
                        .frame(height: 2)
                }
                if neutral > 0 {
                    // The centre tick, so the neutral position is visible even
                    // with the thumb parked somewhere else.
                    Capsule()
                        .fill(RPTheme.sliderTrack)
                        .frame(width: 1, height: 8)
                        .offset(x: width * neutral - 0.5)
                }
                if colours == nil {
                    Capsule()
                        .fill(RPTheme.accent)
                        .frame(width: width * abs(fraction - neutral), height: 2)
                        .offset(x: width * min(fraction, neutral))
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.7), radius: 2.5, y: 1)
                    .offset(x: width * fraction - thumbSize / 2)
            }
            .frame(height: geometry.size.height, alignment: .center)
            // At either end half the thumb hangs over the edge of the track: it
            // has to be there to grab, too.
            .contentShape(Rectangle().inset(by: -thumbSize / 2))
            .gesture(
                DragGesture(minimumDistance: minimumDistance)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        if isMine == nil {
                            isMine =
                                abs(gesture.translation.width)
                                >= abs(gesture.translation.height)
                        }
                        guard isMine == true else { return }
                        onChange(clamped(gesture.location.x / width))
                    }
                    .onEnded { gesture in
                        defer { isMine = nil }
                        guard isEnabled, isMine != false else { return }
                        // On macOS this `onEnded` *is* the end of a click, so it
                        // is also where a double-click is recognised. On touch a
                        // sequence that got here travelled ≥ 12 pt, i.e. it was
                        // a real drag, which `isStationary: false` tells the
                        // detector to treat as "not half of a double".
                        let travel = hypot(gesture.translation.width, gesture.translation.height)
                        finish(
                            atX: gesture.location.x, width: width,
                            isStationary: travel <= Self.clickSlop)
                    }
            )
            #if !os(macOS)
                // A tap never travels 12 pt, so on touch it needs its own
                // gesture. `SpatialTapGesture` is the one that reports where.
                .simultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { tap in
                            guard isEnabled else { return }
                            finish(atX: tap.location.x, width: width, isStationary: true)
                        }
                )
            #endif
        }
        // A pointer needs more to hit than the thumb is tall.
        .frame(height: thumbSize + (thumbSize > RPTheme.Metrics.macSliderThumb ? 3 : 10))
    }

    /// Track position (0 = left edge, 1 = right edge) of one value.
    static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    /// What a reset writes: 0, or the nearest to it the range has.
    static func neutral(in range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, Slider.defaultValue))
    }

    /// The inverse: a hit position along the track back to a slider value,
    /// clamped and rounded to whole units.
    static func value(atFraction fraction: Double, in range: ClosedRange<Double>) -> Double {
        let raw = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
        return min(range.upperBound, max(range.lowerBound, raw)).rounded()
    }

    /// How far a press may travel and still count as a click rather than a drag,
    /// in points. A mouse wobbles a point or two under a real click.
    static let clickSlop: CGFloat = 3

    /// What one finished click/tap writes: the value under it, or the neutral
    /// when it was the second of a double.
    ///
    /// Static and pure so the rule can be tested without a window
    /// (`SliderValueEntryTests.doubleClickWritesTheNeutral`), which is as close
    /// to testing the gesture as this codebase gets.
    static func activationValue(
        atFraction fraction: Double, in range: ClosedRange<Double>, isDouble: Bool
    ) -> Double {
        isDouble ? neutral(in: range) : value(atFraction: fraction, in: range)
    }

    /// The tail of both gestures: set the value (or reset it) and commit once.
    private func finish(atX x: CGFloat, width: CGFloat, isStationary: Bool) {
        let isDouble = doubleActivation.register(
            x: x, at: Date.timeIntervalSinceReferenceDate, isStationary: isStationary)
        onChange(
            Self.activationValue(
                atFraction: Double(x / width), in: range, isDouble: isDouble))
        onCommit()
    }

    private func clamped(_ fraction: CGFloat) -> Double {
        Self.value(atFraction: Double(fraction), in: range)
    }
}

// MARK: - Buttons and pills

/// The mint primary button ("Xuất", "Files", "Mở trong Chỉnh sửa").
struct RPPrimaryButton: View {
    let title: String
    var horizontalPadding: CGFloat = 18
    var verticalPadding: CGFloat = 7
    var cornerRadius: CGFloat = 8
    var fontSize: CGFloat = 13
    /// Stretch to the container's width — the mint fill has to stretch with it,
    /// so this is inside the button and not a `.frame` at the call site.
    var fillsWidth: Bool = false
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(RPTheme.text(fontSize, weight: .semibold))
                .foregroundStyle(isEnabled ? RPTheme.onAccent : RPTheme.textSecondary)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .background(
                    isEnabled ? RPTheme.accent : RPTheme.fillNeutral,
                    in: RoundedRectangle(cornerRadius: cornerRadius))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

/// A neutral (translucent white) button, the secondary of the pair.
struct RPSecondaryButton: View {
    let title: String
    var horizontalPadding: CGFloat = 14
    var verticalPadding: CGFloat = 6
    var cornerRadius: CGFloat = 8
    var fontSize: CGFloat = 12.5
    var fillsWidth = false
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(RPTheme.text(fontSize))
                .foregroundStyle(RPTheme.textPrimary)
                .lineLimit(fillsWidth ? 1 : nil)
                .minimumScaleFactor(fillsWidth ? 0.8 : 1)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .disabled(!isEnabled)
    }
}

/// A square icon button — the phone top bar's back / hold / overflow controls
/// and the macOS toolbar's tool group.
struct RPIconButton: View {
    let systemImage: String
    var accessibilityTitle: String
    var size: CGFloat = 30
    var fontSize: CGFloat = 15
    var isActive: Bool = false
    var tint: Color = RPTheme.textBright
    var background: Color = .clear
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(isActive ? RPTheme.textPrimary : tint)
                .frame(width: size, height: size)
                .background(
                    isActive ? RPTheme.fillNeutralStrong : background,
                    in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// A choice pill: the library filter row, the export option rows, the sidebar
/// filters. Selected = mint tint + mint text, otherwise neutral.
struct RPChoicePill: View {
    let title: String
    let isSelected: Bool
    var fontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 5
    var cornerRadius: CGFloat = 7
    /// The library filter row draws its active pill solid light, not mint
    /// (`background:#f2f4f7;color:#111214` in 2a).
    var selectedStyle: SelectedStyle = .mint
    let action: () -> Void

    enum SelectedStyle { case mint, solid }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(RPTheme.text(fontSize, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(background, in: RoundedRectangle(cornerRadius: cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var foreground: Color {
        guard isSelected else { return RPTheme.textSecondary }
        return selectedStyle == .mint ? RPTheme.accent : RPTheme.chromeDeep
    }

    private var background: Color {
        guard isSelected else { return RPTheme.fillNeutralSoft }
        return selectedStyle == .mint ? RPTheme.accentPill : RPTheme.textPrimary
    }
}

/// A translucent, blurred pill that sits **on the photo**: the face chips, the
/// sync toggle and the subject selector in screen 1a.
struct RPOverlayPill<Content: View>: View {
    var isSelected: Bool = false
    var cornerRadius: CGFloat = 999
    let content: Content

    init(isSelected: Bool = false, cornerRadius: CGFloat = 999, @ViewBuilder content: () -> Content)
    {
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                if isSelected {
                    shape.fill(RPTheme.accent.opacity(0.92))
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(RPTheme.overlayPill))
                        .overlay(shape.strokeBorder(RPTheme.overlayPillBorder, lineWidth: 1))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Stars

/// Five interactive stars. A second click on the same star clears the rating —
/// the rule `EditorModel.toggleRating` already implements.
struct RPStarRating: View {
    let rating: Int
    var size: CGFloat = 14
    var isEnabled: Bool = true
    let setRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    setRating(value)
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(value <= rating ? RPTheme.star : RPTheme.starEmpty)
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .accessibilityLabel("Chấm \(value) sao")
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// The read-only "★★★" caption drawn over a thumbnail.
struct RPStarCaption: View {
    let rating: Int
    var size: CGFloat = 9

    var body: some View {
        Text(String(repeating: "★", count: max(0, rating)))
            .font(RPTheme.mono(size))
            .foregroundStyle(RPTheme.star)
    }
}

// MARK: - Section label

/// The uppercase, letter-spaced caption over a sidebar or panel section
/// ("NGUỒN", "LỌC", "DA MẶT").
struct RPSectionLabel: View {
    let title: String
    var size: CGFloat = 11

    var body: some View {
        Text(title.uppercased())
            .font(RPTheme.text(size, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(RPTheme.textTertiary)
    }
}

// MARK: - Format tag

/// The `RAW` / `HEIC` / `JPEG` chip in a thumbnail's top-right corner.
struct RPFormatTag: View {
    let text: String
    var isRaw: Bool

    var body: some View {
        Text(text)
            .font(RPTheme.text(8.5, weight: .medium))
            .foregroundStyle(isRaw ? RPTheme.star : RPTheme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
    }
}
