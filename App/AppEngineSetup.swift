import Foundation
import RPEngine
import RPVision

/// Turns the measured Phase 2 code on **for this app**, and finds the Core ML
/// models.
///
/// ## Why the flags are flipped here and not in the packages (docs/ADR-0013)
///
/// `RPEngineFeatureFlags` and `RPVisionFeatureFlags` default to `false`, and
/// they stay that way. Their contract, written into both files and into
/// docs/PLAN.md §2, is *"an algorithm ships behind a default-off flag until it
/// has a number from the harness"*. That is a statement about **the library**,
/// and it is the reason `RenderGraph.standard()` on a bare `import RPEngine`
/// builds an empty graph and every flag-gating test still means something.
///
/// The app is a different question: it is the product, it is where the numbers
/// get to be used, and all four groups now have them —
/// `Research/bench/p2-{color,skin,warp,eyes-teeth}-*.json`, golden PSNR 79–158 dB
/// against Double references (ADR-0009 … ADR-0012). So the *app target* switches
/// them on at launch, in one place, and a developer can switch any of them back
/// off without a rebuild:
///
/// ```
/// defaults write com.duynguyen.RetouchPro RPDisableGroups -string "skin,warp"
/// ```
///
/// ### What is deliberately still off
/// **Export.** Every number above is a 2048 px preview. ADR-0011 records that
/// the Da group's scratch is 552 MB at 24 MP and the Mắt/Răng group's is 384 MB,
/// ~936 MB together, and that it "must be checked on a real iPhone before
/// enabling both by default". This file only enables the *preview* path
/// (`LivePreviewRenderer` is constructed with `RenderQuality.preview`); the
/// export renderer is Phase 3 and has to make that call with a device in hand.
enum AppEngineSetup {

    /// User-defaults key holding a comma-separated list of groups to keep off:
    /// `color`, `contour`, `skin`, `warp`, `head`, `eyesTeeth`,
    /// `makeup`, `hair`, `manualMask`, `blemish`, `face`
    /// (face analysis).
    static let disableKey = "RPDisableGroups"

    static func disabledGroups(
        defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<String> {
        let raw = environment["RP_DISABLE_GROUPS"] ?? defaults.string(forKey: disableKey) ?? ""
        return Set(
            raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty })
    }

