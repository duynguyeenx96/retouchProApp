import CoreGraphics
import Foundation
import Testing

import RPCore
import RPEngine
@testable import RPUI

/// docs/PLAN.md Phase 3 — `BatchQueue` and the controller path that feeds it.
///
/// Everything runs against fakes: a runner that records jobs and writes a
/// three-byte file, a thermal source that plays back a scripted sequence, and a
/// face source that reports what it was asked for. No Metal, no 24 MP decode —
/// what is pinned is the policy (order, isolation, cancel, heat, counts) and
/// the shot → job mapping, not the renderer's pixels (that is
/// `RPEngineTests/ExportRendererTests`).
@MainActor
@Suite("Phase 3 batch export")
struct BatchQueueTests {

    // MARK: - Fakes

    struct FakeFailure: Error, CustomStringConvertible {
        var description: String { "fake failure" }
    }

    /// Records jobs in the order they ran; fails any file named in `failing`.
    final class RecordingRunner: ExportRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [ExportJob] = []
        private var failingStorage: Set<String> = []
        private var inFlight = 0
        private var maxInFlightStorage = 0

        var failing: Set<String> {
            get { lock.withLock { failingStorage } }
            set { lock.withLock { failingStorage = newValue } }
        }
        var jobs: [ExportJob] { lock.withLock { storage } }
        var maxInFlight: Int { lock.withLock { maxInFlightStorage } }

