import RPCore
import RPEngine
import SwiftUI

/// "Mask", in the panel slot (docs/ADR-0065): people and their parts are found by
/// themselves, and each mask has light and colour of its own.
struct MasksPanel: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    var isCompact = false

    /// The maker is open over a list that has something in it.
    @State private var isAdding = false

    private var live: LivePreviewController? { model.live }
    private var showsMaker: Bool { isAdding || model.masks.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(RPTheme.hairline)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.activeShot == nil {
                            MaskNote("Chọn một ảnh để tạo mask.")
                        } else if live == nil || live?.failureMessage != nil {
                            MaskNote("Không có preview GPU nên chưa làm mask được.")
                        } else {
                            if showsMaker {
                                MaskMaker(
                                    model: model, chrome: chrome,
                                    close: model.masks.isEmpty ? nil : { isAdding = false }
                                ) { isAdding = false }
                            } else {
                                RPSecondaryButton(
                                    title: "Mask mới", verticalPadding: 8, fillsWidth: true,
                                    isEnabled: model.canAddMask
                                ) { isAdding = true }
                            }
                            if !model.masks.isEmpty {
                                MaskList(model: model, chrome: chrome)
                            }
                            if let mask = model.mask(chrome.pickedMask) {
                                MaskDetail(
                                    model: model, chrome: chrome, mask: mask, isCompact: isCompact)
                                    .id(mask.id)
                            }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: chrome.pickedMask) { _, id in
                    // The phone's sheet is lower than the list.
                    guard isCompact, let id else { return }
                    withAnimation { reader.scrollTo(id, anchor: .top) }
                }
            }
            if !isCompact {
                Divider().overlay(RPTheme.hairline)
                RPPrimaryButton(title: "Xong", fillsWidth: true) { chrome.macTool = .pan }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        // Looked for when the panel is opened, and again for the next photo.
        .task(id: live?.shotMasksReady) { await live?.findPeople() }
        .onChange(of: model.activeShot?.id) { _, _ in isAdding = false }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: EditorChrome.MacTool.mask.systemImage)
                .font(.system(size: 15))
                .foregroundStyle(RPTheme.accent)
            Text(EditorChrome.MacTool.mask.title)
                .font(RPTheme.text(14, weight: .semibold))
                .foregroundStyle(RPTheme.textPrimary)
            Spacer()
            RPSecondaryButton(
                title: "Xoá hết", horizontalPadding: 8, verticalPadding: 3, cornerRadius: 6,
                fontSize: 12, isEnabled: !model.masks.isEmpty
            ) { model.removeAllMasks() }
            .help("Bỏ hết các mask của ảnh này. Hoàn tác được")
            if isCompact { ToolDoneButton(chrome: chrome) }
        }
        .padding(.horizontal, 16)
        .padding(.top, isCompact ? 6 : 14)
        .padding(.bottom, isCompact ? 8 : 12)
    }
}

