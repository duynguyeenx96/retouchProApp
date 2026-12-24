import CoreGraphics
import Foundation
import Metal
import RPCore
import Testing

@testable import RPEngine

/// Phase 5 M1 — "Tẩy vết" spot healing (docs/ADR-0028).
///
/// Same arrangement as ADR-0011's groups: a `Double` reference written from the
/// spec (`BlemishHealReference`), a golden PSNR bar of 45 dB, identity when
/// there is nothing to do, bit-exact outside the region the node may touch —
/// plus the thing PSNR cannot say: that the blob is actually *gone* and that
/// the fill carries texture rather than a flat smear.
///
/// Every GPU test prints its number, so a run where `MetalContext.shared` is
/// `nil` (a shader compile error — the ADR-0024 lesson) is visible as missing
/// lines rather than as a quiet green.
@Suite("Phase 5 blemish heal", .serialized)
struct BlemishHealRenderNodeTests {
    static let width = BlemishHealReference.width
    static let height = BlemishHealReference.height

    static func state(_ spots: [BlemishSpot]) -> EditState {
        var state = EditState()
        BlemishSpots.write(spots, into: &state)
        return state
    }

    static func run(
        _ node: BlemishHealRenderNode, context: MetalContext, source: [Float],
        spots: [BlemishSpot], width: Int = width, height: Int = height
    ) throws -> [Float] {
        let src = try SpikeTextureIO.makeTexture(
            fromFloatPixels: source, width: width, height: height, device: context.device,
            usage: [.shaderRead, .shaderWrite])
        let dst = try SpikeTextureIO.makeTexture(
            width: width, height: height, device: context.device, pixelFormat: .rgba32Float,
            usage: [.shaderRead, .shaderWrite])
        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
            throw MetalContext.Failure.noCommandQueue
        }
        try node.encode(
            into: commandBuffer, source: src, destination: dst,
            request: RenderRequest(editState: state(spots)))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return try RenderGraph.readFloat32(dst, queue: context.commandQueue)
    }

    // MARK: - Layout and storage (no GPU)

    @Test("The shader structs have the layout BlemishShaders.metal declares")
    func structLayout() {
        #expect(MemoryLayout<BlemishSpotGPU>.stride == 16)
        #expect(MemoryLayout<BlemishParams>.stride == 16)
        #expect(BlemishHealRenderNode.directions.count == 96)
    }

    @Test("Spots round-trip through perImage and never reach a preset")
    func storage() throws {
        let spots = [
            BlemishSpot(x: 0.25, y: 0.5, radius: 0.01), BlemishSpot(x: 0.7, y: 0.1, radius: 0.02),
        ]
        var state = EditState()
        state.setSlider("smooth", in: EditState.SectionKey.skin, to: 40)
        BlemishSpots.write(spots, into: &state)
        #expect(BlemishSpots.read(state) == spots)

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(EditState.self, from: data)
        #expect(BlemishSpots.read(decoded) == spots)

        let preset = Preset(name: "p", from: state)
        #expect(preset.sections[EditState.SectionKey.skin] != nil)
        let applied = EditState().applying(preset, mode: .replace)
        #expect(BlemishSpots.read(applied).isEmpty)

        BlemishSpots.write([], into: &state)
        #expect(state.perImage[BlemishSpots.key] == nil)
    }

    @Test("A click on a spot removes it, anywhere else adds one")
    func toggling() throws {
        let first = try #require(
            BlemishSpots.toggling(at: CGPoint(x: 0.3, y: 0.3), radius: 0.01, in: []))
        #expect(first == [BlemishSpot(x: 0.3, y: 0.3, radius: 0.01)])
        let second = try #require(
            BlemishSpots.toggling(at: CGPoint(x: 0.5, y: 0.3), radius: 0.01, in: first))
        #expect(second.count == 2)
        let removed = try #require(
            BlemishSpots.toggling(at: CGPoint(x: 0.305, y: 0.302), radius: 0.02, in: second))
        #expect(removed == [BlemishSpot(x: 0.5, y: 0.3, radius: 0.01)])
        // Clamped radius.
        let tiny = try #require(
            BlemishSpots.toggling(at: CGPoint(x: 0.9, y: 0.9), radius: 0, in: []))
        #expect(tiny[0].radius == BlemishSpots.radiusRange.lowerBound)
    }

    @Test("Garbage in the JSON is skipped, not fatal")
    func tolerantRead() {
        var state = EditState()
        state.perImage[BlemishSpots.key] = .array([
            .string("x"), .object(["x": .double(0.1), "y": .double(0.2), "r": .double(0.01)]),
            .object(["x": .double(0.1)]), .object(["x": .double(0.1), "y": .double(0.2), "r": .int(-1)]),
        ])
        #expect(BlemishSpots.read(state) == [BlemishSpot(x: 0.1, y: 0.2, radius: 0.01)])
    }

    // MARK: - Flag and graph

    @Test("The node refuses to build with its flag off, and the graph leaves it out")
    func flagGates() throws {
        guard let context = SpikeS3Support.context else { return }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = false
            #expect(throws: RPEngineFeatureDisabled.self) {
                _ = try BlemishHealRenderNode(context: context)
            }
            #expect(try RenderGraph.standard(context: context).nodes.isEmpty)
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let graph = try RenderGraph.standard(context: context)
            #expect(graph.nodes.map(\.name) == ["blemish", "retouch"])
            #expect(graph.nodes.first?.stage == .blemish)
            #expect(RenderStage.color < .blemish && .blemish < .skin)
            let empty = RenderRequest(editState: EditState())
            #expect(graph.activeNodes(for: empty).isEmpty)
            let one = RenderRequest(editState: Self.state(BlemishHealReference.spots))
            #expect(graph.activeNodes(for: one).map(\.name) == ["blemish"])
        }
    }

    // MARK: - GPU

    @Test("Empty list: identity (graph passthrough) and bit-exact")
    func identityWhenEmpty() throws {
        guard let context = SpikeS3Support.context else { return }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let source = BlemishHealReference.skin()
            let graph = try RenderGraph(context: context, nodes: [BlemishHealRenderNode(context: context)])
            let result = try graph.renderPixels(
                source, width: Self.width, height: Self.height,
                request: RenderRequest(editState: EditState()))
            #expect(result.report.isPassthrough)
            #expect(result.pixels == source)
            let node = try BlemishHealRenderNode(context: context)
            let direct = try Self.run(node, context: context, source: source, spots: [])
            #expect(direct == source)
            print("P5 blemish identity: passthrough=\(result.report.isPassthrough), bit-exact=\(direct == source)")
        }
    }

    @Test("GPU matches the Double reference ≥ 45 dB; outside every disk is bit-exact")
    func golden() throws {
        guard let context = SpikeS3Support.context else { return }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let source = BlemishHealReference.skin()
            let spots = BlemishHealReference.spots
            let node = try BlemishHealRenderNode(context: context)
            let output = try Self.run(node, context: context, source: source, spots: spots)
            let reference = BlemishHealReference.render(
                source, width: Self.width, height: Self.height, spots: spots)

            let gpuChoices = try #require(node.debugChoices())
            let choices = gpuChoices.map {
                BlemishHealReference.Choice(
                    offsetX: Int($0.x), offsetY: Int($0.y), candidate: Int($0.z))
            }
            print("P5 blemish donor choice GPU=\(choices) reference=\(reference.choices)")
            #expect(choices == reference.choices)

            let inside = BlemishHealReference.insideAnySpot(spots, width: Self.width, height: Self.height)
            var insideA: [Float] = []
            var insideB: [Float] = []
            var outsideChanged = 0
            for i in 0..<(Self.width * Self.height) {
                if inside[i] {
                    insideA += Array(output[(i * 4)..<(i * 4 + 4)])
                    insideB += Array(reference.pixels[(i * 4)..<(i * 4 + 4)])
                } else if Array(output[(i * 4)..<(i * 4 + 4)]) != Array(source[(i * 4)..<(i * 4 + 4)]) {
                    outsideChanged += 1
                }
            }
            let psnrInside = SpikeTextureIO.psnr(insideB, insideA)
            let psnrFrame = SpikeTextureIO.psnr(reference.pixels, output)
            let worst = SpikeTextureIO.maxAbsoluteDifference(reference.pixels, output)
            print(
                "P5 blemish golden: PSNR inside spots = \(psnrInside) dB, whole frame = \(psnrFrame) dB, "
                    + "max abs diff = \(worst), pixels in spots = \(insideA.count / 4), "
                    + "pixels changed outside = \(outsideChanged)")
            #expect(psnrInside >= 45)
            #expect(outsideChanged == 0)
        }
    }

    /// docs/ADR-0052
    @Test("At an outline only the skin is healed, from skin, and the wall behind stays")
    func outline() throws {
        guard let context = SpikeS3Support.context else { return }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let wall = SIMD3<Float>(0.61, 0.87, 0.93)
            let clean = BlemishHealReference.skin(withBlob: false)
            // Skin from x = 66, with a pixel that is half of each; the spot is centred on 70.
            func scene(_ skin: [Float]) -> [Float] {
                var px = skin
                for y in 0..<Self.height {
                    for x in 0...66 {
                        let i = (y * Self.width + x) * 4
                        for c in 0..<3 { px[i + c] = x < 66 ? wall[c] : (px[i + c] + wall[c]) / 2 }
                    }
                }
                return SpikeTextureIO.float16ToFloat32(SpikeTextureIO.float32ToFloat16(px))
            }
            let source = scene(BlemishHealReference.skin())
            let wanted = scene(clean)
            let spots = [BlemishHealReference.spots[0]]
            let node = try BlemishHealRenderNode(context: context)
            let output = try Self.run(node, context: context, source: source, spots: spots)
            let reference = BlemishHealReference.render(
                source, width: Self.width, height: Self.height, spots: spots)
            #expect(SpikeTextureIO.maxAbsoluteDifference(reference.pixels, output) < 0.01)

            var (before, after) = (0.0, 0.0)
            for y in 52..<68 {
                for x in 58..<82 {
                    let i = (y * Self.width + x) * 4
                    if x < 66 {
                        #expect(Array(output[i..<i + 4]) == Array(source[i..<i + 4]), "\(x) \(y)")
                    }
                    for c in 0..<3 {
                        before = max(before, Double(abs(source[i + c] - wanted[i + c])))
                        after = max(after, Double(abs(output[i + c] - wanted[i + c])))
                    }
                }
            }
            print("P5 blemish outline: worst before \(before), after \(after)")
            #expect(after < 0.4 * before)
        }
    }

    @Test("A dark red blob on skin-like texture loses its contrast and keeps texture")
    func removesTheBlob() throws {
        guard let context = SpikeS3Support.context else { return }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let source = BlemishHealReference.skin()
            let clean = BlemishHealReference.skin(withBlob: false)
            let node = try BlemishHealRenderNode(context: context)
            let output = try Self.run(
                node, context: context, source: source, spots: [BlemishHealReference.spots[0]])
            let numbers = Self.blobNumbers(source: source, output: output, clean: clean)
            print(
                "P5 blemish blob: luma contrast before = \(numbers.before), after = \(numbers.after), "
                    + "redness (R-G) contrast before = \(numbers.rednessBefore), after = \(numbers.rednessAfter), "
                    + "core high-pass std after = \(numbers.textureAfter) vs clean skin \(numbers.textureClean), "
                    + "RMS vs blob-free skin in core = \(numbers.rmsVsClean)")
            #expect(abs(numbers.after) < 0.15 * abs(numbers.before))
            #expect(abs(numbers.rednessAfter) < 0.15 * abs(numbers.rednessBefore))
            #expect(numbers.textureAfter > 0.5 * numbers.textureClean)
        }
    }

    struct BlobNumbers {
        var before: Double
        var after: Double
        var rednessBefore: Double
        var rednessAfter: Double
        var textureAfter: Double
        var textureClean: Double
        var rmsVsClean: Double
    }

    /// Core = within 4 px of the blob centre, annulus = 13…18 px (outside the
    /// 11 px spot, untouched). Contrast = mean(core) − mean(annulus).
    static func blobNumbers(source: [Float], output: [Float], clean: [Float]) -> BlobNumbers {
        let c = BlemishHealReference.blobCenter
        var core: [Int] = []
        var ring: [Int] = []
        var wideCore: [Int] = []
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x) + 0.5 - c.x
                let dy = Double(y) + 0.5 - c.y
                let d = (dx * dx + dy * dy).squareRoot()
                if d < 4 { core.append(y * width + x) }
                if d < 6 { wideCore.append(y * width + x) }
                if d >= 13 && d < 18 { ring.append(y * width + x) }
            }
        }
        func mean(_ px: [Float], _ idx: [Int], _ f: ([Float], Int) -> Double) -> Double {
            idx.map { f(px, $0) }.reduce(0, +) / Double(idx.count)
        }
        let luma = BlemishHealReference.luma
        let redness: ([Float], Int) -> Double = { px, i in Double(px[i * 4]) - Double(px[i * 4 + 1]) }
        func highPassStd(_ px: [Float], _ idx: [Int]) -> Double {
            let values = idx.map { i -> Double in
                let x = i % width
                let y = i / width
                var sum = 0.0
                var n = 0.0
                for yy in max(0, y - 2)...min(height - 1, y + 2) {
                    for xx in max(0, x - 2)...min(width - 1, x + 2) {
                        sum += luma(px, yy * width + xx)
                        n += 1
                    }
                }
                return luma(px, i) - sum / n
            }
            let m = values.reduce(0, +) / Double(values.count)
            return (values.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(values.count)).squareRoot()
        }
        var rms = 0.0
        for i in wideCore { rms += pow(luma(output, i) - luma(clean, i), 2) }
        return BlobNumbers(
            before: mean(source, core, luma) - mean(source, ring, luma),
            after: mean(output, core, luma) - mean(output, ring, luma),
            rednessBefore: mean(source, core, redness) - mean(source, ring, redness),
            rednessAfter: mean(output, core, redness) - mean(output, ring, redness),
            textureAfter: highPassStd(output, wideCore),
            textureClean: highPassStd(clean, wideCore),
            rmsVsClean: (rms / Double(wideCore.count)).squareRoot())
    }

    @Test("Files the node's numbers under Research/bench (golden, blob, ms/frame)")
    func bench() throws {
        guard let context = SpikeS3Support.context else {
            print("RPBENCH-P5BLEMISH-SKIP no Metal device")
            return
        }
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.blemishHeal = true
            defer { RPEngineFeatureFlags.blemishHeal = false }
            let node = try BlemishHealRenderNode(context: context)
            var speed: [String: Any] = [:]
            // 20 spots of ~0.6 % of the long side scattered over the frame, at
            // the preview size and at a 24 MP export size.
            let spots = (0..<20).map { i -> BlemishSpot in
                BlemishSpot(
                    x: 0.1 + 0.8 * Double(i % 5) / 4, y: 0.1 + 0.45 * Double(i / 5) / 3,
                    radius: 0.006)
            }
            for (label, w, h) in [("preview_2048x1365", 2048, 1365), ("export_6000x4000", 6000, 4000)] {
                let src = try SpikeTextureIO.makeTexture(
                    width: w, height: h, device: context.device, pixelFormat: .rgba16Float,
                    usage: [.shaderRead, .shaderWrite])
                let dst = try SpikeTextureIO.makeTexture(
                    width: w, height: h, device: context.device, pixelFormat: .rgba16Float,
                    usage: [.shaderRead, .shaderWrite])
                var gpu: [Double] = []
                for run in 0..<8 {
                    guard let cb = context.commandQueue.makeCommandBuffer() else { continue }
                    try node.encode(
                        into: cb, source: src, destination: dst,
                        request: RenderRequest(editState: Self.state(spots)))
                    cb.commit()
                    cb.waitUntilCompleted()
                    if run > 0 { gpu.append((cb.gpuEndTime - cb.gpuStartTime) * 1000) }
                }
                gpu.sort()
                speed[label] = ["spots": spots.count, "gpu_median_ms": gpu[gpu.count / 2]]
            }

            let source = BlemishHealReference.skin()
            let output = try Self.run(node, context: context, source: source, spots: BlemishHealReference.spots)
            let reference = BlemishHealReference.render(
                source, width: Self.width, height: Self.height, spots: BlemishHealReference.spots)
            let inside = BlemishHealReference.insideAnySpot(
                BlemishHealReference.spots, width: Self.width, height: Self.height)
            var a: [Float] = []
            var b: [Float] = []
            for i in inside.indices where inside[i] {
                a += Array(output[(i * 4)..<(i * 4 + 4)])
                b += Array(reference.pixels[(i * 4)..<(i * 4 + 4)])
            }
            let blobOut = try Self.run(
                node, context: context, source: source, spots: [BlemishHealReference.spots[0]])
            let blob = Self.blobNumbers(
                source: source, output: blobOut, clean: BlemishHealReference.skin(withBlob: false))

            let report: [String: Any] = [
                "suite": "Phase 5 M1 BlemishHealRenderNode (Tẩy vết)",
                "date": ISO8601DateFormatter().string(from: Date()),
                "metal_device": context.device.name,
                "environment": "macOS host",
                "is_real_device": false,
                "fixture": "synthetic skin \(Self.width)x\(Self.height), dark red Gaussian blob sigma 3.5 px, spots r=11 px and r=8 px",
                "golden": [
                    "psnr_inside_spots_db": SpikeTextureIO.psnr(b, a),
                    "psnr_whole_frame_db": SpikeTextureIO.psnr(reference.pixels, output),
                    "max_abs_diff": SpikeTextureIO.maxAbsoluteDifference(reference.pixels, output),
                    "bar_db": 45,
                ],
                "blob": [
                    "luma_contrast_before": blob.before, "luma_contrast_after": blob.after,
                    "redness_contrast_before": blob.rednessBefore,
                    "redness_contrast_after": blob.rednessAfter,
                    "core_highpass_std_after": blob.textureAfter,
                    "core_highpass_std_clean_skin": blob.textureClean,
                    "core_rms_vs_blob_free_skin": blob.rmsVsClean,
                ],
                "speed": speed,
            ]
            let data = try JSONSerialization.data(
                withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            print("RPBENCH-P5BLEMISH \(String(decoding: data, as: UTF8.self))")
            let repo = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let bench = repo.appendingPathComponent("Research/bench")
            if FileManager.default.fileExists(atPath: bench.path) {
                try? data.write(to: bench.appendingPathComponent("p5-blemish-heal-macos.json"))
            }
        }
    }
}
