import Foundation
import RPCore
import RPEngine

/// Importing Lightroom `.xmp` sidecars — Lightroom's own develop-settings
/// files, read here instead of written.
///
/// **A name the group already has is asked about** (2026-12-23, user request:
/// *"trùng thì phải cho các options như replace, cancel, keep 2"*), once for the
/// whole batch: ``PresetLibraryModel/startImport(_:)``.
///
/// **Straight into "Của tôi", at full strength, no intermediate step**
/// (2026-09-22, user request after an earlier version previewed it on the
/// open photo with its own intensity slider first: *"import thì mặc định vào
/// luôn list presets … chứ đéo phải chờ nhấn lưu hay gì nữa. import thì
/// preset được đưa vào list nhưng chưa áp vào ảnh, khi nào click vào preset
/// vừa import thì mới áp vào ảnh"*). The open photo is **never** touched by
/// import — applying a freshly-imported Look afterwards is exactly like
/// applying any other preset in the list: select the row
/// (``EditorModel/selectPresetForApply(_:)``), the "Cường độ" slider in the
/// panel's footer dials the strength, release commits. Import does not need
/// its own copy of that machinery.
///
/// **One file, several files, or a whole folder** (2026-09-22, user request:
/// *"cho phép import theo folder hoặc nhiều file preset 1 lúc"*): several
/// loose files each become their own preset in the default "Của tôi" bucket,
/// exactly like importing them one at a time would; a folder's sidecars are
/// grouped under the folder's own name instead (``Preset/collection``, read
/// back out by ``PresetLibraryModel/mineGroupedByCollection``), because *"nếu
/// import folder thì sẽ tạo 1 group"*.
///
/// Kept out of `EditorModel.swift` for the same reason `EditorModel+CopySettings`
/// is: one self-contained feature.
extension EditorModel {

    /// Several loose `.xmp` files picked at once. They land in the default "Của
    /// tôi" bucket.
    public func importXMPPresets(fromFiles urls: [URL], in library: PresetLibraryModel) {
        importBatch(urls, in: library, collection: nil)
    }

    /// Reads every file first, so that a name already in the list is asked about
    /// once for the whole batch and before anything is written.
    private func importBatch(_ urls: [URL], in library: PresetLibraryModel, collection: String?) {
        var batch = PresetLibraryModel.XMPImport(collection: collection)
        var skipped: [(name: String, reason: String)] = []
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
                .trimmingCharacters(in: .whitespaces)
            // A file picked on its own carries its own grant; one out of a picked
            // folder is covered by the folder's.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if url.pathExtension.lowercased() == "cube" {
                    let table = try ColorTable(cube: Data(contentsOf: url))
                    batch.items.append(
                        .init(name: name, color: EditSection(colorTable: table.id), table: table))
                    continue
                }
                let color = try LightroomXMPSettings.parse(contentsOf: url).colorSection()
                if color.isEmpty { throw LightroomXMPError.noDevelopSettings }
                batch.items.append(.init(name: name, color: color))
            } catch LightroomXMPError.noDevelopSettings {
                skipped.append((name, "không có chỉnh màu nào app đọc được"))
            } catch ColorTable.Failure.oneDimensional {
                skipped.append((name, "là LUT 1D, app chỉ đọc LUT 3D"))
            } catch ColorTable.Failure.notACube {
                skipped.append((name, "không phải file .cube hợp lệ"))
            } catch LightroomXMPError.invalidXML {
                skipped.append((name, "không phải file .xmp hợp lệ"))
            } catch {
                // A permission failure must not read as "the file is bad"
                // (2026-09-22: a sandbox bug hid behind exactly that once).
                skipped.append((name, "không đọc được: \(error.localizedDescription)"))
            }
        }
        // Silent when all came in: the list already shows it (2026-09-22, user
        // request: *"tao không cần thông báo này!"*).
        if skipped.count == 1 {
            batch.skippedMessage = "Bỏ qua “\(skipped[0].name)”: \(skipped[0].reason)."
        } else if !skipped.isEmpty {
            batch.skippedMessage =
                "Bỏ qua \(skipped.count)/\(urls.count) file app không đọc được: "
                + skipped.map(\.name).joined(separator: ", ") + "."
        }
        library.startImport(batch)
    }

    /// A folder of `.xmp` sidecars, imported together under the folder's own
    /// name (``Preset/collection``) — only its direct children, not
    /// subfolders, matching how a folder of exported Lightroom presets is
    /// normally laid out flat.
    public func importXMPPresets(fromFolder url: URL, in library: PresetLibraryModel) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            library.say(
                "Không đọc được thư mục \"\(url.lastPathComponent)\": \(error.localizedDescription)")
            return
        }
        let xmpFiles =
            children
            .filter { ["xmp", "cube"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !xmpFiles.isEmpty else {
            library.say("Không có file .xmp hay .cube nào trong \"\(url.lastPathComponent)\".")
            return
        }
        importBatch(xmpFiles, in: library, collection: url.lastPathComponent)
    }
}
