import Foundation
import Observation
import RPCore

/// Which picker the preset library is showing (docs/PLAN.md §Phase 3).
///
/// Two kinds, **one** screen, one storage layer, one favourites file — the plan
/// says the Looks picker *"dùng chung đúng cơ chế (a), chỉ khác tab hiển thị …
/// và giới hạn `sections` còn mỗi `color`"*, so the only thing that differs here
/// is ``sectionNames``.
public enum PresetLibraryKind: String, CaseIterable, Hashable, Sendable, Identifiable {
    /// "Mẫu" — whole looks: skin, eyes/teeth and colour together.
    case templates
    /// "Looks" — the colour-only swatches of design screen 3d.
    case looks

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .templates: "Mẫu"
        case .looks: "Looks"
        }
    }

    /// The `Preset` sections this kind reads and writes.
    ///
    /// `.templates` takes everything a preset may carry — i.e. every section
    /// except the per-image data `Preset` already drops. `.looks` is exactly
    /// `[color]`, which is what `Preset.init(from:limitedTo:)` gets when the
    /// user saves one and what ``EditState/applying(_:replacingSections:)``
    /// replaces when they apply one, so a Look can never disturb skin work.
    public var sectionNames: Set<String> {
        switch self {
        case .templates: Set(EditState.SectionKey.all)
        case .looks: [EditState.SectionKey.color]
        }
    }

    var builtInKind: BuiltInPresets.Kind {
        switch self {
        case .templates: .template
        case .looks: .look
        }
    }

    /// The `Preset.group` string presets of this kind carry, so a saved preset
    /// still knows which picker it belongs in after a round trip through disk.
    public var groupName: String { builtInKind.groupName }
}

extension Preset {
    /// Which picker this preset belongs to, inferred from its own ``group`` —
    /// no longer a UI tab a user switches (2026-09-22, ``PresetLibraryView``
    /// dropped the "Mẫu"/"Looks" pills into one flat list), but the group tag
    /// is still what decides which sections applying it is allowed to touch —
    /// see ``EditorModel/selectPresetForApply(_:)``. "Gốc" carries **no**
    /// `color` key at all (`sections: {}`), and still has to reset colour back
    /// to neutral when applied; that only works because its scope is `[color]`
    /// regardless of what it does or does not carry, exactly as it worked when
    /// a picker's own tab supplied that scope.
    public var inferredKind: PresetLibraryKind {
        group == PresetLibraryKind.looks.groupName ? .looks : .templates
    }
}

/// The three tabs of both pickers.
///
/// **"Nổi bật", not the mockup's "Cho bạn"** — decided 2026-09-11 (see
/// `docs/design/SPEC.md` §Turn 3 "Tab rename" and `BuiltInPresets`): the list is
/// static and identical for everyone, and a "for you" label would promise
/// personalisation that is a later feature (Phase 6.6, "Tự động v2"). Nothing in
/// this file computes a recommendation, by design.
public enum PresetLibraryTab: String, CaseIterable, Hashable, Sendable, Identifiable {
    case featured
    case mine
    case favorites

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .featured: "Nổi bật"
        case .mine: "Của tôi"
        case .favorites: "Yêu thích"
        }
    }
}

/// The preset library's own state: what is in the two stores, what is starred,
/// and which tab is up.
///
/// It owns **reading and writing presets**; applying one to a photo is
/// `EditorModel`'s job (it owns the project and the `EditState`). Splitting it
/// that way keeps this type testable with nothing but a temporary directory.
@MainActor
@Observable
public final class PresetLibraryModel {
    /// The user's cross-project presets ("Của tôi"). `nil` only if Application
    /// Support could not be resolved, in which case the tab says so instead of
    /// silently showing an empty list.
    public let store: PresetLibraryStore?

    public var kind: PresetLibraryKind
    public var tab: PresetLibraryTab = .featured
    public private(set) var mine: [Preset] = []
    public private(set) var favorites: Set<PresetID> = []
    /// Built-in presets taken off the list.
    public private(set) var hidden: Set<PresetID> = []
    public private(set) var lastErrorMessage: String?