        func run(_ job: ExportJob) throws -> ExportResult {
            let shouldFail = lock.withLock { () -> Bool in
                storage.append(job)
                inFlight += 1
                maxInFlightStorage = max(maxInFlightStorage, inFlight)
                return failingStorage.contains(job.originalFileName)
            }
            defer { lock.withLock { inFlight -= 1 } }
            // Long enough that an overlapping second render would be seen.
            Thread.sleep(forTimeInterval: 0.005)
            if shouldFail { throw FakeFailure() }
            try FileManager.default.createDirectory(
                at: job.destinationDirectory, withIntermediateDirectories: true)
            let name = ExportNaming.fileName(
                template: job.settings.namingTemplate,
                originalFileName: job.originalFileName, index: job.index,
                format: job.settings.format)
            let url =
                job.replacing
                ?? ExportNaming.uniqueURL(in: job.destinationDirectory, fileName: name)
            try Data([0xFF, 0xD8, 0xFF]).write(to: url)
            var timings = ExportTimings()
            timings.total = 10
            return ExportResult(
                url: url, pixelSize: CGSize(width: 40, height: 40),
                renderedSize: CGSize(width: 40, height: 40), byteCount: 3,
                format: job.settings.format, writtenBitsPerComponent: 8, profileName: "sRGB",
                stages: [.decode, .upload, .graph, .encode, .write], nodes: [],
                timings: timings, notes: [])
        }
    }

    /// Plays back `levels` one read at a time, then stays on the last one.
    final class ScriptedThermal: ThermalStateProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var levels: [ThermalLevel]
        private var readsStorage = 0

        init(_ levels: [ThermalLevel]) { self.levels = levels }

        var reads: Int { lock.withLock { readsStorage } }

        var thermalLevel: ThermalLevel {
            lock.withLock {
                readsStorage += 1
                return levels.count > 1 ? levels.removeFirst() : levels[0]
            }
        }
    }

    /// Answers with one fake face on a fixed preview size and records which
    /// shots it was asked about.
    final class RecordingFaceSource: ExportFaceSource, @unchecked Sendable {
        private let lock = NSLock()
        private var askedStorage: [String] = []
        var asked: [String] { lock.withLock { askedStorage } }

        func faces(for shot: Shot, preview: ExportPreview) async throws -> ExportFaces {
            lock.withLock { askedStorage.append(shot.originalFileName) }
            return ExportFaces(faces: [], referenceSize: CGSize(width: 2048, height: 1365))
        }
    }

    static func folder() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rpui-batch-\(UUID().uuidString)", isDirectory: true)
    }

    static func items(_ names: [String], folder: URL) -> [BatchExportItem] {
        names.map { name in
            BatchExportItem(shotID: ShotID(name)!, fileName: name) { index in
                ExportJob(
                    sourceURL: URL(fileURLWithPath: "/nonexistent/\(name)"),
                    originalFileName: name, index: index, destinationDirectory: folder)
            }
        }
    }

    // MARK: - The queue

    @Test("Photos run in the given order, one at a time, numbered 1…N")
    func orderAndIndex() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        let queue = BatchQueue(runner: runner, thermal: ScriptedThermal([.nominal]))

        let summary = await queue.run(
            Self.items(["c.png", "a.png", "b.png"], folder: folder), folder: folder)

        #expect(runner.jobs.map(\.originalFileName) == ["c.png", "a.png", "b.png"])
        #expect(runner.jobs.map(\.index) == [1, 2, 3])
        // The GPU memory bound: never two renders in flight.
        #expect(runner.maxInFlight == 1)
        #expect(summary.succeededCount == 3)
        #expect(summary.failures.isEmpty)
        #expect(!summary.wasCancelled)
        #expect(summary.exported.map(\.fileName) == ["c_retouch.jpg", "a_retouch.jpg", "b_retouch.jpg"])
        #expect(summary.headline == "Đã xuất 3/3 ảnh")
        #expect(!queue.isRunning)
    }

    @Test("The next photo is prepared while this one renders, never more, or only in its turn")
    func preparesAhead() async throws {
        final class Events: ExportRunning, @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String] = []
            var all: [String] { lock.withLock { storage } }
            func add(_ event: String) { lock.withLock { storage.append(event) } }
            func run(_ job: ExportJob) throws -> ExportResult {
                add("render \(job.index)")
                Thread.sleep(forTimeInterval: 0.1)
                add("done \(job.index)")
                throw FakeFailure()
            }
        }
        let folder = Self.folder()
        for ahead in [true, false] {
            let events = Events()
            let items = ["a.png", "b.png", "c.png", "d.png"].map { name in
                BatchExportItem(shotID: ShotID(name)!, fileName: name) { index in
                    events.add("prepare \(index)")
                    if index == 3 { throw FakeFailure() }
                    return ExportJob(
                        sourceURL: folder, originalFileName: name, index: index,
                        destinationDirectory: folder)
                }
            }
            let summary = await BatchQueue(
                runner: events, thermal: ScriptedThermal([.nominal]), preparesAhead: ahead
            ).run(items, folder: folder)
            #expect(summary.failures.map(\.fileName) == ["a.png", "b.png", "c.png", "d.png"])
            func position(_ event: String) throws -> Int {
                #expect(events.all.filter { $0 == event }.count == 1)
                return try #require(events.all.firstIndex(of: event))
            }
            #expect(try position("prepare 2") > position("prepare 1"))
            #expect(try (position("prepare 2") < position("done 1")) == ahead)
            #expect(try position("prepare 3") > position("done 1"))
            #expect(try (position("prepare 3") < position("done 2")) == ahead)
            #expect(events.all.last == "done 4")
        }
    }

    @Test("A photo that fails is recorded by name and the rest still export")
    func failureIsolation() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        runner.failing = ["b.png"]
        var items = Self.items(["a.png", "b.png", "c.png", "d.png"], folder: folder)
        // A failure while *preparing* the job (edit state unreadable, preview
        // will not decode) is isolated the same way as a render failure.
        items[3] = BatchExportItem(shotID: ShotID("d")!, fileName: "d.png") { _ in
            throw FakeFailure()
        }
        let queue = BatchQueue(runner: runner, thermal: ScriptedThermal([.nominal]))

        let summary = await queue.run(items, folder: folder)

        #expect(summary.succeededCount == 2)
        #expect(summary.exported.map(\.fileName) == ["a_retouch.jpg", "c_retouch.jpg"])
        #expect(
            summary.failures == [
                BatchExportFailure(fileName: "b.png", reason: "fake failure"),
                BatchExportFailure(fileName: "d.png", reason: "fake failure"),
            ])
        #expect(summary.headline == "Đã xuất 2/4 ảnh · 2 lỗi")
        #expect(summary.folder == folder)
    }

    @Test("Progress counts go 0…N and name the photo being worked on")
    func progressCounts() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = BatchQueue(runner: RecordingRunner(), thermal: ScriptedThermal([.nominal]))
        var updates: [ExportProgress] = []

        _ = await queue.run(Self.items(["a.png", "b.png"], folder: folder), folder: folder) {
            updates.append($0)
        }

        #expect(
            updates == [
                ExportProgress(currentFileName: "a.png", completed: 0, total: 2),
                ExportProgress(currentFileName: "a.png", completed: 1, total: 2),
                ExportProgress(currentFileName: "b.png", completed: 1, total: 2),
                ExportProgress(currentFileName: "b.png", completed: 2, total: 2),
            ])
        #expect(updates.allSatisfy { !$0.isThermalPaused })
    }

    @Test("The time left comes from the photos just written, and goes with the last one")
    func timeLeft() async throws {
        var estimate = ExportTimeLeft()
        for _ in 0..<2 { estimate.add(seconds: 2) }
        #expect(estimate.seconds(photos: 10) == nil)
        estimate.add(seconds: 5)
        #expect(estimate.seconds(photos: 10) == 30)
        #expect(estimate.seconds(photos: 0) == nil)
        // The slow start is forgotten.
        for _ in 0..<ExportTimeLeft.window { estimate.add(seconds: 1) }
        #expect(estimate.seconds(photos: 10) == 10)

        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The second photo fails and must not count as a fast one.
        let runner = RecordingRunner()
        runner.failing = ["b.png"]
        var updates: [ExportProgress] = []
        _ = await BatchQueue(runner: runner, thermal: ScriptedThermal([.nominal])).run(
            Self.items(["a.png", "b.png", "c.png", "d.png", "e.png"], folder: folder),
            folder: folder
        ) { updates.append($0) }
        #expect(updates.filter { $0.completed < 4 }.allSatisfy { $0.secondsLeft == nil })
        let last = updates.filter { $0.completed == 4 }
        #expect(last.count == 2)
        // One render sleeps 5 ms.
        #expect(last.allSatisfy { ($0.secondsLeft ?? 0) >= 0.005 })
        #expect(updates.last?.completed == 5 && updates.last?.secondsLeft == nil)
    }

    @Test("The time left in words")
    func timeLeftText() {
        func text(_ seconds: Double?) -> String? {
            ExportProgress(currentFileName: "a", completed: 0, total: 9, secondsLeft: seconds)
                .timeLeftText
        }
        #expect(text(nil) == nil)
        #expect(text(4) == "Còn vài giây")
        #expect(text(31) == "Còn khoảng 40 giây")
        #expect(text(55) == "Còn khoảng 1 phút")
        #expect(text(61) == "Còn khoảng 2 phút")
        #expect(text(3540) == "Còn khoảng 59 phút")
        #expect(text(3590) == "Còn khoảng 1 giờ")
        #expect(text(4700) == "Còn khoảng 1 giờ 19 phút")
    }

    @Test("Cancel stops after the photo in flight; the rest are not started")
    func cancellation() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        let queue = BatchQueue(runner: runner, thermal: ScriptedThermal([.nominal]))

        let summary = await queue.run(
            Self.items(["a.png", "b.png", "c.png", "d.png"], folder: folder), folder: folder
        ) { update in
            // Pressed while b.png is starting.
            if update.currentFileName == "b.png", update.completed == 1 { queue.cancel() }
        }

        #expect(runner.jobs.map(\.originalFileName) == ["a.png", "b.png"])
        #expect(summary.succeededCount == 2)
        #expect(summary.notStarted == 2)
        #expect(summary.wasCancelled)
        #expect(summary.headline == "Đã dừng — xuất 2/4 ảnh")
        // The flag does not leak into the next batch.
        let next = await queue.run(Self.items(["e.png"], folder: folder), folder: folder)
        #expect(next.succeededCount == 1)
    }

    @Test("Cancel with nothing running is a no-op")
    func cancelIdle() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = BatchQueue(runner: RecordingRunner(), thermal: ScriptedThermal([.nominal]))
        queue.cancel()
        let summary = await queue.run(Self.items(["a.png"], folder: folder), folder: folder)
        #expect(summary.succeededCount == 1)
    }

    @Test("At serious/critical heat the queue pauses between photos, then resumes")
    func thermalPauseAndResume() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        // a.png: nominal. Before b.png: serious, critical, fair → resume.
        let thermal = ScriptedThermal([.nominal, .serious, .critical, .fair])
        let queue = BatchQueue(
            runner: runner, thermal: thermal, thermalPollInterval: .milliseconds(1))
        var updates: [ExportProgress] = []

        let summary = await queue.run(
            Self.items(["a.png", "b.png"], folder: folder), folder: folder
        ) { updates.append($0) }

        #expect(summary.succeededCount == 2)
        let paused = updates.filter(\.isThermalPaused)
        // One "paused" update per poll while hot: serious, then critical.
        #expect(paused.count == 2)
        #expect(paused.allSatisfy { $0.currentFileName == "b.png" && $0.completed == 1 })
        #expect(paused.first?.statusText == "Máy đang nóng, tạm dừng…")
        // Never paused *inside* a photo: every paused update precedes b.png's start.
        let startB = try #require(
            updates.firstIndex {
                $0.currentFileName == "b.png" && $0.completed == 1 && !$0.isThermalPaused
            })
        #expect(updates.lastIndex(where: \.isThermalPaused)! < startB)
        #expect(thermal.reads >= 4)
    }

    @Test("Fair is not hot: no pause at .fair")
    func fairDoesNotPause() {
        #expect(!ThermalLevel.nominal.requiresPause)
        #expect(!ThermalLevel.fair.requiresPause)
        #expect(ThermalLevel.serious.requiresPause)
        #expect(ThermalLevel.critical.requiresPause)
        #expect(ThermalLevel(.critical) == .critical)
    }

    @Test("Cancel during a heat pause ends the batch without rendering")
    func cancelWhilePaused() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        let queue = BatchQueue(
            runner: runner, thermal: ScriptedThermal([.critical]),
            thermalPollInterval: .milliseconds(1))

        let summary = await queue.run(
            Self.items(["a.png", "b.png"], folder: folder), folder: folder
        ) { update in
            if update.isThermalPaused { queue.cancel() }
        }

        #expect(runner.jobs.isEmpty)
        #expect(summary.notStarted == 2)
        #expect(summary.succeededCount == 0)
    }

    // MARK: - The controller: scope → shots → jobs

    @MainActor
    struct Harness {
        let temp: TempProject
        let model: EditorModel
        let runner: RecordingRunner
        let faces: RecordingFaceSource
        let controller: ExportController
        let destination: URL

        init(shots: Int = 3, saver: (any PhotoSaving)? = nil) async throws {
            temp = try TempProject(shots: shots)
            model = try await EditorModel.open(bundleURL: temp.store.bundleURL)
            runner = RecordingRunner()
            faces = RecordingFaceSource()
            controller = ExportController(
                runner: runner, thermal: ScriptedThermal([.nominal]), faceSource: faces,
                saver: saver)
            destination = temp.root.appendingPathComponent("out", isDirectory: true)
        }

        var options: ExportOptions {
            var options = ExportOptions()
            options.destinationFolder = destination
            return options
        }

        func cleanUp() { temp.cleanUp() }
    }

    @Test("Scope: the selection in project order, or every shot")
    func scopeResolution() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        let shots = harness.model.shots
        #expect(ExportScope.selection.shots(in: harness.model).map(\.id) == [shots[0].id])

        // ⌘-click the third: selected in click order 0, 2 — exported in project order.
        harness.model.selection.toggle(shots[2].id, in: shots)
        #expect(
            ExportScope.selection.shots(in: harness.model).map(\.id) == [shots[0].id, shots[2].id])
        #expect(ExportScope.allShots.shots(in: harness.model).map(\.id) == shots.map(\.id))
        #expect(ExportOptions().scope == .selection)
    }

    @Test("A batch reads each shot's own edits — in-memory for the open one, disk for the rest")
    func editStatesPerShot() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        let shots = harness.model.shots
        // Shot 1 edited earlier (on disk only); shot 0 open with an uncommitted drag.
        var onDisk = EditState()
        onDisk.setSlider("smooth", in: EditState.SectionKey.skin, to: 17)
        try harness.temp.store.saveEditState(onDisk, for: shots[1].id)
        harness.model.setSlider("smooth", in: EditState.SectionKey.skin, to: 55)

        var options = harness.options
        options.scope = .allShots
        await harness.controller.export(scope: options.scope, of: harness.model, options: options)

        let jobs = harness.runner.jobs
        #expect(jobs.map(\.originalFileName) == shots.map(\.originalFileName))
        #expect(jobs.map(\.index) == [1, 2, 3])
        #expect(jobs[0].editState.slider("smooth", in: EditState.SectionKey.skin) == 55)
        #expect(jobs[1].editState.slider("smooth", in: EditState.SectionKey.skin) == 17)
        #expect(jobs[2].editState.slider("smooth", in: EditState.SectionKey.skin) == 0)
        #expect(jobs.allSatisfy { $0.sourceURL.path.contains("/originals/") })
        #expect(jobs.allSatisfy { $0.destinationDirectory == harness.destination })
        // The open shot's drag was committed, as the single export always did.
        let committed = try harness.temp.store.loadEditState(for: shots[0].id)
        #expect(committed.slider("smooth", in: EditState.SectionKey.skin) == 55)

        let batch = try #require(harness.controller.lastBatch)
        #expect(batch.succeededCount == 3)
        #expect(harness.controller.lastSummary?.fileName == "DSC00002_retouch.jpg")
        #expect(harness.controller.progress == nil)
        #expect(!harness.controller.isExporting)
    }

    @Test("Shots not open on the canvas get faces from the face source, with its preview size")
    func facesForNonOpenShots() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        var options = harness.options
        options.scope = .allShots
        await harness.controller.export(scope: .allShots, of: harness.model, options: options)

        // No live canvas in this test, so the open shot is measured the same
        // way as the others — every shot asked once, in order.
        #expect(harness.faces.asked == harness.model.shots.map(\.originalFileName))
        #expect(
            harness.runner.jobs.allSatisfy {
                $0.faceReferenceSize == CGSize(width: 2048, height: 1365)
            })
    }

    @Test("A failed photo in a batch is listed; the others land; no single-error banner")
    func controllerFailureIsolation() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        harness.runner.failing = ["DSC00001.png"]
        await harness.controller.export(scope: .allShots, of: harness.model, options: harness.options)

        let batch = try #require(harness.controller.lastBatch)
        #expect(batch.succeededCount == 2)
        #expect(batch.failures.map(\.fileName) == ["DSC00001.png"])
        #expect(harness.controller.lastErrorMessage == nil)
        let written = try FileManager.default.contentsOfDirectory(atPath: harness.destination.path)
        #expect(Set(written) == ["DSC00000_retouch.jpg", "DSC00002_retouch.jpg"])
    }

    @Test("The single-photo button is a batch of one and keeps its old contract")
    func singleIsBatchOfOne() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        await harness.controller.exportActiveShot(of: harness.model, options: harness.options)
        #expect(harness.runner.jobs.count == 1)
        #expect(harness.controller.lastBatch?.total == 1)
        #expect(harness.controller.lastSummary?.fileName == "DSC00000_retouch.jpg")

        harness.runner.failing = ["DSC00000.png"]
        harness.model.setSlider("smooth", in: EditState.SectionKey.skin, to: 30)
        await harness.controller.exportActiveShot(of: harness.model, options: harness.options)
        #expect(harness.controller.lastErrorMessage == "fake failure")
        #expect(harness.controller.lastSummary == nil)
    }

    @Test("Stop on the controller outside a run does nothing")
    func controllerCancelIdle() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        harness.controller.cancel()
        #expect(!harness.controller.isCancelling)
        await harness.controller.export(scope: .allShots, of: harness.model, options: harness.options)
        #expect(harness.controller.lastBatch?.succeededCount == 3)
    }

    // MARK: - Running the same export again

    static func files(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test("Running a finished batch again renders nothing and writes no duplicate")
    func repeatedBatchSkipsFinishedPhotos() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)
        let first = try Self.files(in: harness.destination)
        #expect(first.count == 3)

        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)

        #expect(harness.runner.jobs.count == 3)  // nothing new
        #expect(try Self.files(in: harness.destination) == first)
        let batch = try #require(harness.controller.lastBatch)
        #expect(batch.headline == "3 ảnh đã xuất từ trước, không có gì thay đổi")
        #expect(batch.files.count == 3)
    }

    // MARK: - Into the photo library

    final class RecordingSaver: PhotoSaving, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        let allowed: Bool
        let failing: Set<String>
        var saved: [String] { lock.withLock { storage } }

        init(allowed: Bool = true, failing: Set<String> = []) {
            self.allowed = allowed
            self.failing = failing
        }
        func prepare() async throws {
            if !allowed { throw PhotosSaveError.notAllowed }
        }
        func save(_ file: URL) async throws {
            if failing.contains(file.lastPathComponent) { throw PhotosSaveError.failed("đầy bộ nhớ") }
            lock.withLock { storage.append(file.lastPathComponent) }
        }
    }

    @Test("Every finished photo goes into the library, in order and without its old information")
    func photosGoIntoTheLibrary() async throws {
        let saver = RecordingSaver()
        let harness = try await Harness(saver: saver)
        defer { harness.cleanUp() }
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)
        let batch = try #require(harness.controller.lastBatch)
        #expect(saver.saved == batch.files.map(\.lastPathComponent))
        #expect(saver.saved.count == 3)
        #expect(batch.headline == "Đã lưu 3/3 ảnh vào Photos")
        #expect(harness.runner.jobs.allSatisfy { $0.settings.dropsSourceInfo == true })

        // Nothing changed: the saver is still asked, since the photo may be gone from there.
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)
        #expect(harness.runner.jobs.count == 3)
        #expect(saver.saved.count == 6)
        #expect(
            harness.controller.lastBatch?.headline
                == "3 ảnh đã có trong Photos, không có gì thay đổi")
    }

    @Test("Without the right to add photos nothing is rendered, and the reason is said")
    func refusedLibrary() async throws {
        let harness = try await Harness(saver: RecordingSaver(allowed: false))
        defer { harness.cleanUp() }
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)
        #expect(harness.runner.jobs.isEmpty)
        #expect(harness.controller.lastBatch == nil)
        #expect(!harness.controller.isExporting)
        #expect(harness.controller.lastErrorMessage == PhotosSaveError.notAllowed.description)
    }

    @Test("A photo the library did not take is a failure, and the others go on")
    func failedSave() async throws {
        let probe = try await Harness()
        await probe.controller.export(scope: .allShots, of: probe.model, options: probe.options)
        let second = try #require(probe.controller.lastBatch).files[1].lastPathComponent
        probe.cleanUp()

        let saver = RecordingSaver(failing: [second])
        let harness = try await Harness(saver: saver)
        defer { harness.cleanUp() }
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)
        let batch = try #require(harness.controller.lastBatch)
        #expect(saver.saved.count == 2)
        #expect(batch.failures.map(\.reason) == ["Không lưu được vào Photos: đầy bộ nhớ"])
        #expect(batch.headline == "Đã lưu 2/3 ảnh vào Photos · 1 lỗi")
    }

    @Test("Without a library, as on the Mac, files keep their information")
    func folderExportKeepsInformation() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        await harness.controller.exportActiveShot(of: harness.model, options: harness.options)
        #expect(harness.runner.jobs.first?.settings.dropsSourceInfo == nil)
        #expect(harness.controller.lastBatch?.isInPhotos == false)
    }

    @Test("A saved file is known by name, size and time, wherever the app's folder is")
    func savedPhotosLog() throws {
        let suite = "saved-photos-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let (one, two) = (root.appendingPathComponent("1"), root.appendingPathComponent("2"))
        for folder in [one, two] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let file = one.appendingPathComponent("a.jpg")
        try Data([1, 2, 3]).write(to: file)

        let log = SavedPhotosLog(defaults: defaults)
        #expect(log.identifier(of: file) == nil)
        log.add("asset-1", for: file)
        #expect(log.identifier(of: file) == "asset-1")
        let moved = two.appendingPathComponent("a.jpg")
        try FileManager.default.moveItem(at: file, to: moved)
        #expect(log.identifier(of: moved) == "asset-1")
        try Data([1, 2, 3, 4]).write(to: moved)
        #expect(log.identifier(of: moved) == nil)
    }

    @Test("Only the photo that changed is rendered again: beside the old file, or over it")
    func changedPhotoFollowsThePolicy() async throws {
        let harness = try await Harness()
        defer { harness.cleanUp() }
        await harness.controller.export(
            scope: .allShots, of: harness.model, options: harness.options)

        harness.model.setSlider("smooth", in: EditState.SectionKey.skin, to: 40)
        var options = harness.options
        options.repeatPolicy = .replace
        await harness.controller.export(scope: .allShots, of: harness.model, options: options)
        #expect(harness.runner.jobs.count == 4)
        #expect(harness.runner.jobs.last?.replacing != nil)
        #expect(harness.controller.lastBatch?.headline == "Đã xuất 1/3 ảnh · 2 ảnh đã có sẵn")
        #expect(try Self.files(in: harness.destination).count == 3)

        harness.model.setSlider("smooth", in: EditState.SectionKey.skin, to: 60)
        options.repeatPolicy = .keepBoth
        await harness.controller.export(scope: .allShots, of: harness.model, options: options)
        #expect(harness.runner.jobs.count == 5)
        #expect(try Self.files(in: harness.destination).count == 4)
    }

    @Test("Other settings, a deleted file or a file someone touched are never taken for finished")
    func repeatIsCareful() async throws {
        let harness = try await Harness(shots: 1)
        defer { harness.cleanUp() }
        var options = harness.options
        options.repeatPolicy = .replace
        func export() async {
            await harness.controller.export(scope: .allShots, of: harness.model, options: options)
        }
        await export()
        let url = try #require(harness.controller.lastSummary?.url)

        // A web-sized copy must not replace the full-size file.
        options.size = .long2048
        await export()
        #expect(harness.runner.jobs.last?.replacing == nil)
        #expect(try Self.files(in: harness.destination).count == 2)

        // Edited in another app: neither skipped nor overwritten.
        options.size = .original
        let foreign = Data("edited elsewhere".utf8)
        try foreign.write(to: url)
        await export()
        #expect(harness.runner.jobs.count == 3)
        #expect(try Data(contentsOf: url) == foreign)

        // Deleted: exported again.
        for name in try Self.files(in: harness.destination) {
            try FileManager.default.removeItem(
                at: harness.destination.appendingPathComponent(name))
        }
        await export()
        #expect(harness.runner.jobs.count == 4)
        #expect(try Self.files(in: harness.destination).count == 1)
    }

    // MARK: - Staying awake

    final class RecordingSleepGuard: SleepPreventing {
        var events: [String] = []
        func begin(reason: String) { events.append("begin") }
        func end() { events.append("end") }
    }

    @Test("The device is kept awake for the whole batch and released after it, failures included")
    func staysAwake() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runner = RecordingRunner()
        runner.failing = ["b.png"]
        let sleep = RecordingSleepGuard()
        let queue = BatchQueue(
            runner: runner, thermal: ScriptedThermal([.nominal]), sleepGuard: sleep)
        _ = await queue.run(Self.items(["a.png", "b.png"], folder: folder), folder: folder) { _ in
            #expect(sleep.events == ["begin"])
        }
        #expect(sleep.events == ["begin", "end"])
    }
}
