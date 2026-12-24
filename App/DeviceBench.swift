import CoreGraphics
import Foundation
import RPCore
import RPEngine
import RPImport
import RPUI
import os

/// Times and memory of opening, dragging and exporting real photos, on the
/// machine the app runs on. Off unless `RP_DEVICE_BENCH` names a folder of photos
/// inside the app's Caches folder. A device cannot run the package tests, so this
/// drives the app's own objects at launch (see ``FaceSelfTest``).
///
/// ```
/// xcrun devicectl device process launch --console --device <udid> \
///   --environment-variables '{"RP_DEVICE_BENCH":"bench","RP_DISABLE_GROUPS":"raw,contour"}' \
///   com.duynguyen.RetouchPro
/// ```
///
/// `RP_DEVICE_BENCH_CLEAN` removes the photos and exports afterwards.
///
/// The answer is `<RP_DEVICE_BENCH_OUT or bench.json>` in that folder, written
/// again after every photo so a run that is killed still says how far it came.
enum DeviceBench {
    static func folder(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let name = environment["RP_DEVICE_BENCH"], !name.isEmpty else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(name, isDirectory: true)
    }

    struct Timing: Codable {
        var p50: Double
        var p95: Double
    }

    struct Photo: Codable {
        var file: String
        var error: String?
        var decodeMs = 0.0
        var preview: [Int] = []
        var fileSize: [Int] = []
        var openMs = 0.0
        var openAgainMs = 0.0
        var faces = 0
        var bodySkinCoverage: Double?
        var rawReadMs: Double?
        /// What "Tự động" finds of purple and green fringes, and how long it looks.
        var fringes: [Double] = []
        var fringeMs = 0.0
        /// As the project records it at import.
        var recordedSize: [Int] = []
        /// Whole redraw at preview size while one thing is dragged.
        var drag: [String: Timing] = [:]
        var openMB = 0
        var exports: [Export] = []
    }

    struct Export: Codable {
        var edits: String
        var size: [Int]
        var ms: Double
        var decodeMs: Double
        var uploadMs: Double
        var graphMs: Double
        var peakMB: Int
        var leastAvailableMB: Int
        var file: String
    }

    struct Answer: Codable {
        var system: String
        var memoryMB: Int
        var limitMB: Int
        var switchedOff: String
        var photos: [Photo] = []
        var thermalState = 0
        var finished = false
    }

    @MainActor
    static func run(folder: URL, live: LivePreviewController?) async {
        let environment = ProcessInfo.processInfo.environment
        guard let live, let metal = MetalContext.shared else {
            AppLog.write("device bench: no live preview")
            return
        }
        let out = folder.appendingPathComponent(environment["RP_DEVICE_BENCH_OUT"] ?? "bench.json")
        let exportFolder = out.deletingPathExtension()
        let wanted = environment["RP_DEVICE_BENCH_ONLY"]
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ProjectBundle.isImportableExtension($0.pathExtension) }
            .filter { wanted == nil || $0.lastPathComponent.contains(wanted!) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var answer = Answer(
            system: ProcessInfo.processInfo.operatingSystemVersionString,
            memoryMB: Int(ProcessInfo.processInfo.physicalMemory / 1_048_576),
            limitMB: Memory.used() + Memory.available(),
            switchedOff: environment["RP_DISABLE_GROUPS"] ?? "")
        AppLog.write("device bench: \(files.count) photo(s), switched off [\(answer.switchedOff)]")
        func save() {
            answer.thermalState = ProcessInfo.processInfo.thermalState.rawValue
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(answer).write(to: out, options: .atomic)
        }
        for (index, url) in files.enumerated() {
            answer.photos.append(Photo(file: url.lastPathComponent))
            save()
            do {
                try await measure(
                    url, live: live, metal: metal, exportFolder: exportFolder
                ) { photo in
                    answer.photos[index] = photo
                    save()
                }
            } catch {
                answer.photos[index].error = String(describing: error)
            }
            live.close()
            save()
        }
        answer.finished = true
        save()
        // Files in an app's folder can be put there from the Mac, but not taken away.
        if environment["RP_DEVICE_BENCH_CLEAN"] != nil {
            for url in files { try? FileManager.default.removeItem(at: url) }
            try? FileManager.default.removeItem(at: exportFolder)
        }
        AppLog.write("device bench: done")
    }