    /// What the panel says at its foot for a few seconds. A new value restarts
    /// the clock even when the words are the same.
    public struct Notice: Equatable, Sendable {
        let id = UUID()
        public let text: String
    }
    public private(set) var notice: Notice?

    public func say(_ text: String) { notice = Notice(text: text) }

    // What the list on screen shows. Here so that a trip to the library tab
    // finds it as it was.

    /// Group titles the user has collapsed. Expanded is the default for a title
    /// never seen before.
    var collapsedGroups: Set<String> = []
    /// "Lưu preset" is asking for a name.
    var isNaming = false
    var newName = ""

    func beginNaming() {
        newName = defaultPresetName()
        isNaming = true
    }

    public init(kind: PresetLibraryKind = .templates, store: PresetLibraryStore? = nil) {
        self.kind = kind
        if let store {
            self.store = store
        } else {
            self.store = try? PresetLibraryStore.default()
        }
        if let store = self.store { ColorTables.register(store.colorTablesURL) }
    }

    // MARK: - Contents

    /// The built-in presets of the current kind — read-only, shipped in the app
    /// bundle.
    public var featured: [Preset] { BuiltInPresets.all(of: kind.builtInKind) }

    /// Every built-in preset, both kinds together — read-only, shipped in the
    /// app bundle. The "Hệ thống" group in ``PresetLibraryView``, which shows
    /// one unified list rather than switching between the two kinds
    /// (2026-09-22); `Preset.inferredKind` is what still scopes what applying
    /// one of these is allowed to touch.
    public var allFeatured: [Preset] { BuiltInPresets.all }

    /// The ones "Hệ thống" lists.
    public var shownFeatured: [Preset] { allFeatured.filter { !hidden.contains($0.id) } }

    /// The user's presets of the current kind.
    ///
    /// A preset with **no** group is shown under "Mẫu": that is what a preset
    /// saved by an earlier build (or copied out of a project's `presets/`
    /// folder) looks like, and hiding it would make it unreachable.
    public var mineForKind: [Preset] {
        mine.filter { preset in
            if let group = preset.group { return group == kind.groupName }
            return kind == .templates
        }
    }

    /// One named group of "Của tôi" — either the default bucket (every preset
    /// with no ``Preset/collection``) or one folder's worth of `.xmp`
    /// sidecars imported together. See ``mineGroupedByCollection``.
    public struct PresetGroup: Identifiable, Sendable {
        public var id: String { title }
        public let title: String
        public let presets: [Preset]
    }

