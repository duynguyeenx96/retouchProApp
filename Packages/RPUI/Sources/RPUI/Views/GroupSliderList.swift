import RPCore
import RPEngine
import SwiftUI

/// The slider list of **one** group — the body of the phone's tool sheet and of
/// the Mac's right-hand panel.
///
/// Both screens show the same thing (label + mono value + flat track) at
/// two thumb sizes, so it is one view. What it enforces, all of it decided
/// elsewhere:
///
/// * **Default 0, and 0 is always neutral.** `RPCore.Slider` fixes each row's
///   range — 0–100 for Da / Mặt / Mắt & Răng, −100…100 centred on 0 for sixteen
///   of the eighteen "Màu" sliders (docs/ADR-0016). `EditSection.setSlider`
///   *deletes* a key set back to 0, so "absent" and "neutral" are the same
///   number and a slider centred at 50 would still make an empty document a
///   non-identity render (docs/ADR-0012). Each row carries the direction as its
///   tooltip / VoiceOver hint.
/// * **Dragging does not write to disk.** The drag mutates memory and repaints
///   the GPU canvas; the release writes `edits/<id>.json` once.
/// * **Detection-dependent groups say when they cannot work.** With no face
///   detected (no Core ML models, or no face in the frame) the Da / Mặt /
///   Mắt & Răng sliders would silently do nothing, so the group is disabled with
///   the reason written out rather than offering a dead control. The same line
///   now carries whatever the group's render node reports it could not find
///   (`SliderSectionDescriptor.notifiesFromNodeNamed` → `RenderReport.notices`);
///   the rule itself lives in ``GroupAvailability`` so it can be tested without
///   a view.
struct GroupSliderList: View {
    @Bindable var model: EditorModel
    let section: SliderSectionDescriptor
    var thumbSize: CGFloat = RPTheme.Metrics.macSliderThumb
    /// The uppercase caption above the list ("DA MẶT"). The Mac panel shows it;
    /// the phone sheet has no room.
    var showsCaption = false
    /// For the white picker beside the white balance buttons.
    var chrome: EditorChrome?

    /// Why this group cannot do anything right now, or `nil` when it can.
    ///
    /// Re-evaluated on every render, deliberately: see ``GroupAvailability``.
    private var blockedReason: String? {
        GroupAvailability.blockedReason(
            section: section,
            detectedFaceCount: model.detectedFaceCount,
            hasSkin: model.hasSkin,
            preview: GroupAvailability.previewState(of: model.live),
            notices: model.live?.detectionNotices ?? [:])
    }

    /// Whether this group's **switches** stay usable while ``blockedReason`` is
    /// showing. The rule and its reasoning live in
    /// ``GroupAvailability/togglesEnabled(section:)`` so they can be tested
    /// without building a view, the same as ``blockedReason``.
    private var togglesEnabled: Bool {
        guard GroupAvailability.togglesEnabled(section: section) else { return false }
        // One switched on by a paste can be switched off without a profile.
        return section.key != EditState.SectionKey.lens || model.live?.lensProfile != nil
            || model.isToggleOn(LensSettings.Key.profile, in: section.storageKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsCaption {
                RPSectionLabel(title: section.sectionCaption)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
            }
            if let blockedReason, !section.isPerImage {
                Label(blockedReason, systemImage: "info.circle")
                    .font(RPTheme.text(11))
                    .foregroundStyle(RPTheme.textTertiary)
                    .padding(.vertical, 8)
            }
            if section.isPerImage {
                BlemishControls(model: model, thumbSize: thumbSize)
            } else if section.isLocked {
                ForEach(section.plannedParameters, id: \.self) { name in
                    RPSliderRow(
                        label: name, value: 0, thumbSize: thumbSize, isEnabled: false,
                        onChange: { _ in })
                }
                .opacity(RPTheme.lockedOpacity)
            } else if section.isTool {
                ColorMatchControls(model: model).padding(.top, 8)
                LightStatus(model: model).padding(.top, 12)
            } else {
                // Before the sliders: a switch does the bulk of the work.
                ForEach(section.toggles) { toggle in
                    RPToggleRow(
                        label: toggle.label,
                        detail: toggle.detail,
                        // `storageKey` for the same reason the sliders use it:
                        // "Sửa da" is a panel over the `mask` namespace, which
                        // it shares with "Khoá nền".
                        isOn: model.isToggleOn(toggle.key, in: section.storageKey),
                        isEnabled: togglesEnabled,
                        onChange: { isOn in
                            // One tap, one write — see `EditorModel.setToggle`.
                            model.setToggle(toggle.key, in: section.storageKey, to: isOn)
                        })
                }
                if section.key == EditState.SectionKey.lens {
                    LensProfileStatus(model: model)
                }
                if section.key == EditState.SectionKey.color {
                    ColorGroupList(model: model, section: section, chrome: chrome) {
                        parameter, style in
                        row(
                            parameter, label: style.label, colours: style.colours,
                            unit: style.unit)
                    }
                } else {
                    ForEach(section.parameters) { parameter in
                        if parameter.key == LensSettings.Key.perspective.first {
                            RPSectionLabel(title: "Phối cảnh")
                                .padding(.top, 14)
                                .padding(.bottom, 4)
                        }
                        row(parameter)
                    }
                }
            }
        }
    }