private struct MaskNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(RPTheme.text(11))
            .foregroundStyle(RPTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A person's face, round. A number where no picture could be cut.
private struct PersonPortrait: View {
    let card: PersonCard?
    let index: Int
    let side: CGFloat

    var body: some View {
        Group {
            if let portrait = card?.portrait {
                Image(decorative: portrait, scale: 1).resizable().scaledToFill()
            } else {
                Text("\(index + 1)")
                    .font(RPTheme.text(side * 0.4, weight: .semibold))
                    .foregroundStyle(RPTheme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RPTheme.fillNeutral)
            }
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

// MARK: - Making masks

/// Who, then which parts of them.
private struct MaskMaker: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let close: (() -> Void)?
    let made: () -> Void

    @State private var picked: Set<Int> = []
    @State private var takesEveryone = false
    @State private var kinds: Set<MaskPart.Kind> = []

    private var cards: [PersonCard] { model.live?.personCards ?? [] }
    private var people: [PersonCard] {
        takesEveryone ? cards : cards.filter { picked.contains($0.id) }
    }
    private var offered: [MaskPart.Kind] {
        MaskPart.Kind.ofPerson.filter { kind in people.contains { $0.kinds.contains(kind) } }
    }
    private var chosen: [MaskPart.Kind] { offered.filter(kinds.contains) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.live?.localMaskBuilder == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    MaskNote("Đang tìm người trong ảnh…")
                }
            } else if cards.isEmpty {
                MaskNote("Không thấy người nào trong ảnh. Bạn vẫn vẽ mask bằng cọ được.")
            } else {
                peopleRow
                if !people.isEmpty { partsRow }
                makeButtons
            }
            HStack(spacing: 8) {
                RPSecondaryButton(
                    title: "Nền", horizontalPadding: 6, fontSize: 12, fillsWidth: true,
                    isEnabled: !cards.isEmpty && model.canAddMask
                ) { add([LocalMask(parts: [MaskPart(.background)])]) }
                .help("Mọi thứ trừ người")
                RPSecondaryButton(
                    title: "Vẽ bằng cọ", horizontalPadding: 6, fontSize: 12, fillsWidth: true,
                    isEnabled: model.canAddMask && model.live?.canPaintManualMask == true
                ) {
                    add([LocalMask(parts: [MaskPart(.brush)])])
                    chrome.maskBrush = .add
                }
                .help("Một mask trống, tô vào đâu thì tác động ở đó")
                if let close {
                    RPSecondaryButton(
                        title: "Huỷ", horizontalPadding: 6, fontSize: 12, fillsWidth: true,
                        action: close)
                }
            }
        }
        .onChange(of: cards.map(\.id), initial: true) { _, ids in
            picked = ids.count == 1 ? [0] : []
            takesEveryone = false
        }
    }

    private var peopleRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            RPSectionLabel(title: "Chọn người")
            WrappingRow(spacing: 6) {
                ForEach(cards) { card in
                    let isOn = !takesEveryone && picked.contains(card.id)
                    Button {
                        takesEveryone = false
                        picked.formSymmetricDifference([card.id])
                    } label: {
                        person("Người \(card.id + 1)", isOn: isOn) {
                            PersonPortrait(card: card, index: card.id, side: 40)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                }
                if cards.count > 1 {
                    Button { takesEveryone.toggle() } label: {
                        person("Mọi người", isOn: takesEveryone) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(RPTheme.textSecondary)
                                .frame(width: 40, height: 40)
                                .background(RPTheme.fillNeutral, in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(takesEveryone ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
    }

    private func person(
        _ title: String, isOn: Bool, @ViewBuilder picture: () -> some View
    ) -> some View {
        VStack(spacing: 4) {
            picture()
            Text(title)
                .font(RPTheme.text(10, weight: .medium))
                .foregroundStyle(isOn ? RPTheme.accent : RPTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 60)
        .padding(.vertical, 6)
        .rpSelected(isOn, in: RoundedRectangle(cornerRadius: 8), idle: RPTheme.fillNeutralSoft)
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    private var partsRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            RPSectionLabel(title: "Chọn vùng")
            WrappingRow(spacing: 6) {
                ForEach(offered, id: \.self) { kind in
                    RPChoicePill(
                        title: kind.title, isSelected: kinds.contains(kind), horizontalPadding: 10
                    ) { kinds.formSymmetricDifference([kind]) }
                }
            }
        }
    }

    @ViewBuilder private var makeButtons: some View {
        let separate = masks(separately: true)
        HStack(spacing: 8) {
            RPPrimaryButton(
                title: separate.count > 1 ? "Tạo 1 mask gộp" : "Tạo mask", horizontalPadding: 6,
                fontSize: 12, fillsWidth: true,
                isEnabled: !separate.isEmpty && model.canAddMask
            ) { add(masks(separately: false)) }
            if separate.count > 1 {
                RPSecondaryButton(
                    title: "Tách \(separate.count) mask", horizontalPadding: 6,
                    verticalPadding: 7, fontSize: 12, fillsWidth: true,
                    isEnabled: model.masks.count + separate.count <= EditState.mostLocalMasks
                ) { add(separate) }
                .help("Mỗi vùng một mask, chỉnh riêng được")
            }
        }
    }

    private func masks(separately: Bool) -> [LocalMask] {
        LocalMask.new(chosen, of: takesEveryone ? nil : people, separately: separately)
    }

    private func add(_ masks: [LocalMask]) {
        guard model.addMasks(masks) else { return }
        chrome.pickedMask = masks.first?.id
        chrome.showsMaskArea = true
        kinds = []
        made()
    }
}

// MARK: - The list

private struct MaskList: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(MaskGroup.groups(of: model.masks), id: \.group) { group, masks in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if case .person(let index) = group {
                            PersonPortrait(card: card(index), index: index, side: 20)
                        }
                        RPSectionLabel(title: group.title)
                    }
                    ForEach(masks) { row($0) }
                }
            }
        }
    }

    private func card(_ index: Int) -> PersonCard? {
        model.live?.personCards.first { $0.id == index }
    }

    private func row(_ mask: LocalMask) -> some View {
        let isPicked = chrome.pickedMask == mask.id
        let isMissing = model.live?.isMissing(mask) == true
        return HStack(spacing: 8) {
            Button {
                chrome.pickedMask = isPicked ? nil : mask.id
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: mask.parts.first?.kind.systemImage ?? "circle.dashed")
                        .font(.system(size: 12))
                        .frame(width: 16)
                    Text(mask.title)
                        .font(RPTheme.text(12, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if isMissing {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(RPTheme.warning)
                            .help("Ảnh này không có vùng mà mask cần")
                            .accessibilityLabel("Ảnh này không có vùng mà mask cần")
                    }
                }
                .foregroundStyle(isPicked ? RPTheme.accent : RPTheme.textSecondary)
                .opacity(mask.isOn ? 1 : 0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
            RPIconButton(
                systemImage: mask.isOn ? "eye" : "eye.slash",
                accessibilityTitle: mask.isOn ? "Tắt tạm \(mask.title)" : "Bật lại \(mask.title)",
                size: 22, fontSize: 11, tint: RPTheme.textTertiary
            ) {
                model.changeMask(mask.id) { $0.isOn.toggle() }
                model.commitMasks()
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .rpSelected(isPicked, in: RoundedRectangle(cornerRadius: 7), idle: RPTheme.fillNeutralSoft)
        #if os(macOS)
            .onHover { inside in
                if inside {
                    chrome.hoveredMask = mask.id
                } else if chrome.hoveredMask == mask.id {
                    chrome.hoveredMask = nil
                }
            }
            .onDisappear { if chrome.hoveredMask == mask.id { chrome.hoveredMask = nil } }
        #endif
    }
}

// MARK: - One mask

private struct MaskDetail: View {
    @Bindable var model: EditorModel
    @Bindable var chrome: EditorChrome
    let mask: LocalMask
    let isCompact: Bool

    private var thumbSize: CGFloat {
        isCompact ? RPTheme.Metrics.phoneSliderThumb : RPTheme.Metrics.macSliderThumb
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(RPTheme.hairline)
            if model.live?.isMissing(mask) == true {
                MaskNote(
                    "Ảnh này không có vùng mà mask cần, nên nó chưa làm gì. Bạn vẫn tô thêm "
                        + "bằng cọ được.")
            }
            if mask.parts.count > 1 { parts }
            HStack(spacing: 8) {
                region("Thêm vùng", removes: false)
                region("Bớt vùng", removes: true)
            }
            if let mode = chrome.maskBrush { brush(mode) }
            RPToggleRow(
                label: "Hiện vùng mask", detail: "Phủ đỏ lên chỗ mask này tác động.",
                isOn: chrome.showsMaskArea, isEnabled: chrome.maskBrush == nil,
                onChange: { chrome.showsMaskArea = $0 })
            RPToggleRow(
                label: "Đảo vùng", detail: "Tác động ở mọi chỗ trừ vùng này.",
                isOn: mask.isInverted,
                onChange: { isOn in change { $0.isInverted = isOn } })
            sliders
            HStack(spacing: 8) {
                mergeMenu
                RPSecondaryButton(title: "Xoá mask", fontSize: 12, fillsWidth: true) {
                    model.removeMask(mask.id)
                }
            }
        }
    }

    private func change(_ edit: (inout LocalMask) -> Void) {
        model.changeMask(mask.id, edit)
        model.commitMasks()
    }

    // MARK: What it covers

    private var parts: some View {
        WrappingRow(spacing: 5) {
            ForEach(Array(mask.parts.enumerated()), id: \.offset) { index, part in
                HStack(spacing: 5) {
                    Text((part.removes ? "− " : "") + part.title(naming: mask.onlyPerson == nil))
                        .font(RPTheme.text(11, weight: .medium))
                    if canRemove(index) {
                        Button {
                            change { $0.parts.remove(at: index) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .frame(width: 14, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Bỏ \(part.kind.title) khỏi mask")
                    }
                }
                .foregroundStyle(RPTheme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RPTheme.fillNeutral, in: Capsule())
            }
        }
    }

    /// Something must be left for the others to be taken from.
    private func canRemove(_ index: Int) -> Bool {
        mask.parts.enumerated().contains { $0.offset != index && !$0.element.removes }
    }

    private func region(_ title: String, removes: Bool) -> some View {
        let cards = model.live?.personCards ?? []
        return MaskMenu(title: title) {
            if model.live?.canPaintManualMask == true {
                Button("Bằng cọ") { chrome.maskBrush = removes ? .subtract : .add }
                Divider()
            }
            ForEach(cards) { card in
                if cards.count > 1 {
                    Menu("Người \(card.id + 1)") { kinds(card, removes: removes) }
                } else {
                    kinds(card, removes: removes)
                }
            }
            if !cards.isEmpty {
                Button("Nền") { add(MaskPart(.background, removes: removes)) }
            }
        }
    }

    private func kinds(_ card: PersonCard, removes: Bool) -> some View {
        ForEach(card.kinds, id: \.self) { kind in
            Button(kind.title) {
                add(MaskPart(kind, person: card.id, place: card.place, removes: removes))
            }
        }
    }

    private func add(_ part: MaskPart) {
        change { mask in
            // The other way round would leave nothing of it.
            mask.parts.removeAll {
                $0.kind == part.kind && $0.person == part.person && $0.removes == part.removes
            }
            mask.parts.append(part)
        }
        chrome.showsMaskArea = true
    }

    private func brush(_ mode: BrushMode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RPSectionLabel(title: "Cọ")
            HStack(spacing: 6) {
                RPChoicePill(title: "Tô thêm", isSelected: mode == .add) {
                    chrome.maskBrush = .add
                }
                RPChoicePill(title: "Xoá bớt", isSelected: mode == .subtract) {
                    chrome.maskBrush = .subtract
                }
                Spacer(minLength: 0)
                RPSecondaryButton(
                    title: "Cất cọ", horizontalPadding: 10, verticalPadding: 4, fontSize: 12
                ) { chrome.maskBrush = nil }
            }
            RPSliderRow(
                label: "Cỡ cọ · \(chrome.maskBrushSettings.radiusText)",
                direction: "Phím [ và ] cũng đổi cỡ cọ",
                value: chrome.maskBrushSettings.size, thumbSize: thumbSize,
                onChange: { chrome.maskBrushSettings.size = $0 })
            RPSliderRow(
                label: "Độ cứng", direction: "Viền cọ sắc hơn",
                value: chrome.maskBrushSettings.hardness, thumbSize: thumbSize,
                onChange: { chrome.maskBrushSettings.hardness = $0 })
            if model.hasStrokes(on: mask.id) {
                RPSecondaryButton(
                    title: "Bỏ các nét cọ", horizontalPadding: 10, verticalPadding: 5,
                    fontSize: 11.5
                ) { model.removeStrokes(on: mask.id) }
            }
        }
    }

    // MARK: Light and colour

    private static let colour = SliderPanelLayout.section(forKey: EditState.SectionKey.color)

    private var sliders: some View {
        VStack(alignment: .leading, spacing: 0) {
            RPSliderRow(
                label: "Độ mạnh", direction: "Bao nhiêu phần của các thanh trượt bên dưới",
                value: mask.amount, thumbSize: thumbSize,
                onChange: { value in slide { $0.amount = value } }, onCommit: model.commitMasks)
            ForEach(ColorPanelGroup.basicParts, id: \.title) { part in
                RPSectionLabel(title: part.title)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                ForEach(part.keys, id: \.self) { key in
                    if let slider = Self.colour?.parameters.first(where: { $0.key == key }) {
                        RPSliderRow(
                            label: slider.label, direction: slider.direction,
                            value: mask.values.slider(key), range: slider.range,
                            thumbSize: thumbSize,
                            trackColours: ColorGroupList<EmptyView>.whiteBalanceColours[key],
                            onChange: { value in
                                slide {
                                    $0.values.setSlider(key, to: value, range: slider.range)
                                }
                            }, onCommit: model.commitMasks)
                    }
                }
            }
            RPSecondaryButton(
                title: "Đặt lại thanh trượt", horizontalPadding: 10, verticalPadding: 5,
                fontSize: 11.5, isEnabled: !mask.values.isEmpty
            ) { change { $0.values = EditSection() } }
            .padding(.top, 8)
        }
    }

    private func slide(_ edit: (inout LocalMask) -> Void) {
        // The red would hide what the slider does.
        if chrome.maskBrush == nil { chrome.showsMaskArea = false }
        chrome.hoveredMask = nil
        model.changeMask(mask.id, edit)
    }

    // MARK: Joining

    private var mergeMenu: some View {
        let others = model.masksToMerge(with: mask.id)
        return MaskMenu(title: "Gộp với…", isEnabled: !others.isEmpty) {
            ForEach(others) { other in
                Button(MaskGroup(other).title + " · " + other.title) {
                    merge([other.id])
                }
            }
            if others.count > 1 {
                Divider()
                Button("Tất cả") { merge(others.map(\.id)) }
            }
        }
        .help("Gộp vùng của mask khác vào mask này, giữ thanh trượt của mask này")
    }

    private func merge(_ others: [LocalMask.ID]) {
        model.mergeMasks(others, into: mask.id)
        chrome.showsMaskArea = true
    }
}

/// A menu that looks like ``RPSecondaryButton``.
private struct MaskMenu<Items: View>: View {
    let title: String
    var isEnabled = true
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 5) {
                Text(title).font(RPTheme.text(12))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(RPTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }
}