    @MainActor
    private static func measure(
        _ url: URL, live: LivePreviewController, metal: MetalContext, exportFolder: URL,
        report: (Photo) -> Void
    ) async throws {
        var photo = Photo(file: url.lastPathComponent)
        let longEdge = RenderQuality.preview.preferredLongEdge ?? 2048
        var start = ContinuousClock.now
        let image = try await Task.detached {
            try ImageDecoder.decode(contentsOf: url, maxPixelSize: longEdge)
        }.value
        photo.decodeMs = ms(since: start)
        photo.preview = [Int(image.pixelSize.width), Int(image.pixelSize.height)]
        if let size = ImageDecoder.pixelSize(ofImageAt: url) {
            photo.fileSize = [Int(size.width), Int(size.height)]
        }

        start = .now
        if let found = try? LensFringes.measure(
            image.cgImage, profile: LensProfileReader.profile(of: url), context: metal)
        {
            photo.fringes = [found.purple, found.green]
        }
        photo.fringeMs = ms(since: start)
        let capture = ImageIOMetadataExtractor().metadata(forFileAt: url)
        photo.recordedSize = [capture.pixelWidth ?? 0, capture.pixelHeight ?? 0]

        // Twice: the first photo of a launch also pays for loading the models.
        for pass in 0..<2 {
            live.close()
            start = .now
            await live.open(
                image, contentHash: "device-bench-\(url.lastPathComponent)-\(pass)",
                editState: EditState())
            if pass == 0 { photo.openMs = ms(since: start) } else { photo.openAgainMs = ms(since: start) }
        }
        photo.faces = live.detectedFaceCount
        photo.bodySkinCoverage = live.bodySkinCoverageFraction

        let isRAW =
            RPEngineFeatureFlags.rawDevelopment
            && ExportRenderer.isRawExtension(url.pathExtension) && !UnreadableDNG.contains(url)
        if isRAW {
            start = .now
            let developer = await RAWDeveloper.warmed(
                url: url, size: image.pixelSize, context: metal)
            photo.rawReadMs = ms(since: start)
            live.renderer.setRAW(developer)
        }

        for name in Edits.allCases {
            photo.drag[name.rawValue] = drag { step in
                var state = name.state(amount: 0.4 + 0.02 * Double(step))
                if isRAW { state = state.markingRAWCorrection(after: EditState(), replacing: true) }
                live.update(editState: state)
                _ = try? live.renderer.render(live.renderRequest)
            }
        }
        photo.openMB = Memory.used()

        let masks = live.exportMasks(forContentHash: live.openContentHash ?? "") ?? .none
        for name in [Edits.exposure, .everything] {
            var state = name.state(amount: 0.6)
            if isRAW { state = state.markingRAWCorrection(after: EditState(), replacing: true) }
            let job = ExportJob(
                sourceURL: url, editState: state, faces: live.faces,
                faceReferenceSize: live.sourceSize, masks: masks,
                originalFileName: "\(url.deletingPathExtension().lastPathComponent) \(name.rawValue).jpg",
                index: 1,
                settings: ExportSettings(), destinationDirectory: exportFolder)
            report(photo)
            // The photo stays open meanwhile, as it does when the user exports.
            let (result, peak, least) = try await Task.detached {
                let watch = Memory.Watch()
                defer { watch.stop() }
                let result = try MetalExportRunner(context: metal).run(job)
                watch.stop()
                return (result, watch.peak, watch.least)
            }.value
            photo.exports.append(
                Export(
                    edits: name.rawValue,
                    size: [Int(result.pixelSize.width), Int(result.pixelSize.height)],
                    ms: result.timings.total, decodeMs: result.timings.decode,
                    uploadMs: result.timings.upload, graphMs: result.timings.graph, peakMB: peak,
                    leastAvailableMB: least, file: result.url.lastPathComponent))
            report(photo)
        }
    }

    enum Edits: String, CaseIterable, Sendable {
        case nothing, exposure, lens, skin, bodySkin, face, head, contour, everything

        func state(amount: Double) -> EditState {
            var state = EditState()
            let value = amount * 100
            let isAll = self == .everything
            if self == .exposure || isAll {
                state.setSlider(
                    ColorSliders.Key.exposure, in: EditState.SectionKey.color, to: value / 3)
                state.setSlider(
                    ColorSliders.Key.wbTemperature, in: EditState.SectionKey.color, to: -value / 3)
            }
            if self == .lens || isAll {
                let section = EditState.SectionKey.lens
                state[section: section][LensSettings.Key.profile] = .bool(true)
                state.setSlider(LensSettings.Key.defringePurple, in: section, to: value)
            }
            if self == .skin || self == .bodySkin || isAll {
                SkinSliders(smooth: value, evenTone: 40, redness: 40).write(into: &state)
            }
            if self == .bodySkin || isAll { BodySkinSync(isOn: true).write(into: &state) }
            if self == .face || isAll { state.setSlider("slim", in: EditState.SectionKey.face, to: value) }
            if self == .head || isAll {
                HeadSliders(size: value, width: value, volume: value).write(into: &state)
            }
            if self == .contour || isAll {
                ContourSliders(cheek: value, nose: value, jaw: value).write(into: &state)
            }
            return state
        }
    }

    /// The first two redraws allocate textures and are left out.
    private static func drag(_ step: (Int) -> Void) -> Timing {
        var samples: [Double] = []
        for index in 0..<32 {
            let start = ContinuousClock.now
            autoreleasepool { step(index) }
            if index > 1 { samples.append(ms(since: start)) }
        }
        samples.sort()
        return Timing(p50: samples[samples.count / 2], p95: samples[samples.count * 95 / 100])
    }

    private static func ms(since start: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to: .now).components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    enum Memory {
        /// What the system charges the app with, in MB.
        static func used() -> Int {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return status == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
        }

        /// What is left before iOS kills the app, in MB. 0 on the Mac.
        static func available() -> Int {
            #if os(iOS)
                Int(os_proc_available_memory()) / 1_048_576
            #else
                0
            #endif
        }

        final class Watch: @unchecked Sendable {
            private let lock = NSLock()
            private var running = true
            private var highest = 0
            private var lowest = Int.max

            init() {
                Thread.detachNewThread { [self] in
                    while true {
                        let used = Memory.used()
                        let free = Memory.available()
                        lock.lock()
                        highest = max(highest, used)
                        lowest = min(lowest, free)
                        let goesOn = running
                        lock.unlock()
                        guard goesOn else { return }
                        usleep(5000)
                    }
                }
            }

            func stop() { lock.withLock { running = false } }
            var peak: Int { lock.withLock { highest } }
            var least: Int { lock.withLock { lowest } }
        }
    }
}
