import Foundation

/// Where finished exports go besides the app's own folder (docs/ADR-0067).
public protocol PhotoSaving: Sendable {
    /// Asked once before a batch: better to refuse then than after rendering it.
    func prepare() async throws
    /// Puts `file` into the photo library as its newest photo. A file that is there already
    /// is left alone.
    func save(_ file: URL) async throws
}

public enum PhotosSaveError: Error, CustomStringConvertible, Equatable {
    case notAllowed
    case failed(String)

    public var description: String {
        switch self {
        case .notAllowed:
            "Chưa có quyền lưu vào Photos. Mở Cài đặt, chọn Retouch Pro, bật quyền Ảnh rồi xuất lại nhé."
        case .failed(let reason): "Không lưu được vào Photos: \(reason)"
        }
    }
}

/// Which exported files are in the library, and as what.
struct SavedPhotosLog {
    static let key = "export.savedPhotos"
    static let mostKept = 3000

    var defaults: UserDefaults = .standard

    /// The app's folder moves when the app is installed again, and a file written over
    /// another keeps its name: so a file is its name, size and time.
    static func name(of file: URL) -> String? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: file.path),
            let size = values[.size] as? Int, let date = values[.modificationDate] as? Date
        else { return nil }
        return "\(file.lastPathComponent)|\(size)|\(Int(date.timeIntervalSince1970 * 1000))"
    }

    func identifier(of file: URL) -> String? {
        guard let name = Self.name(of: file) else { return nil }
        return entries.last { $0.first == name }?.last
    }

    func add(_ identifier: String, for file: URL) {
        guard let name = Self.name(of: file) else { return }
        let kept = entries.filter { $0.first != name } + [[name, identifier]]
        defaults.set(Array(kept.suffix(Self.mostKept)), forKey: Self.key)
    }

    private var entries: [[String]] { defaults.array(forKey: Self.key) as? [[String]] ?? [] }
}

#if os(iOS)
    import Photos

    public struct PhotosSaver: PhotoSaving {
        public init() {}

        public func prepare() async throws {
            // Enough to add. What importing from Photos was allowed covers it too.
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { throw PhotosSaveError.notAllowed }
        }

        public func save(_ file: URL) async throws {
            let log = SavedPhotosLog()
            if let known = log.identifier(of: file), Self.isThere(known) { return }
            let identifier = Identifier()
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = file.lastPathComponent
                    request.addResource(with: .photo, fileURL: file, options: options)
                    // The library is in this order.
                    request.creationDate = Date()
                    identifier.value = request.placeholderForCreatedAsset?.localIdentifier
                }
            } catch {
                throw PhotosSaveError.failed(error.localizedDescription)
            }
            if let made = identifier.value { log.add(made, for: file) }
        }

        /// Only asked of files that were saved before. Somebody may have deleted the photo
        /// since; without the right to look, it is taken to be there, or exporting a whole
        /// project again would double all of it.
        private static func isThere(_ identifier: String) -> Bool {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else { return true }
            return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).count > 0
        }

        /// Written inside the change and read after it.
        private final class Identifier: @unchecked Sendable { var value: String? }
    }
#endif
