#if os(macOS)
    import AppKit
    import Foundation
    import SwiftUI
    import Testing

    @testable import RPUI

    @MainActor
    @Suite("Export folder across launches", .serialized)
    struct ExportFolderMemoryTests {
        /// A folder and a defaults suite of its own; a new `EditorChrome` on
        /// the same suite is the next launch.
        @MainActor
        struct Place {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("rp-folder-\(UUID().uuidString)", isDirectory: true)
            let suite = "rp-folder-\(UUID().uuidString)"
            let memory: ExportFolderMemory
            var folder: URL { root.appendingPathComponent("Tet", isDirectory: true) }

            init() throws {
                memory = ExportFolderMemory(defaults: try #require(UserDefaults(suiteName: suite)))
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
            }

            func nextLaunch() -> EditorChrome {
                let chrome = EditorChrome()
                chrome.recallExportFolder(memory: memory)
                return chrome
            }

            func cleanUp() {
                try? FileManager.default.removeItem(at: root)
                memory.defaults.removePersistentDomain(forName: suite)
            }
        }

        private func path(_ url: URL?) -> String? { url?.resolvingSymlinksInPath().path }

        @Test("The picked folder is there on the next launch, and can be written to")
        func comesBack() throws {
            let place = try Place()
            defer { place.cleanUp() }
            #expect(place.nextLaunch().export.destinationFolder == nil)

            EditorChrome().pickExportFolder(place.folder, memory: place.memory)
            let chrome = place.nextLaunch()
            #expect(path(chrome.export.destinationFolder) == path(place.folder))
            #expect(chrome.missingExportFolderName == nil)
            let target = ExportDestination.resolve(chrome.export)
            try Data([0]).write(to: target.appendingPathComponent("a.jpg"))
        }

        @Test("A renamed folder is followed")
        func followsARename() throws {
            let place = try Place()
            defer { place.cleanUp() }
            EditorChrome().pickExportFolder(place.folder, memory: place.memory)
            let renamed = place.root.appendingPathComponent("Tet 2027", isDirectory: true)
            try FileManager.default.moveItem(at: place.folder, to: renamed)
            #expect(path(place.nextLaunch().export.destinationFolder) == path(renamed))
        }

        @Test("A folder that is gone is named, and comes back when it does")
        func goneAndBack() throws {
            let place = try Place()
            defer { place.cleanUp() }
            let chrome = EditorChrome()
            chrome.pickExportFolder(place.folder, memory: place.memory)
            try FileManager.default.removeItem(at: place.folder)

            // The same session, the dialog opened again.
            chrome.recallExportFolder(memory: place.memory)
            #expect(chrome.export.destinationFolder == nil)
            #expect(chrome.missingExportFolderName == "Tet")
            #expect(ExportDestination.resolve(chrome.export) == ExportDestination.defaultDirectory())
            #expect(place.nextLaunch().missingExportFolderName == "Tet")

            try FileManager.default.createDirectory(
                at: place.folder, withIntermediateDirectories: true)
            chrome.recallExportFolder(memory: place.memory)
            #expect(path(chrome.export.destinationFolder) == path(place.folder))
            #expect(chrome.missingExportFolderName == nil)
        }

        @Test("A folder in the Trash is not one to export to")
        func trashIsMissing() throws {
            let place = try Place()
            defer { place.cleanUp() }
            let trashed = place.root.appendingPathComponent(".Trash/Tet", isDirectory: true)
            try FileManager.default.createDirectory(
                at: trashed, withIntermediateDirectories: true)
            #expect(!ExportFolderMemory.isUsable(trashed))
            #expect(ExportFolderMemory.isUsable(place.folder))
        }

        @Test("The dialog grows by the missing-folder line, so the words are not cut")
        func dialogShowsTheLine() throws {
            func height(_ name: String?) -> CGFloat {
                let chrome = EditorChrome()
                chrome.missingExportFolderName = name
                let view = NSHostingView(
                    rootView: MacExportDialog(
                        chrome: chrome, selectedCount: 1, projectCount: 3,
                        exporter: ExportController(runner: nil), export: {}, dismiss: {}))
                return view.fittingSize.height
            }
            #expect(height("Tet") > height(nil) + 20)
        }
    }
#endif