    private func row(
        _ parameter: SliderParameter, label: String? = nil, colours: [Color]? = nil,
        unit: SliderValueUnit? = nil
    ) -> some View {
        RPSliderRow(
            label: label ?? parameter.label,
            direction: parameter.direction,
            // `storageKey`, never `key`: "Mắt" and "Răng" are two
            // panels over the one `eyesTeeth` namespace.
            value: model.slider(parameter.key, in: section.storageKey),
            range: parameter.range,
            thumbSize: thumbSize,
            // The one slider about skin that has to know where the eyes are.
            isEnabled: blockedReason == nil
                && !(parameter.key == SkinSliders.Key.darkCircle && model.detectedFaceCount == 0),
            unit: unit ?? Self.unit(for: parameter.key),
            trackColours: colours,
            onChange: { value in
                model.setSlider(parameter.key, in: section.storageKey, to: value)
            },
            onCommit: {
                // One disk write per drag, at the end.
                Task { await model.commitEditState() }
            })
    }

    /// "Nhiệt độ" is a **Kelvin** row — it shows "5200K" instead of its raw
    /// −100…100 amount, which is meaningless to a photographer on its own, and
    /// since 2026-09-21 it also *accepts* a typed Kelvin (2026-09-21, user
    /// request after shipping docs/ADR-0023's real Kelvin/Bradford model — the
    /// number next to the slider should say, and take, what the model actually
    /// computes, the same way Lightroom's does).
    ///
    /// `RenderRequest.referenceColorTemperatureKelvin` has no producer yet
    /// (ADR-0023 §"What this round did not do" — real RAW/EXIF Kelvin is Phase 2
    /// spike S4), so this passes the same `WhiteBalance.defaultNeutralKelvin`
    /// (6500K/D65) the render node falls back to: the label and the pixels agree
    /// because they call the same function with the same neutral.
    ///
    /// Everything else is `.amount`, whose raw number already *is* the value
    /// (EV, %, …).
    private static func unit(for key: String) -> SliderValueUnit {
        guard key == ColorSliders.Key.wbTemperature else { return .amount }
        return .kelvin(neutral: WhiteBalance.defaultNeutralKelvin)
    }
}

