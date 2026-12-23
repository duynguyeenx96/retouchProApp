import Foundation
import Metal
import RPCore
import Testing

@testable import RPEngine

/// The LUT of a preset on the GPU (docs/ADR-0048).
@Suite("Table node", .serialized)
struct TableRenderNodeTests {

    private func render(_ pixels: [Float], width: Int, _ state: EditState) throws -> [Float] {
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let context = try MetalContext()
        let height = pixels.count / 4 / width
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        let source = try #require(context.device.makeTexture(descriptor: descriptor))
        let destination = try SpikeTextureIO.makeTexture(
            width: width, height: height, device: context.device, pixelFormat: .rgba32Float,
            usage: [.shaderRead, .shaderWrite])
        source.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels,
            bytesPerRow: width * 16)
        let node = try TableRenderNode(context: context)
        let request = RenderRequest(editState: state)
        #expect(node.isActive(for: request))
        let buffer = try #require(context.commandQueue.makeCommandBuffer())
        try node.encode(into: buffer, source: source, destination: destination, request: request)
        buffer.commit()
        buffer.waitUntilCompleted()
        return try SpikeS3Support.readFloat32(destination, queue: context.commandQueue)
    }

    @Test("The shader gives what the table says, mixed by the preset's strength",
        arguments: [100.0, 40.0], [2, 16, 33])
    func matchesTable(amount: Double, size: Int) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("luts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        // Nothing smooth about it: every corner of every cell counts.
        let table = try ColorTable(
            size: size, low: SIMD3(repeating: 0), high: SIMD3(1, 1.5, 1),
            values: (0..<size * size * size * 3).map { _ in Float.random(in: 0...1) })
        let id = try ColorTables.save(table, in: root)
        ColorTables.register(root)
        var state = EditState()
        state.setLook(
            Preset(name: "T", sections: ["color": EditSection(colorTable: id)]), amount: amount)

        var pixels = (0..<64 * 32 * 4).map { _ in Float.random(in: -0.1...1.1) }
        for i in 0..<64 { // greys, and equal parts
            for c in 0..<3 { pixels[i * 4 + c] = Float(i) / 63 }
        }
        let result = try render(pixels, width: 64, state)
        let strength = Float(amount / 100)
        var worst: Float = 0
        for i in 0..<64 * 32 {
            let input = SIMD3(pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2])
            let wanted = input + (table.color(for: input) - input) * strength
            for c in 0..<3 { worst = max(worst, abs(result[i * 4 + c] - wanted[c])) }
            #expect(result[i * 4 + 3] == pixels[i * 4 + 3])
        }
        #expect(worst < 2e-4, "\(worst)")
    }

    @Test("A table that is not on this Mac leaves the photo as it is")
    func missing() throws {
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let node = try TableRenderNode(context: MetalContext())
        var state = EditState()
        #expect(!node.isActive(for: RenderRequest(editState: state)))
        state.setLook(
            Preset(
                name: "T",
                sections: ["color": EditSection(colorTable: String(repeating: "0", count: 32))]))
        #expect(!node.isActive(for: RenderRequest(editState: state)))
    }
}
