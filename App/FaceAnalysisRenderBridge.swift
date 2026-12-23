import CoreGraphics
import Foundation
import RPEngine
import RPVision

/// Turns RPVision's `FaceAnalysis` into RPEngine's `FaceRenderInput`.
///
/// ## Why this lives in the app target and not in a package
///
/// `RPEngine` does not import `RPVision`. `docs/ADR-0007` fixed that seam when
/// spike S3 landed — "Phase 2's `RenderGraph` will need … a plain value type
/// between `FaceAnalysis` and the warp" — and the reason is not the layering
/// audit (which does not actually forbid the edge; see the note below) but Core
/// ML: `FaceAnalysis` is reachable only through types that pull in the parsing
/// and landmark model wrappers, and a render graph that links Core ML cannot be
/// unit-tested on a machine with no models, which is exactly how
/// `RPEngineTests` runs today.
///
/// The app target already links both packages (`AppContainer`), so the
/// conversion belongs here. It is a pure function over value types with no state
/// and no GPU work.
///
/// **Note on ADR-0007.** That ADR states "`RPTestKitTests/LayeringAuditTests`
/// forbids `RPEngine` from importing `RPVision`". As written, the audit's rule
/// table only forbids `RPEngine` → `RPUI` / `RPImport`
/// (`Packages/RPTestKit/Tests/RPTestKitTests/LayeringAuditTests.swift:61-71`),
/// so the edge is permitted by the test and refused by choice. The choice is
/// still the right one for the reason above; the ADR's justification is not.
enum FaceAnalysisRenderBridge {

    /// The mask groups the Phase 2 render nodes can use.
    ///
    /// `teeth` is absent because CelebAMask-HQ has no teeth class — the whiten
    /// teeth slider derives it from luminance inside `mouth`
    /// (`ParsedFace`'s doc comment, spike S2 §3c). `RenderMaskKind` has no
    /// `teeth` case either, so this cannot be forgotten.
    ///
    /// A caller feeding a particular node should pass that node's own list
    /// rather than a hand-written one — `EyesTeethRenderNode.maskKinds` is
    /// `[.eyes, .mouth]`, and `FaceAnalysisRenderBridgeTests` checks the bridge
    /// can feather exactly those.
    static let groups: [(FaceParsingGroup, RenderMaskKind)] = [
        (.skin, .skin), (.hair, .hair), (.eyes, .eyes), (.brows, .brows),
        (.lips, .lips), (.mouth, .mouth), (.neck, .neck), (.nose, .nose),
        (.eyeglasses, .eyeglasses), (.ears, .ears),
    ]

    /// Converts every analysed face, optionally scaling into the coordinates of a
    /// render that is smaller than the analysed image.
    ///
    /// - Parameter renderScale: `renderedLongEdge / analysedLongEdge`. A preview
    ///   renders at 2048 px while `FaceAnalyzer` ran on the full frame, so this
    ///   is not usually 1. `RenderRequest.faces` is documented as already scaled
    ///   for exactly this reason.
    static func renderInputs(
        from analysis: FaceAnalysis,
        renderScale: CGFloat = 1,
        kinds: Set<RenderMaskKind> = [.skin]
    ) -> [FaceRenderInput] {
        var inputs = analysis.faces.map { face in
            var input = FaceRenderInput(
                landmarks: face.imagePoints, faceWidth: face.faceWidth,
                masks: face.parsing.map { masks(of: $0, kinds: kinds) } ?? [:])
            if kinds.contains(.headCover), let head = face.headParsing {
                input.masks[.headCover] = RenderMask(
                    width: head.mask.width, height: head.mask.height,
                    values: head.feathered(
                        [.hair, .hat], radius: FaceParsingGroup.hair.recommendedFeatherRadius),
                    maskToImage: head.region.outputToImage)
            }
            return input
        }
        if inputs.isEmpty, let skin = analysis.skinOnly {
            inputs = [
                FaceRenderInput(
                    faceWidth: skin.estimatedFaceWidth, masks: masks(of: skin, kinds: kinds),
                    isSkinOnly: true)
            ]
        }
        return renderScale == 1 ? inputs : inputs.map { $0.scaled(by: renderScale) }
    }

    private static func masks(
        of parsing: ParsedFace, kinds: Set<RenderMaskKind>
    ) -> [RenderMaskKind: RenderMask] {
        var masks: [RenderMaskKind: RenderMask] = [:]
        if kinds.contains(.bareSkin) {
            masks[.bareSkin] = RenderMask(
                width: parsing.mask.width, height: parsing.mask.height,
                values: parsing.feathered(
                    [.skin, .nose, .neck, .leftEar, .rightEar],
                    radius: FaceParsingGroup.skin.recommendedFeatherRadius),
                maskToImage: parsing.region.outputToImage)
        }
        for (group, kind) in groups where kinds.contains(kind) {
            masks[kind] = RenderMask(
                width: parsing.mask.width,
                height: parsing.mask.height,
                // Always feathered, never `hardMask`. Spike S2 §4 measured
                // eye IoU at 0.84 and proved it is the checkpoint's ceiling
                // (a ~1 px boundary error on a ~15 px object); the same
                // ±1 px edge is why even the skin mask gets a ramp rather
                // than a staircase from the 512 → full-res upsample.
                //
                // The model labels the nose apart from the skin; to a retoucher
                // it is skin (docs/ADR-0039).
                values: kind == .skin
                    ? parsing.feathered([.skin, .nose], radius: group.recommendedFeatherRadius)
                    : parsing.feathered(group),
                maskToImage: parsing.region.outputToImage)
        }
        return masks
    }

    /// `renderScale` for a render whose long edge is `renderedLongEdge`, given the
    /// image `analysis` was computed on.
    static func renderScale(for analysis: FaceAnalysis, renderedLongEdge: Int) -> CGFloat {
        let analysed = max(analysis.imageSize.width, analysis.imageSize.height)
        guard analysed > 0 else { return 1 }
        return CGFloat(renderedLongEdge) / analysed
    }
}
