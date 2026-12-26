import Foundation
import Testing

import RPCore
@testable import RPEngine

/// Whether the "Da" sliders reach the body (docs/ADR-0068), and that a photo where no skin
/// is found says so.
@Suite("Sửa da — the document switch and its notice")
struct BodySkinSyncTests {

    // MARK: - The document value

    @Test("An untouched photo reaches the body; keeping to the face writes one key")
    func storageRoundTrip() {
        var state = EditState()
        #expect(BodySkinSync(state).isOn)
        #expect(state.isDefault)

        BodySkinSync(isOn: false).write(into: &state)
        #expect(!BodySkinSync(state).isOn)
        #expect(state[section: BodySkinSync.section][BodySkinSync.faceOnlyKey] == .bool(true))
        #expect(!state.isDefault)

        BodySkinSync(isOn: true).write(into: &state)
        #expect(BodySkinSync(state).isOn)
        #expect(state.isDefault)
    }

    @Test("Sửa da and Khoá nền share the mask namespace without colliding")
    func theTwoMaskSwitchesAreIndependent() {
        #expect(BodySkinSync.section == BackgroundLock.section)
        #expect(BodySkinSync.faceOnlyKey != BackgroundLock.key)

        var state = EditState()
        BackgroundLock(isOn: true).write(into: &state)
        #expect(BodySkinSync(state).isOn)
        BodySkinSync(isOn: false).write(into: &state)
        #expect(BackgroundLock(state).isOn)
        BodySkinSync(isOn: true).write(into: &state)
        #expect(BackgroundLock(state).isOn, "clearing one switch cleared the other")
    }

    @Test("What an older document said about the body does not turn it off")
    func olderDocuments() {
        for old in [JSONValue.bool(true), .bool(false)] {
            var state = EditState()
            var values = state[section: BodySkinSync.section]
            values["bodySkinSync"] = old
            state[section: BodySkinSync.section] = values
            #expect(BodySkinSync(state).isOn)
        }
    }

    @Test("An export looks for skin only when something works on it")
    func neededOnlyForSkinWork() {
        let brush = ManualMaskStroke(
            radius: 0.05, hardness: 0.5, flow: 1, mode: .add,
            points: [.init(x: 0.5, y: 0.5)], target: .smooth)
        var smooth = EditState()
        smooth.setSlider("smooth", in: EditState.SectionKey.skin, to: 20)
        RPEngineTestFlags.exclusive {
            #expect(!BodySkinSync.isNeeded(for: smooth, strokes: []))
            RPEngineFeatureFlags.bodySkinSync = true
            defer { RPEngineFeatureFlags.bodySkinSync = false }
            #expect(!BodySkinSync.isNeeded(for: EditState(), strokes: []))
            #expect(BodySkinSync.isNeeded(for: smooth, strokes: []))
            #expect(BodySkinSync.isNeeded(for: EditState(), strokes: [brush]))
        }
    }

    // MARK: - Request assembly

    /// All three conditions, one at a time. The default — flag off, switch off —
    /// must carry no mask, which is what keeps the shipping build's skin render
    /// byte-identical to ADR-0009's.
    @Test("The mask reaches the request only with the flag on and the switch on")
    func maskNeedsBothTheFlagAndTheSwitch() {
        let mask = BodySkinUnionTests.fullFrameMask()
        let on = EditState()
        var off = EditState()
        BodySkinSync(isOn: false).write(into: &off)

        RPEngineTestFlags.exclusive {
            #expect(RPEngineFeatureFlags.bodySkinSync == false, "the shipping default moved")
            #expect(BodySkinSync.mask(for: on, bodySkinMask: mask) == nil)
            #expect(BodySkinSync.mask(for: off, bodySkinMask: mask) == nil)

            RPEngineFeatureFlags.bodySkinSync = true
            defer { RPEngineFeatureFlags.bodySkinSync = false }
            #expect(BodySkinSync.mask(for: off, bodySkinMask: mask) == nil)
            #expect(BodySkinSync.mask(for: on, bodySkinMask: mask) == mask)
            // "Not computed" stays "not computed": the switch cannot conjure a
            // mask the shot never produced.
            #expect(BodySkinSync.mask(for: on, bodySkinMask: nil) == nil)
        }
    }

    // MARK: - The notice, on a real classification

    /// The measured failure of docs/ADR-0021 §5, driven through the product
    /// path: classify a deep-tone frame, hand the result to a request the way
    /// `LivePreviewController.renderRequest` does, and ask the graph what it
    /// would tell the user.
    ///
    /// The tone-III frame is the **control**: same code, same switch, same
    /// graph, and no notice — so a green assertion below cannot be "the notice
    /// is always on".
    @Test("A deep-tone frame classifies to ~0 coverage and the graph says so")
    func deepToneFramePublishesTheNotice() throws {
        guard let context = SpikeS3Support.context else { return }

        // Tone VI (91,60,17) — rejected by SkinCore.skinScore's Kovac `R <= 95`
        // line before any per-image learning, so the whole frame comes back
        // empty. Tone III (224,172,105) is the same fixture at a tone the
        // classifier handles.
        let deep = SyntheticSkinFrame(skin: (91, 60, 17), clutter: false)
        let mid = SyntheticSkinFrame(skin: (224, 172, 105), clutter: false)
        func classify(_ frame: SyntheticSkinFrame) -> BodySkinMask.Result {
            BodySkinMask.make(
                rgb: frame.rgb, componentsPerPixel: 3, width: frame.width, height: frame.height)
        }
        let deepResult = classify(deep)
        let midResult = classify(mid)

        // The premise of the notice, measured rather than assumed.
        #expect(deepResult.coverageFraction < SkinRenderNode.minimumBodySkinCoverage)
        #expect(midResult.coverageFraction > 0.05)
        #expect(!SkinRenderNode.isUsableBodyCoverage(deepResult.mask))
        #expect(SkinRenderNode.isUsableBodyCoverage(midResult.mask))

        var document = EditState()
        SkinRenderNodeTests.allSliders.write(into: &document)
        BodySkinSync(isOn: true).write(into: &document)

        let flags = RPEngineTestFlags.enter {
            RPEngineFeatureFlags.enableSkinRenderGraph()
            RPEngineFeatureFlags.bodySkinSync = true
        }
        defer {
            flags.leave {
                RPEngineFeatureFlags.bodySkinSync = false
                RPEngineFeatureFlags.disableSkinRenderGraph()
            }
        }
        let graph = try RenderGraph.standard(context: context)

        func request(_ result: BodySkinMask.Result, document: EditState) -> RenderRequest {
            var request = RenderRequest(
                editState: document, faces: [SkinRenderNodeTests.face], quality: .preview)
            // Exactly what `LivePreviewController.renderRequest` does.
            request.bodySkinMask = BodySkinSync.mask(
                for: document, bodySkinMask: result.mask)
            return request
        }

        #expect(
            graph.detectionNotices(for: request(deepResult, document: document))
                == ["skin": "Không phát hiện được da."])
        #expect(graph.detectionNotices(for: request(midResult, document: document)).isEmpty)

        // …and with the switch off the user is told nothing, because nothing was
        // asked for: the same deep-tone photo, the same flag, no notice.
        var untouched = EditState()
        SkinRenderNodeTests.allSliders.write(into: &untouched)
        BodySkinSync(isOn: false).write(into: &untouched)
        #expect(graph.detectionNotices(for: request(deepResult, document: untouched)).isEmpty)
    }
}