/// The **top level** of ``RailLayout`` — ten tool buttons plus the pinned Màu
/// chip — drawn as the phone's bottom row (screen 3a) or the Mac's far-right
/// rail (screen 3f). The sub-features of a parent ("Mặt", "Cơ thể") are not
/// here: they are one level in, in ``RailChildStrip``.
///
/// Three rules, the first two carried over unchanged from the six-group rail
/// this replaced:
///
/// * **Locked items are dimmed to 38 % and inert** — shown, not hidden, so the
///   shell carries the whole future taxonomy (docs/design/SPEC.md rule 4). A
///   parent is locked only when every child is, which today is "Cơ thể".
/// * **Highlight follows the *panel*, not the item** — an item lights up when
///   the open panel is the one it opens, and a **parent** lights up when the
///   open panel is any of its children's (`RailItemDescriptor.opensPanel`).
///   Since 2026-09-18 no two *siblings* share a panel: that was the duplicate
///   "Bọng mắt" / "Kiềm dầu" behaviour the user reported, and both duplicates
///   are gone.
/// * **A parent's tap opens its first working child** and the panel then shows
///   the strip, so the second level is never a dead end.
///
/// Eleven items still do not fit a phone's width comfortably, so the row keeps its
/// horizontal scroll and fixed item width.
///
/// **Màu is pinned outside that scroll view**, at the leading edge behind a
/// hairline: the canvas's `RAIL` const has no colour entry, so replacing the old
/// six-group tab row with it orphaned the eighteen working Color sliders. SPEC
/// (§"macOS panel (3f) structural note") asks for it back as an always-visible
/// top-level tab alongside the rail, which is what `RailLayout.colorItem` is —
/// same icon, label and selected treatment as the others, just not scrollable.
/// Leading because colour is the user's first step.
struct GroupTabRow: View {
    @Bindable var chrome: EditorChrome
    /// Has the tools of the Mac's toolbar in front of the groups (docs/ADR-0054).
    var model: EditorModel?
    /// How many sliders of the panel behind each item the active shot carries,
    /// for the small "this group is doing something" dot. Takes the **panel**
    /// rather than a namespace string so that two panels sharing one namespace
    /// (Mắt / Răng, Mịn da / Kiềm dầu) count only their own sliders. An item with
    /// no panel behind it can carry nothing, so it never shows the dot; a parent
    /// adds its children's up.
    var activeCount: (SliderSectionDescriptor) -> Int = { _ in 0 }