    /// Exporting a 33 MP RAW photo takes up to 2.3 GB (docs/ADR-0055). An iPhone with
    /// 8 GB gives the app 3.4; those with less were not measured and keep to the
    /// camera's JPEG in the file.
    static func hasMemoryForRAW(
        _ physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Bool {
        #if os(macOS)
            true
        #else
            physicalMemory > 7 << 30
        #endif
    }

    /// Enables the measured slider groups. Idempotent.
    @discardableResult
    static func enableRenderGraph(disabled: Set<String> = disabledGroups()) -> [String] {
        var enabled: [String] = []
        if !disabled.contains("color") {
            RPEngineFeatureFlags.enableColorRenderGraph()
            enabled.append("color")
            if !disabled.contains("raw"), hasMemoryForRAW() {
                RPEngineFeatureFlags.rawDevelopment = true
                enabled.append("raw")
            }
            if !disabled.contains("contour") {
                RPEngineFeatureFlags.enableContourRenderGraph()
                enabled.append("contour")
            }
        }
        if !disabled.contains("skin") {
            RPEngineFeatureFlags.enableSkinRenderGraph()
            enabled.append("skin")
        }
        // "Sửa da" (docs/ADR-0049). It finds the body by the person mask, so both
        // flags go together.
        if !disabled.contains("skin"), !disabled.contains("bodySkin") {
            RPEngineFeatureFlags.bodySkinSync = true
            RPVisionFeatureFlags.personSegmentation = true
            enabled.append("bodySkin")
            // Found by the same means.
            if !disabled.contains("hair") {
                RPEngineFeatureFlags.enableHairRenderGraph()
                enabled.append("hair")
            }
        }
        if !disabled.contains("warp") {
            RPEngineFeatureFlags.enableWarpRenderGraph()
            enabled.append("warp")
            if !disabled.contains("head") {
                RPEngineFeatureFlags.enableHeadRenderGraph()
                enabled.append("head")
            }
        }
        if !disabled.contains("eyesTeeth") {
            RPEngineFeatureFlags.enableEyesTeethRenderGraph()
            enabled.append("eyesTeeth")
        }
        if !disabled.contains("makeup") {
            RPEngineFeatureFlags.makeupSliders = true
            enabled.append("makeup")
        }
        // "Cọ mask thủ công" (docs/PLAN.md §6.1, docs/ADR-0019). Not a slider
        // group — it is the hand-painted gate that narrows the ones above — but
        // it is enabled here for the same reason and on the same terms: the
        // algorithm is measured (bit-exact splat, 0 unpainted pixels changed,
        // ADR-0019 §2/§6) and, since 2026-09-18, measured **on the device** as
        // well, which is what that ADR made the condition for turning it on.
        // See `Research/bench/p6-manual-mask-device.json`.
        //
        // It must be set **before** `LivePreviewController.standard()` builds
        // the graph: `SkinRenderNode.prewarm` only compiles the brush's kernels
        // when this bit is already on, and a first stroke that has to compile a
        // pipeline is a first stroke that stutters.
        if !disabled.contains("manualMask") {
            RPEngineFeatureFlags.manualMask = true
            enabled.append("manualMask")
        }
        // "Tẩy vết" (docs/PLAN.md Phase 5 M1/M2, docs/ADR-0028). Measured
        // before it went on: golden 154 dB against a Double reference, 0 pixels
        // changed outside the spots, blob contrast −0.195 → −0.0004 on the
        // synthetic fixture, 2.9 ms (2048 px) / 9.0 ms (24 MP) for 20 spots on
        // the Mac — `Research/bench/p5-blemish-heal-macos.json`. The node does
        // nothing (is not even active) until a spot exists, so an untouched
        // document renders exactly as before.
        if !disabled.contains("blemish") {
            RPEngineFeatureFlags.blemishHeal = true
            enabled.append("blemish")
        }
        return enabled
    }

    /// User-defaults key holding a comma-separated list of **unmeasured or
    /// incompletely measured** features to turn on for this launch. Empty by
    /// default, and it must stay that way.
    ///
    /// The mirror image of ``disableKey``. `bodySkinSync` is on by default since
    /// docs/ADR-0055; here it still wins over ``disableKey``.
    ///
    /// ```
    /// defaults write com.duynguyen.RetouchPro RPEnableExperiments -string "bodySkinSync"
    /// ```
    static let enableKey = "RPEnableExperiments"

    /// Which experiments a launch asked for.
    static func requestedExperiments(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<String> {
        let raw = environment["RP_ENABLE_EXPERIMENTS"] ?? defaults.string(forKey: enableKey) ?? ""
        return Set(
            raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty })
    }

    /// The one experiment this key recognises today, spelled once.
    static let bodySkinSyncExperiment = "bodySkinSync"

    /// Turns on the experiments this launch asked for, and returns the ones that
    /// were actually recognised (an unknown name is ignored, not fatal).
    ///
    /// `bodySkinSync` sets **two** flags, on either side of the RPEngine/RPVision
    /// seam: `RPEngineFeatureFlags.bodySkinSync` lets `SkinRenderNode` read the
    /// whole-frame mask, and `RPVisionFeatureFlags.personSegmentation` lets
    /// `PersonSegmenter` construct at all. Neither package writes the other's
    /// store (that is the rule `RPEngineFeatureFlags.backgroundLock` records), so
    /// the app — which links both — is the only place they can be set together.
    @discardableResult
    static func enableExperiments(_ requested: Set<String> = requestedExperiments()) -> [String] {
        var enabled: [String] = []
        if requested.contains(bodySkinSyncExperiment) {
            RPEngineFeatureFlags.bodySkinSync = true
            RPVisionFeatureFlags.personSegmentation = true
            enabled.append(bodySkinSyncExperiment)
        }
        return enabled
    }

    /// Enables the face pipeline's flags. Separate from the render graph on
    /// purpose: with no models on this machine the graph still runs (Color is
    /// whole-frame), and the face-dependent groups say why they cannot.
    static func enableFaceAnalysis(disabled: Set<String> = disabledGroups()) -> Bool {
        guard !disabled.contains("face") else { return false }
        RPVisionFeatureFlags.blazeFaceShortRange = true
        RPVisionFeatureFlags.faceLandmarks478 = true
        RPVisionFeatureFlags.faceParsing19 = true
        RPVisionFeatureFlags.faceAnalyzer = true
        return true
    }

    // MARK: - Model discovery

    /// The one model file name per network that the app ships and loads
    /// (docs/ADR-0015).
    ///
    /// Each conversion script writes three or four builds; only the **unsuffixed**
    /// one is a product artefact, and the difference is not cosmetic:
    ///
    /// | file | input | what it is for |
    /// |---|---|---|
    /// | `BlazeFaceShortRange` | 128 px RGB **image**, fp16 | ships (ADR-0008) |
    /// | `BlazeFaceShortRange_fp16` / `_fp32` | `MLMultiArray` | TFLite numeric control |
    /// | `FaceLandmark478` | 256 px RGB **image**, fp16 | ships (ADR-0005) |
    /// | `FaceLandmark478_fp16` / `_fp32` | `MLMultiArray` | TFLite numeric control |
    /// | `FaceParsing19` | 512 px RGB **image**, fp16, `labels` out | ships (ADR-0006) |
    /// | `BodyParts6` | 256 px RGB **image**, fp16, `parts` out | ships (ADR-0050) |
    /// | `FaceParsing19_logits_fp16` / `_fp32` | `MLMultiArray`, `logits` out | PyTorch control |
    ///
    /// `BlazeFaceModel.predict(image:)` and `FaceLandmark478Model.predict(crop:)`
    /// hand Core ML a `CVPixelBuffer` for a feature called `image`, so a
    /// MultiArray build cannot be used at all — it fails at the first prediction,
    /// after the analyzer has already been constructed. Before ADR-0015 this list
    /// named the `_fp16` builds *first*, which is exactly what the dev machine
    /// picked up.
    enum ModelName {
        static let blazeFace = "BlazeFaceShortRange"
        static let landmark = "FaceLandmark478"
        static let parsing = "FaceParsing19"
        static let bodyParts = "BodyParts6"
        /// Ships with 8-bit weights (docs/ADR-0066).
        static let objectFiller = "LaMa"

        /// `.mlmodelc` first: that is what Xcode's Core ML rule leaves in the app
        /// bundle. `.mlpackage` second, for `RP_MODELS_DIR` and the source tree,
        /// where `CompiledModelCache` compiles it on first use.
        static let extensions = ["mlmodelc", "mlpackage"]
    }

    /// The outcome of looking for the models, including the misses — so a build
    /// where the bundle copy is broken says so instead of quietly succeeding from
    /// the source tree.
    struct ModelDiscovery {
        var models: FaceAnalyzer.Models?
        /// Skin or clothes, for "Sửa da". It may be absent; that panel then finds nothing.
        var bodyParts: URL?
        /// For "Xoá vật thể". Without it the tool says so and deletes nothing.
        var objectFiller: URL?
        /// Human-readable label of the directory the models came from.
        var source: String?
        /// One line per directory searched, in order, with what was found there.
        var searched: [String] = []

        /// The line that goes into `session.log`. Loud on failure: this is the
        /// only trace a user has when every face-dependent slider does nothing.
        var summary: String {
            if let models, let source {
                let parsing = models.parsing?.lastPathComponent ?? "MISSING (skin/eyes masks off)"
                return "face models: \(source) — \(models.blazeFace.lastPathComponent), "
                    + "\(models.landmark.lastPathComponent), \(parsing), "
                    + (bodyParts?.lastPathComponent ?? "body parts MISSING (Sửa da off)")
                    + ", " + (objectFiller?.lastPathComponent ?? "object filler MISSING (Xoá vật thể off)")
            }
            return "face models: NOT FOUND — face detection, reshape and skin/eye "
                + "masks are all disabled. Searched: " + searched.joined(separator: "; ")
        }
    }

    /// One place the models might be: a label for the log and the directories to
    /// look in. Plural because the source tree keeps the detectors under
    /// `S1-landmark/` and the parsing model under `S2-face-parsing/`; a bundle
    /// keeps all three side by side.
    struct ModelSource {
        var label: String
        var directories: [URL]
    }

    /// Where the app looks for the three Core ML models, in order.
    ///
    /// 1. `RP_MODELS_DIR` — an explicit override, so a bench or a bisect can point
    ///    the app at a different conversion without a rebuild. Nothing in the
    ///    repository sets it today.
    /// 2. **The app bundle** (`Bundle.main.resourceURL`, plus a `Models/`
    ///    subdirectory in case a later build phase groups them). This is the path
    ///    every real build uses, on every platform, and the only one a sandboxed
    ///    iOS device can reach: the three `.mlpackage`s are build inputs of the app
    ///    target and Xcode's Core ML rule compiles them to `<name>.mlmodelc` in
    ///    exactly this directory (docs/ADR-0015).
    /// 3. `Research/spikes/*/models/` next to the source tree, found from
    ///    `#filePath`. **Last resort, for `xcodebuild test` and quick iteration
    ///    only** — the app-target test bundle has no `TEST_HOST`, so its
    ///    `Bundle.main` is the test runner and never contains the models. It is
    ///    deliberately *after* the bundle so it can never mask a broken embed, and
    ///    it is absent on any machine that is not this repository's.
    static func modelSources() -> [ModelSource] {
        var sources: [ModelSource] = []
        if let override = ProcessInfo.processInfo.environment["RP_MODELS_DIR"] {
            sources.append(
                ModelSource(label: "RP_MODELS_DIR", directories: [URL(fileURLWithPath: override)]))
        }
        if let resources = Bundle.main.resourceURL {
            sources.append(
                ModelSource(
                    label: "app bundle",
                    directories: [resources, resources.appendingPathComponent("Models")]))
        }
        if let repo = repositoryRoot {
            sources.append(
                ModelSource(
                    label: "source tree (dev fallback)",
                    directories: [
                        repo.appendingPathComponent("Research/spikes/S1-landmark/models"),
                        repo.appendingPathComponent("Research/spikes/S2-face-parsing/models"),
                        repo.appendingPathComponent("Research/spikes/S7-body-parts/models"),
                        repo.appendingPathComponent("Research/spikes/S8-object-removal/models"),
                    ]))
        }
        return sources
    }

    /// Finds a **complete** set in one source, or reports why it could not.
    ///
    /// All-or-nothing per source on purpose: two detectors from the bundle plus a
    /// parsing model from the source tree is the failure mode this whole change
    /// exists to remove — it works on the developer's Mac and not on a device.
    static func discoverModels(fileManager: FileManager = .default) -> ModelDiscovery {
        var result = ModelDiscovery()

        func find(_ stem: String, in source: ModelSource) -> URL? {
            source.directories
                .flatMap { dir in
                    ModelName.extensions.map { dir.appendingPathComponent("\(stem).\($0)") }
                }
                .first { fileManager.fileExists(atPath: $0.path) }
        }

        for source in modelSources() {
            let where_ = source.directories.map(\.path).joined(separator: " | ")
            let blazeFace = find(ModelName.blazeFace, in: source)
            let landmark = find(ModelName.landmark, in: source)
            // The parsing model may legitimately be absent — `FaceAnalyzer.Models`
            // takes it as optional and the landmark path still works without it —
            // but the two detectors are what "face analysis" means.
            let parsing = find(ModelName.parsing, in: source)
            guard let blazeFace, let landmark else {
                var missing: [String] = []
                if blazeFace == nil { missing.append(ModelName.blazeFace) }
                if landmark == nil { missing.append(ModelName.landmark) }
                result.searched.append(
                    "\(source.label) [\(where_)] missing \(missing.joined(separator: "+"))")
                continue
            }
            result.searched.append("\(source.label) [\(where_)] complete")
            result.models = FaceAnalyzer.Models(
                blazeFace: blazeFace, landmark: landmark, parsing: parsing)
            result.bodyParts = find(ModelName.bodyParts, in: source)
            result.objectFiller = find(ModelName.objectFiller, in: source)
            result.source = source.label
            return result
        }
        return result
    }

    /// Where the three models are, or `nil` when this build has none.
    static func models(fileManager: FileManager = .default) -> FaceAnalyzer.Models? {
        discoverModels(fileManager: fileManager).models
    }

    /// The repository this build came from, when it is still on disk — derived
    /// from `#filePath`, so it is correct in a Debug build run from Xcode and
    /// simply absent anywhere else.
    static var repositoryRoot: URL? {
        let file = URL(fileURLWithPath: #filePath)  // <repo>/App/AppEngineSetup.swift
        let root = file.deletingLastPathComponent().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("docs/PLAN.md").path)
            ? root : nil
    }
}
