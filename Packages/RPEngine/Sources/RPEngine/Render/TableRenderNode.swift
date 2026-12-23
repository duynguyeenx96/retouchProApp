import Metal
import RPCore

/// The LUT of a preset (docs/ADR-0048), after the preset's sliders.
public final class TableRenderNode: RenderNode, @unchecked Sendable {
    public let name = "table"
    public let stage = RenderStage.table

    private let context: MetalContext
    private let lock = NSLock()
    private var loaded: (id: String, table: ColorTable, texture: any MTLTexture)?

    struct Params {
        var low: SIMD3<Float>
        var high: SIMD3<Float>
        var size: UInt32
        var strength: Float
    }

    public init(context: MetalContext) throws {
        guard RPEngineFeatureFlags.colorSliders else {
            throw RPEngineFeatureDisabled(feature: "colorSliders")
        }
        self.context = context
        try prewarm()
    }

    public func prewarm() throws { _ = try context.computePipeline("rp_table") }

    public func isActive(for request: RenderRequest) -> Bool {
        guard let wanted = request.editState.lookTable else { return false }
        return load(wanted.id) != nil
    }

    public func releaseIntermediates() {
        lock.withLock { loaded = nil }
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        guard let wanted = request.editState.lookTable, let (table, texture) = load(wanted.id) else {
            throw RenderGraphError.sizeMismatch
        }
        var params = Params(
            low: table.low, high: table.high, size: UInt32(table.size),
            strength: Float(wanted.strength))
        try context.encodeEffect(
            "rp_table", [source, destination, texture], &params, width: source.width,
            height: source.height, into: commandBuffer)
    }

    private func load(_ id: String) -> (ColorTable, any MTLTexture)? {
        lock.lock()
        defer { lock.unlock() }
        if let loaded, loaded.id == id { return (loaded.table, loaded.texture) }
        guard let table = ColorTables.table(id) else { return nil }
        let n = table.size
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba32Float
        (descriptor.width, descriptor.height, descriptor.depth) = (n, n, n)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = context.device.makeTexture(descriptor: descriptor) else { return nil }
        var texels = [Float](repeating: 1, count: n * n * n * 4)
        for i in 0..<n * n * n {
            for c in 0..<3 { texels[i * 4 + c] = table.values[i * 3 + c] }
        }
        texture.replace(
            region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: texels,
            bytesPerRow: n * 16, bytesPerImage: n * n * 16)
        loaded = (id, table, texture)
        return (table, texture)
    }
}