    var body: some View {
        HStack(spacing: 0) {
            item(RailLayout.colorItem).padding(.leading, 6)
            separator
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(RailLayout.phoneItems) { railItem in
                        item(railItem)
                        // Next to what it is part of.
                        if railItem.id == "skinGroup", let model {
                            PhoneToolTabs(model: model, chrome: chrome)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .scrollIndicators(.hidden)
            if let model {
                separator
                PhoneAutoTab(model: model).padding(.trailing, 6)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var separator: some View {
        Rectangle()
            .fill(RPTheme.hairlineStrong)
            .frame(width: 1, height: 34)
            .padding(.horizontal, 3)
    }

    /// One tab, used both for the pinned Màu chip and for the scrolling ones so
    /// the two cannot end up looking different.
    @ViewBuilder
    private func item(_ item: RailItemDescriptor) -> some View {
        let isActive = chrome.isPhoneItemActive(item)
        Button {
            withAnimation(.easeOut(duration: 0.2)) { chrome.selectPhoneItem(item) }
        } label: {
            PhoneTab(
                systemImage: item.systemImage, label: item.label, isActive: isActive,
                hasDot: RailDot.count(for: item, activeCount: activeCount) > 0
            )
            .opacity(item.isLocked ? RPTheme.lockedOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(item.isLocked)
        .accessibilityLabel(item.label)
        .accessibilityHint(item.isLocked ? item.lockedHint : "")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// Icon over label, as every tab of the phone's bottom row looks.
struct PhoneTab: View {
    let systemImage: String
    let label: String
    var isActive = false
    var hasDot = false
    var isBusy = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .regular))
                }
                if hasDot {
                    Circle()
                        .fill(RPTheme.accent)
                        .frame(width: 5, height: 5)
                        .offset(x: 6, y: -2)
                }
            }
            .frame(height: 20)
            Text(label)
                .font(RPTheme.text(9.5, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(isActive ? RPTheme.accent : RPTheme.textMuted)
        // Wide enough for the longest label, narrow enough for about six of them.
        .frame(width: 58)
        .padding(.vertical, 8)
        .rpSelected(isActive, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

/// "Tự động", at the trailing end of the phone's bottom row and never scrolled away.
struct PhoneAutoTab: View {
    let model: EditorModel

    var body: some View {
        if let progress = model.autoProgress {
            let isBatch = progress.total > 1
            Button { model.stopAuto() } label: {
                PhoneTab(
                    systemImage: "", label: isBatch ? "Dừng \(progress.done)/\(progress.total)" : "Đang chỉnh",
                    isBusy: true)
            }
            .buttonStyle(.plain)
            .disabled(!isBatch || progress.isStopping)
        } else {
            let count = model.autoTargetIDs.count
            let isEnabled = count > 0 && !model.isPastingSettings
            Button { Task { await model.autoAdjust() } } label: {
                PhoneTab(
                    systemImage: "wand.and.rays", label: count > 1 ? "Tự động · \(count)" : "Tự động")
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : RPTheme.lockedOpacity)
            .accessibilityLabel(count > 1 ? "Tự động chỉnh \(count) ảnh" : "Tự động chỉnh ảnh")
        }
    }
}

/// "Tẩy vết" and "Cắt & xoay" in the phone's bottom row.
struct PhoneToolTabs: View {
    let model: EditorModel
    @Bindable var chrome: EditorChrome

    var body: some View {
        tool(.mask, label: "Mask", hasDot: !model.activeEditState.localMasks.isEmpty)
        tool(.heal, label: "Tẩy vết", hasDot: model.hasRetouching)
        tool(.erase, label: "Xoá vật thể", hasDot: !model.erasedObjects.isEmpty)
        tool(.crop, label: "Cắt & xoay", hasDot: !model.crop.isIdentity)
    }

    private func tool(_ tool: EditorChrome.MacTool, label: String, hasDot: Bool) -> some View {
        let isEnabled = model.activeShot != nil
        return Button { chrome.macTool = tool } label: {
            PhoneTab(systemImage: tool.systemImage, label: label, hasDot: hasDot)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : RPTheme.lockedOpacity)
    }
}

/// How many moved sliders sit behind one rail item — its own panel's for a leaf,
/// all of its children's added up for a parent.
///
/// A free function rather than a method on the descriptor because the count
/// comes from the document, which `RPUI`'s model layer owns and `RailLayout`
/// (pure data) must not reach into.
enum RailDot {
    static func count(
        for item: RailItemDescriptor, activeCount: (SliderSectionDescriptor) -> Int
    ) -> Int {
        item.sectionKeys
            .compactMap(SliderPanelLayout.section(forKey:))
            .reduce(0) { $0 + activeCount($1) }
    }
}

/// Puts its views side by side and starts a new line where the next one does not fit.
struct WrappingRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let frames = Self.frames(
            of: subviews.map { $0.sizeThatFits(.unspecified) }, spacing: spacing,
            width: proposal.width ?? .infinity)
        return CGSize(
            width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let frames = Self.frames(
            of: subviews.map { $0.sizeThatFits(.unspecified) }, spacing: spacing,
            width: bounds.width)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    static func frames(of sizes: [CGSize], spacing: CGFloat, width: CGFloat) -> [CGRect] {
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        return sizes.map { size in
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + lineHeight + spacing)
                lineHeight = 0
            }
            defer {
                origin.x += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}

/// The **second level**: the sub-features of whichever body part the open panel
/// belongs to, drawn as a pill strip inside the panel itself (2026-09-18).
///
/// It is deliberately the same visual language as ``GroupTabRow`` / the Mac
/// rail's selected state — icon + label, on a raised plate when active,
/// 38 % and inert when locked — one level deeper rather than a new kind of
/// chrome. It appears only when ``EditorChrome/activeRailParent`` is non-nil, so
/// a top-level leaf's panel (Trang điểm, Tóc, Màu) looks exactly as it did.
struct RailChildStrip: View {
    @Bindable var chrome: EditorChrome
    /// The body part whose children this strip draws.
    let parent: RailItemDescriptor
    /// Same "this group is doing something" dot as the rail's.
    var activeCount: (SliderSectionDescriptor) -> Int = { _ in 0 }
    /// The phone has no room for what cannot be used.
    var hidesLocked = false
    /// On the Mac a second line instead of scrolling sideways: a mouse has no sideways
    /// wheel, and "Tạo khối" stood past the edge with nothing to say so.
    var wraps = false

    var body: some View {
        Group {
            if wraps {
                WrappingRow(spacing: 4) { pills }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) { pills }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nhóm \(parent.label)")
    }

    private var pills: some View {
        ForEach((parent.children ?? []).filter { !hidesLocked || !$0.isLocked }) { pill($0) }
    }

    @ViewBuilder
    private func pill(_ child: RailItemDescriptor) -> some View {
        let isActive = child.opensPanel(chrome.activeGroupKey)
        Button {
            chrome.selectRailItem(child)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: child.systemImage)
                    .font(.system(size: 12))
                Text(child.label)
                    .font(RPTheme.text(11, weight: .medium))
                    .lineLimit(1)
                if RailDot.count(for: child, activeCount: activeCount) > 0 {
                    Circle().fill(RPTheme.accent).frame(width: 4, height: 4)
                }
            }
            .foregroundStyle(isActive ? RPTheme.accent : RPTheme.textMuted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .rpSelected(isActive, in: Capsule())
            .contentShape(Capsule())
            .opacity(child.isLocked ? RPTheme.lockedOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(child.isLocked)
        .help(child.isLocked ? "\(child.label) — \(child.lockedHint)" : child.label)
        .accessibilityLabel(child.label)
        .accessibilityHint(child.isLocked ? child.lockedHint : "")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// The macOS far-right rail: the same top-level tools as icon-and-label
/// buttons, the active one on a raised plate.
///
/// **The label was missing** until 2026-09-22 — a user could not tell which
/// button did what from an icon alone (*"text label ở dưới các button
/// features của tao đâu, sao tao biết cái nào là chức năng nào?"*), the same
/// complaint that renamed "Mẫu" to "Preset" and put text on the preset
/// panel's own buttons. This is the one surface that had not caught up: every
/// other rail in the app (``GroupTabRow``, the phone's, and
/// ``RailChildStrip``) already draws an icon with its label underneath — this
/// one now matches instead of being the odd one out.
///
/// It scrolls vertically, as it did when the rail was a flat nineteen — the
/// hierarchy made it shorter, not fixed-height.
///
/// **Màu is pinned above that scroll view**, behind a hairline, for the reason
/// spelled out on ``GroupTabRow``: the canvas's rail has no colour entry and the
/// Color panel's eighteen sliders would otherwise have no way in. On top
/// because colour is the user's first step.
struct GroupIconRail: View {
    @Bindable var chrome: EditorChrome
    /// Off while the left panel has the presets.
    var showsPresets = true

    private var items: [RailItemDescriptor] {
        RailLayout.items.filter { item in
            if case .presetLibrary = item.presentation { return showsPresets }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            item(RailLayout.colorItem)
                .padding(.top, 10)
                .padding(.bottom, 6)
            Rectangle()
                .fill(RPTheme.hairlineStrong)
                .frame(width: 28, height: 1)
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    ForEach(items) { railItem in
                        item(railItem)
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
        }
        .frame(width: RPTheme.Metrics.macRailWidth)
        .frame(maxHeight: .infinity)
        .background(RPTheme.chrome)
        .overlay(alignment: .leading) {
            Rectangle().fill(RPTheme.hairline).frame(width: 1)
        }
    }

    /// One icon-over-label button, used both for the pinned Màu item and for
    /// the scrolling ones — the same shape ``GroupTabRow``'s own item draws,
    /// just stacked in a narrower column instead of a horizontal row.
    @ViewBuilder
    private func item(_ item: RailItemDescriptor) -> some View {
        let isActive = chrome.isRailItemActive(item)
        Button {
            chrome.selectRailItem(item)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 16))
                    .frame(height: 20)
                Text(item.label)
                    .font(RPTheme.text(9, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isActive ? RPTheme.accent : RPTheme.textMuted)
            .frame(width: RPTheme.Metrics.macRailWidth - 8)
            .padding(.vertical, 6)
            .rpSelected(isActive, in: RoundedRectangle(cornerRadius: 10))
            .opacity(item.isLocked ? RPTheme.lockedOpacity : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(item.isLocked)
        .help(item.isLocked ? "\(item.label) — \(item.lockedHint)" : item.label)
        .accessibilityLabel(item.label)
        .accessibilityHint(item.isLocked ? item.lockedHint : "")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}
