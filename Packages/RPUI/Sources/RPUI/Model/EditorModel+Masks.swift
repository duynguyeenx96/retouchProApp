import CoreGraphics
import RPCore
import RPEngine

/// The masks of the open photo (docs/ADR-0065).
extension EditorModel {
    var masks: [LocalMask] { activeEditState.localMasks }

    func mask(_ id: LocalMask.ID?) -> LocalMask? {
        id.flatMap { id in masks.first { $0.id == id } }
    }

    var canAddMask: Bool { activeShot != nil && masks.count < EditState.mostLocalMasks }

    /// `false` when there is no room for all of them.
    @discardableResult
    func addMasks(_ new: [LocalMask]) -> Bool {
        guard activeShot != nil, !new.isEmpty,
            masks.count + new.count <= EditState.mostLocalMasks
        else { return false }
        changeMasks { $0 += new }
        commitMasks()
        return true
    }

    /// Shown at once; written down by ``commitMasks()``.
    func changeMask(_ id: LocalMask.ID, _ edit: (inout LocalMask) -> Void) {
        changeMasks { masks in
            guard let index = masks.firstIndex(where: { $0.id == id }) else { return }
            edit(&masks[index])
        }
    }

    /// Its strokes go with it, and come back with it when that is undone.
    func removeMask(_ id: LocalMask.ID) {
        var state = activeEditState
        state.localMasks = masks.filter { $0.id != id }
        guard state != activeEditState else { return }
        replace(editState: state, strokes: activeStrokes.filter { $0.maskID != id })
    }

    func removeAllMasks() {
        guard !masks.isEmpty else { return }
        var state = activeEditState
        state.localMasks = []
        replace(editState: state, strokes: activeStrokes.filter { $0.target != .region })
    }

    func commitMasks() { Task { await commitEditState() } }

    private func changeMasks(_ edit: (inout [LocalMask]) -> Void) {
        var masks = self.masks
        edit(&masks)
        guard masks != self.masks else { return }
        show(localMasks: masks)
    }

    // MARK: - One out of several

    /// What `id` can be joined with. The union of an inverted mask with another is not a
    /// list of parts.
    func masksToMerge(with id: LocalMask.ID) -> [LocalMask] {
        guard let mask = mask(id), !mask.isInverted else { return [] }
        return masks.filter { $0.id != id && !$0.isInverted }
    }

    /// `id` takes in the regions of `others`, and keeps its own sliders.
    func mergeMasks(_ others: [LocalMask.ID], into id: LocalMask.ID) {
        let joined = masksToMerge(with: id).filter { others.contains($0.id) }
        guard !joined.isEmpty, let mask = mask(id) else { return }
        var state = activeEditState
        state.localMasks = masks.filter { item in !joined.contains { $0.id == item.id } }.map {
            var item = $0
            if item.id == id {
                // What takes away only does so from its own mask, so it goes first.
                item.parts = ([mask] + joined)
                    .sorted { $0.takesAway && !$1.takesAway }
                    .flatMap(\.parts).uniqued()
                item.name = nil
            }
            return item
        }
        let strokes = activeStrokes.map { stroke in
            var stroke = stroke
            if joined.contains(where: { $0.id == stroke.maskID }) { stroke.maskID = id }
            return stroke
        }
        replace(editState: state, strokes: strokes)
    }

    func hasStrokes(on mask: LocalMask.ID) -> Bool {
        activeStrokes.contains { $0.maskID == mask }
    }

    func removeStrokes(on mask: LocalMask.ID) {
        replace(editState: activeEditState, strokes: activeStrokes.filter { $0.maskID != mask })
    }
}

extension LocalMask {
    fileprivate var takesAway: Bool { parts.contains(where: \.removes) }
}

extension Array where Element: Hashable {
    fileprivate func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}

// MARK: - What a mask is called

extension MaskPart.Kind {
    var title: String {
        switch self {
        case .person: "Cả người"
        case .faceSkin: "Da mặt"
        case .bodySkin: "Da người"
        case .hair: "Tóc"
        case .brows: "Lông mày"
        case .eyes: "Mắt"
        case .lips: "Môi"
        case .teeth: "Răng"
        case .clothes: "Quần áo"
        case .background: "Nền"
        case .object: "Vật thể"
        case .brush: "Cọ vẽ"
        }
    }

    var systemImage: String {
        switch self {
        case .person: "person.fill"
        case .faceSkin: "face.smiling"
        case .bodySkin: "hand.raised"
        case .hair: "comb"
        case .brows, .eyes: "eye"
        case .lips, .teeth: "mouth"
        case .clothes: "tshirt"
        case .background: "photo"
        case .object: "cube"
        case .brush: "paintbrush"
        }
    }
}

extension MaskPart {
    func title(naming people: Bool) -> String {
        guard people, let person else { return kind.title }
        return kind == .person ? "Người \(person + 1)" : "\(kind.title) \(person + 1)"
    }
}

/// The list's headings.
enum MaskGroup: Hashable {
    case person(Int)
    case everyone
    case several
    case scene

    init(_ mask: LocalMask) {
        if let person = mask.onlyPerson {
            self = .person(person)
        } else if mask.parts.allSatisfy({ $0.kind.belongsToPerson && $0.person == nil }) {
            self = .everyone
        } else if mask.parts.contains(where: \.kind.belongsToPerson) {
            self = .several
        } else {
            self = .scene
        }
    }

    var title: String {
        switch self {
        case .person(let index): "Người \(index + 1)"
        case .everyone: "Mọi người"
        case .several: "Gộp nhiều vùng"
        case .scene: "Nền và cọ vẽ"
        }
    }

    private var order: Int {
        switch self {
        case .person(let index): index
        case .everyone: 10_000
        case .several: 10_001
        case .scene: 10_002
        }
    }

    static func groups(of masks: [LocalMask]) -> [(group: MaskGroup, masks: [LocalMask])] {
        Dictionary(grouping: masks, by: MaskGroup.init)
            .map { ($0.key, $0.value) }
            .sorted { $0.0.order < $1.0.order }
    }
}

extension LocalMask {
    var title: String {
        if let name { return name }
        let naming = onlyPerson == nil
        let words = parts.enumerated().map { index, part in
            (index == 0 ? "" : part.removes ? " − " : " + ") + part.title(naming: naming)
        }.joined()
        return isInverted ? "Ngoài \(words)" : words
    }

    /// The masks for these people's parts: one for all, or one for each.
    static func new(
        _ kinds: [MaskPart.Kind], of people: [PersonCard]?, separately: Bool
    ) -> [LocalMask] {
        let parts =
            people.map { people in
                people.flatMap { person in
                    kinds.filter(person.kinds.contains).map {
                        MaskPart($0, person: person.id, place: person.place)
                    }
                }
            } ?? kinds.map { MaskPart($0) }
        guard !parts.isEmpty else { return [] }
        return separately ? parts.map { LocalMask(parts: [$0]) } : [LocalMask(parts: parts)]
    }
}
