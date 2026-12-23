import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

@Suite("Clicks on a reshaped face", .serialized)
struct WarpPointMapTests {
    private let size = CGSize(width: 1600, height: 1200)
    private let face = SyntheticFaceMesh.renderInput(
        width: 500, centre: CGPoint(x: 800, y: 600), rotation: 0.1)

    @Test("A point goes to where the picture shows it, and comes back")
    func roundTrip() throws {
        let request = WarpRenderNodeTests.request(
            FaceSliders(slim: 100, chin: 100, eyeSize: 100), faces: [face])
        let map = try #require(WarpRenderNode.pointMap(for: request, imageSize: size))
        var furthest = 0.0
        for index in stride(from: 0, to: face.landmarks.count, by: 7) {
            let point = face.landmarks[index]
            let shown = map.edited(point)
            let back = map.original(shown)
            furthest = max(furthest, hypot(shown.x - point.x, shown.y - point.y))
            #expect(hypot(back.x - point.x, back.y - point.y) < 0.1)
        }
        #expect(furthest > 5, "the sliders move the face at all")
        #expect(
            WarpRenderNode.pointMap(
                for: WarpRenderNodeTests.request(FaceSliders(), faces: [face]), imageSize: size)
                == nil)
    }

    /// The map against the pixels: a dot painted on the original is drawn where
    /// `edited` says.
    @Test("The map agrees with what the GPU draws")
    func matchesRender() throws {
        guard let context = SpikeS3Support.context else { return }
        let flags = RPEngineTestFlags.enterWarpRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableWarpRenderGraph() } }
        let request = WarpRenderNodeTests.request(FaceSliders(slim: 100), faces: [face])
        let map = try #require(WarpRenderNode.pointMap(for: request, imageSize: size))
        // The oval point that moves most.
        let dot = try #require(
            face.landmarks.max {
                func moved(_ p: CGPoint) -> Double {
                    let q = map.edited(p)
                    return hypot(q.x - p.x, q.y - p.y)
                }
                return moved($0) < moved($1)
            })
        let (w, h) = (Int(size.width), Int(size.height))
        var pixels = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w
            where hypot(Double(x) + 0.5 - dot.x, Double(y) + 0.5 - dot.y) < 5 {
                pixels[(y * w + x) * 4] = 1
            }
        }
        let source = try SpikeTextureIO.makeTexture(
            fromFloatPixels: pixels, width: w, height: h, device: context.device,
            usage: [.shaderRead, .shaderWrite])
        let destination = try SpikeTextureIO.makeTexture(
            width: w, height: h, device: context.device, pixelFormat: .rgba32Float,
            usage: [.shaderRead, .renderTarget])
        let buffer = try #require(context.commandQueue.makeCommandBuffer())
        try WarpRenderNode(context: context).encode(
            into: buffer, source: source, destination: destination, request: request)
        buffer.commit()
        buffer.waitUntilCompleted()
        let out = try RenderGraph.readFloat32(destination, queue: context.commandQueue)
        var (sum, sx, sy) = (0.0, 0.0, 0.0)
        for y in 0..<h {
            for x in 0..<w {
                let v = Double(out[(y * w + x) * 4])
                sum += v
                sx += v * (Double(x) + 0.5)
                sy += v * (Double(y) + 0.5)
            }
        }
        let shown = map.edited(dot)
        #expect(hypot(shown.x - dot.x, shown.y - dot.y) > 5)
        #expect(hypot(sx / sum - shown.x, sy / sum - shown.y) < 0.5)
    }
}
