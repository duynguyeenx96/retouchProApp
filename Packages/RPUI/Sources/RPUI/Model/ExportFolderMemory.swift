#if os(macOS)
    import Foundation

    /// The export folder picked last time, kept across launches.
    ///
    /// A path is not enough: the app is sandboxed, and what lets it write to a
    /// picked folder is the grant that came with the `NSOpenPanel` URL, which
    /// ends with the process. A security-scoped bookmark carries that grant to
    /// the next launch (`com.apple.security.files.bookmarks.app-scope` in
    /// `App/RetouchPro-macOS.entitlements`), and it follows the folder when it
    /// is renamed or moved.
    @MainActor
    struct ExportFolderMemory {
        enum Recalled: Equatable {
            /// Nothing was ever picked.
            case nothing
            case folder(URL)
            /// Picked before and not there now: a drive that is not plugged in,
            /// a folder that was deleted. It stays remembered, so plugging the
            /// drive back in is all it takes.
            case missing(name: String)
        }

        static let bookmarkKey = "export.folderBookmark"
        static let nameKey = "export.folderName"

        var defaults: UserDefaults = .standard

        /// Folders whose grant this process already holds. Held until the app
        /// quits, which is what a URL straight from `NSOpenPanel` does too: the
        /// repeat-export check and "Hiện trong Finder" read the folder outside
        /// the export itself.
        private static var held: Set<URL> = []

        func remember(_ folder: URL) {
            guard
                let bookmark = try? folder.bookmarkData(
                    options: .withSecurityScope, includingResourceValuesForKeys: nil,
                    relativeTo: nil)
            else {
                // Better to ask again next time than to bring back the folder
                // before this one.
                defaults.removeObject(forKey: Self.bookmarkKey)
                defaults.removeObject(forKey: Self.nameKey)
                return
            }
            defaults.set(bookmark, forKey: Self.bookmarkKey)
            defaults.set(folder.lastPathComponent, forKey: Self.nameKey)
        }

        func recall() -> Recalled {
            guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else { return .nothing }
            let missing = Recalled.missing(name: defaults.string(forKey: Self.nameKey) ?? "")
            var isStale = false
            guard
                let folder = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &isStale)
            else { return missing }
            if !Self.held.contains(folder), folder.startAccessingSecurityScopedResource() {
                Self.held.insert(folder)
            }
            guard Self.isUsable(folder) else { return missing }
            if isStale { remember(folder) }
            return .folder(folder)
        }

        /// There, a folder, and not in the Trash: a bookmark follows a folder
        /// there as well.
        static func isUsable(_ folder: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
                && !folder.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
        }
    }

    extension EditorChrome {
        /// The user picked a folder in the dialog.
        func pickExportFolder(_ folder: URL, memory: ExportFolderMemory = ExportFolderMemory()) {
            export.destinationFolder = folder
            missingExportFolderName = nil
            memory.remember(folder)
        }

        /// Called each time the export dialog opens: brings back the last
        /// folder, and lets go of one that has gone away since.
        func recallExportFolder(memory: ExportFolderMemory = ExportFolderMemory()) {
            if let current = export.destinationFolder, ExportFolderMemory.isUsable(current) { return }
            switch memory.recall() {
            case .nothing:
                export.destinationFolder = nil
                missingExportFolderName = nil
            case .folder(let folder):
                export.destinationFolder = folder
                missingExportFolderName = nil
            case .missing(let name):
                export.destinationFolder = nil
                missingExportFolderName = name
            }
        }
    }
#endif