    /// ``mine`` split by ``Preset/collection`` (2026-09-22, user request) —
    /// the default "Của tôi" bucket first (if it has anything in it), then one
    /// group per folder a batch of `.xmp` sidecars was imported from
    /// together, named after that folder, in the order each first appears in
    /// `mine` (itself newest-first). ``PresetLibraryView`` renders each as
    /// its own collapsible section.
    public var mineGroupedByCollection: [PresetGroup] {
        var order: [String] = []
        var buckets: [String: [Preset]] = [:]
        for preset in mine {
            let key = preset.collection ?? "Của tôi"
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]!.append(preset)
        }
        if let index = order.firstIndex(of: "Của tôi"), index != 0 {
            order.remove(at: index)
            order.insert("Của tôi", at: 0)
        }
        return order.map { PresetGroup(title: $0, presets: buckets[$0] ?? []) }
    }

    /// Starred presets of the current kind, built-in ones included — a favourite
    /// is only an id, so both stores contribute.
    public var favoritePresets: [Preset] {
        (featured + mineForKind).filter { favorites.contains($0.id) }
    }

    /// What the visible tab should list.
    public var visiblePresets: [Preset] {
        switch tab {
        case .featured: featured
        case .mine: mineForKind
        case .favorites: favoritePresets
        }
    }

    /// Why the visible tab is empty, or `nil` when it is not empty.
    public var emptyMessage: String? {
        guard visiblePresets.isEmpty else { return nil }
        switch tab {
        case .featured:
            return
                "Không đọc được preset dựng sẵn trong bản dựng này."
        case .mine:
            return store == nil
                ? "Không mở được thư mục preset của máy này."
                : "Chưa có preset nào. Dùng \"Lưu preset\" để lưu thiết lập đang chỉnh."
        case .favorites:
            return "Chưa đánh dấu preset nào."
        }
    }

    public func isBuiltIn(_ preset: Preset) -> Bool { BuiltInPresets.isBuiltIn(preset.id) }

    public func isFavorite(_ preset: Preset) -> Bool { favorites.contains(preset.id) }

    // MARK: - Reading

    public func reload() async {
        guard let store else {
            mine = []
            favorites = []
            hidden = []
            return
        }
        do {
            mine = try await Task.detached { try store.listPresets() }.value
        } catch {
            mine = []
            lastErrorMessage = "Không đọc được preset của bạn: \(error)"
        }
        (favorites, hidden) = await Task.detached { (store.loadFavorites(), store.loadHidden()) }.value
    }

    // MARK: - Writing

    /// Stars / unstars a preset. Built-in presets can be starred too — that is
    /// the point of keeping favourites outside the preset document.
    public func toggleFavorite(_ preset: Preset) {
        guard let store else { return }
        let shouldBeFavorite = !favorites.contains(preset.id)
        do {
            favorites = try store.setFavorite(shouldBeFavorite, for: preset.id)
        } catch {
            lastErrorMessage = "Không lưu được \"Yêu thích\": \(error)"
        }
    }

    /// Saves the look currently on screen as a preset of the visible kind.
    ///
    /// `Preset.init(from:limitedTo:)` does the section filtering, which is what
    /// makes a preset saved from the Looks picker colour-only. Per-image data is
    /// dropped by that initialiser, not here.
    @discardableResult
    public func savePreset(named name: String, from editState: EditState) -> Preset? {
        guard let store else {
            lastErrorMessage = "Không mở được thư mục preset của máy này."
            return nil
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = Preset(
            name: trimmed.isEmpty ? defaultPresetName() : trimmed,
            group: kind.groupName,
            from: editState.flattenedForPreset,
            limitedTo: kind.sectionNames
        )
        do {
            if let id = preset.sections[EditState.SectionKey.color]?.colorTableID {
                try ColorTables.copy(id, to: store.colorTablesURL)
            }
            try store.savePreset(preset)
            mine.insert(preset, at: 0)
            tab = .mine
            return preset
        } catch {
            lastErrorMessage = "Không lưu được preset: \(error)"
            return nil
        }
    }

    /// Lightroom files read and waiting to be written.
    public struct XMPImport: Sendable {
        public struct Item: Sendable {
            let name: String
            let color: EditSection
            var table: ColorTable?
        }
        public internal(set) var items: [Item] = []
        /// The folder they came from, their heading in
        /// ``mineGroupedByCollection``; `nil` for loose files.
        let collection: String?
        /// Said once the import is done.
        var skippedMessage: String?
    }

    /// What to do with a file whose name the group already has.
    public enum ClashChoice: Sendable {
        /// The preset keeps its id and star and takes the file's settings.
        case replace
        /// The new one gets a number after its name.
        case keepBoth
    }

    /// An import that waits for the user's choice, because of names the group
    /// already has.
    public private(set) var pendingImport: XMPImport?

    public func clashes(of batch: XMPImport) -> [String] {
        let taken = Set(namesakes(in: batch.collection).map(\.name))
        return batch.items.map(\.name).filter(taken.contains)
    }

    private func namesakes(in collection: String?) -> [Preset] {
        mine.filter { $0.collection == collection }
    }

    /// Writes the batch at once when no name is taken; asks first otherwise.
    public func startImport(_ batch: XMPImport) {
        if clashes(of: batch).isEmpty {
            write(batch, .keepBoth)
        } else {
            pendingImport = batch
        }
    }

    /// The user's answer; `nil` leaves everything as it was.
    public func finishImport(_ choice: ClashChoice?) {
        guard let batch = pendingImport else { return }
        pendingImport = nil
        if let choice { write(batch, choice) }
    }

    private func write(_ batch: XMPImport, _ choice: ClashChoice) {
        guard let store else {
            lastErrorMessage = "Không mở được thư mục preset của máy này."
            return
        }
        // Only what was there before: two files of one batch never replace each other.
        var replaceable = choice == .replace ? namesakes(in: batch.collection) : []
        let before = mine
        defer { removeUnusedTables(of: before) }
        do {
            for item in batch.items {
                if let table = item.table { try ColorTables.save(table, in: store.colorTablesURL) }
                let sections = [EditState.SectionKey.color: item.color]
                if let index = replaceable.firstIndex(where: { $0.name == item.name }) {
                    var preset = replaceable.remove(at: index)
                    preset.group = PresetLibraryKind.looks.groupName
                    preset.sections = sections
                    try store.savePreset(preset)
                    if let index = mine.firstIndex(where: { $0.id == preset.id }) {
                        mine[index] = preset
                    }
                } else {
                    let taken = Set(namesakes(in: batch.collection).map(\.name))
                    var name = item.name
                    var number = 2
                    while taken.contains(name) {
                        name = "\(item.name) \(number)"
                        number += 1
                    }
                    let preset = Preset(
                        name: name, group: PresetLibraryKind.looks.groupName,
                        collection: batch.collection, sections: sections)
                    try store.savePreset(preset)
                    mine.insert(preset, at: 0)
                }
            }
            if let message = batch.skippedMessage { say(message) }
        } catch {
            lastErrorMessage = "Không lưu được preset: \(error)"
        }
    }

    /// Deletes one of the user's presets. Built-in presets are not deletable —
    /// there is no file of theirs to delete.
    public func delete(_ preset: Preset) {
        guard let store, !isBuiltIn(preset) else { return }
        do {
            try store.deletePreset(id: preset.id)
            mine.removeAll { $0.id == preset.id }
            favorites.remove(preset.id)
            removeUnusedTables(of: [preset])
        } catch {
            lastErrorMessage = "Không xoá được preset: \(error)"
        }
    }

    /// Takes presets off the list: the user's own are deleted, built-in ones
    /// hidden.
    public func remove(_ presets: [Preset]) {
        presets.forEach(delete)
        let builtIn = presets.filter(isBuiltIn).map(\.id)
        if !builtIn.isEmpty { setHidden(hidden.union(builtIn)) }
    }

    public func showHiddenFeatured() { setHidden([]) }

    private func setHidden(_ ids: Set<PresetID>) {
        guard let store else { return }
        do {
            try store.saveHidden(ids)
            hidden = ids
        } catch {
            lastErrorMessage = "Không lưu được danh sách preset: \(error)"
        }
    }

    /// Projects have their own copy (`EditorModel.beginPresetBlend`).
    private func removeUnusedTables(of presets: [Preset]) {
        guard let store else { return }
        func tables(_ presets: [Preset]) -> Set<String> {
            Set(presets.compactMap { $0.sections[EditState.SectionKey.color]?.colorTableID })
        }
        for id in tables(presets).subtracting(tables(mine)) {
            ColorTables.remove(id, from: store.colorTablesURL)
        }
    }

    public func dismissMessages() {
        notice = nil
        lastErrorMessage = nil
    }

    /// "Mẫu 3" / "Looks 2" — the next free number for this kind, so saving
    /// twice in a row does not produce two presets with the same name.
    public func defaultPresetName() -> String {
        let existing = Set(mineForKind.map(\.name))
        var index = mineForKind.count + 1
        while existing.contains("\(kind.title) \(index)") { index += 1 }
        return "\(kind.title) \(index)"
    }
}
