import CoreGraphics
import Foundation
import Metal
import RPCore
import simd

/// Lays the fills over the photo before anything else sees it (docs/ADR-0066), so colour,
/// masks and retouching treat them as they treat the rest.
public final class EraseRenderNode: RenderNode, @unchecked Sendable {
    public let name = "erase"
    public let stage = RenderStage.erase

    private let context: MetalContext
    private let lock = NSLock()
    private var uploaded: (fills: [EraseFill], texture: any MTLTexture)?
    /// What the photo's development does to the fills' colours, and for which picture.
    private var matched: (fills: [EraseFill], version: Int, colours: [simd_float3x3])?

    struct Params {
        var origin: SIMD2<Float>
        var extent: SIMD2<Float>
        var red: SIMD4<Float>
        var green: SIMD4<Float>
        var blue: SIMD4<Float>
        var grain: Float
        /// Of the texture to read, for pictures smaller than the fill.
        var level: Float
        var unused: SIMD2<Float> = .zero
    }

    public init(context: MetalContext) throws {
        self.context = context
        try prewarm()
    }

    public func prewarm() throws { _ = try context.computePipeline("rp_erase") }

    public func isActive(for request: RenderRequest) -> Bool { !request.fills.isEmpty }

    public func releaseIntermediates() {
        lock.withLock {
            uploaded = nil
            matched = nil
        }
    }

    public func encode(
        into commandBuffer: any MTLCommandBuffer, source: any MTLTexture,
        destination: any MTLTexture, request: RenderRequest
    ) throws {
        let fills = request.fills
        guard !fills.isEmpty else {
            return try RenderGraph.encodeCopy(
                into: commandBuffer, context: context, source: source, destination: destination)
        }
        let texture = try upload(fills)
        let colours = try colours(of: fills, in: source, request: request)
        let scale = zip(fills, colours).map { fill, colour in
            (fill, colour, Double(source.width) * fill.frame.width / Double(fill.side))
        }
        let params = scale.map { fill, colour, scale in
            let rows = colour.transpose
            return Params(
                origin: SIMD2(Float(fill.frame.minX), Float(fill.frame.minY)),
                extent: SIMD2(Float(fill.frame.width), Float(fill.frame.height)),
                red: SIMD4(rows.columns.0, 0), green: SIMD4(rows.columns.1, 0),
                blue: SIMD4(rows.columns.2, 0),
                // Shrinking a photo averages its noise away.
                grain: Float(fill.grain * min(1, Double(source.width) / max(1, fill.fileWidth))),
                level: Float(max(0, -log2(max(scale, 1e-3)))))
        }
        let pipeline = try context.computePipeline("rp_erase")
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(texture, index: 1)
        encoder.setTexture(destination, index: 2)
        params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var count = UInt32(params.count)
        encoder.setBytes(&count, length: 4, index: 1)
        let dispatch = MetalContext.threadgroups(
            forWidth: source.width, height: source.height, pipeline: pipeline)
        encoder.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        encoder.endEncoding()
    }

    private func upload(_ fills: [EraseFill]) throws -> any MTLTexture {
        if let uploaded = lock.withLock({ uploaded }), uploaded.fills == fills {
            return uploaded.texture
        }
        let side = fills[0].side
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: true)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = fills.count
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        guard let texture = context.device.makeTexture(descriptor: descriptor),
            let buffer = context.device.makeBuffer(
                length: side * side * 4 * fills.count, options: .storageModeShared),
            let commands = context.commandQueue.makeCommandBuffer(),
            let blit = commands.makeBlitCommandEncoder()
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: side * side * 4 * fills.count) }
        for (index, fill) in fills.enumerated() where fill.side == side {
            let offset = index * side * side * 4
            fill.pixels.withUnsafeBytes {
                buffer.contents().advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
            }
            blit.copy(
                from: buffer, sourceOffset: offset, sourceBytesPerRow: side * 4,
                sourceBytesPerImage: side * side * 4,
                sourceSize: MTLSize(width: side, height: side, depth: 1), to: texture,
                destinationSlice: index, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        lock.withLock { uploaded = (fills, texture) }
        return texture
    }

    // MARK: - Colour

    /// A RAW photo's exposure and white balance are made before the graph (docs/ADR-0033);
    /// the fills were made from the photo without them.
    private func colours(
        of fills: [EraseFill], in source: any MTLTexture, request: RenderRequest
    ) throws -> [simd_float3x3] {
        guard request.isDeveloped else {
            return Array(repeating: matrix_identity_float3x3, count: fills.count)
        }
        if let matched = lock.withLock({ matched }), matched.fills == fills,
            matched.version == request.sourceVersion, request.quality == .preview
        {
            return matched.colours
        }
        let colours = try fills.map { fill -> simd_float3x3 in
            let samples = try samples(of: fill, in: source)
            return Self.change(from: samples.before, to: samples.after)
        }
        if let version = request.sourceVersion {
            lock.withLock { matched = (fills, version, colours) }
        }
        return colours
    }

    /// The photo around the hole, as the fill has it and as `source` does, in linear light.
    private func samples(
        of fill: EraseFill, in source: any MTLTexture
    ) throws -> (before: [SIMD3<Float>], after: [SIMD3<Float>]) {
        let (width, height) = (source.width, source.height)
        let left = min(max(0, Int(fill.frame.minX * Double(width))), width - 1)
        let columns = max(1, min(width - left, Int(fill.frame.width * Double(width))))
        let rows = 96
        let bytesPerRow = columns * 8
        guard
            let buffer = context.device.makeBuffer(
                length: bytesPerRow * rows, options: .storageModeShared),
            let commands = context.commandQueue.makeCommandBuffer(),
            let blit = commands.makeBlitCommandEncoder()
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: bytesPerRow * rows) }
        func across(_ row: Int) -> Double { (Double(row) + 0.5) / Double(rows) }
        for row in 0..<rows {
            let y = Int((fill.frame.minY + across(row) * fill.frame.height) * Double(height))
            blit.copy(
                from: source, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: left, y: min(max(0, y), height - 1), z: 0),
                sourceSize: MTLSize(width: columns, height: 1, depth: 1), to: buffer,
                destinationOffset: row * bytesPerRow, destinationBytesPerRow: bytesPerRow,
                destinationBytesPerImage: bytesPerRow)
        }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let values = SpikeTextureIO.float16ToFloat32(
            Array(
                UnsafeBufferPointer(
                    start: buffer.contents().assumingMemoryBound(to: UInt16.self),
                    count: columns * rows * 4)))
        // Averages of 8 x 8 places: a pixel of one picture is not quite one of the other.
        let cells = 24
        var before = [SIMD3<Float>](repeating: .zero, count: cells * cells)
        var after = before
        var counts = [Float](repeating: 0, count: cells * cells)
        for row in 0..<rows {
            for step in 0..<(cells * 8) {
                let u = (Double(step) + 0.5) / Double(cells * 8)
                let x = min(fill.side - 1, Int(u * Double(fill.side)))
                let y = min(fill.side - 1, Int(across(row) * Double(fill.side)))
                let i = 4 * (y * fill.side + x)
                let cell = row * cells / rows * cells + step / 8
                guard fill.pixels[i + 3] == 0 else {
                    counts[cell] = -.infinity
                    continue
                }
                let j = 4 * (row * columns + min(columns - 1, Int(u * Double(columns))))
                before[cell] += Self.linear(
                    SIMD3(Float(fill.pixels[i]), Float(fill.pixels[i + 1]), Float(fill.pixels[i + 2])) / 255)
                after[cell] += Self.linear(SIMD3(values[j], values[j + 1], values[j + 2]))
                counts[cell] += 1
            }
        }
        var pairs: (before: [SIMD3<Float>], after: [SIMD3<Float>]) = ([], [])
        for cell in counts.indices where counts[cell] > 0 {
            let (a, b) = (before[cell] / counts[cell], after[cell] / counts[cell])
            // Burnt out on either side says nothing.
            guard a.max() < 0.95, b.max() < 0.95 else { continue }
            pairs.before.append(a)
            pairs.after.append(b)
        }
        return pairs
    }

    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ v: Float) -> Float {
            v <= 0.04045 ? max(v, 0) / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return SIMD3(one(c.x), one(c.y), one(c.z))
    }

    /// The matrix that takes one set of colours closest to the other. A grey wall alone
    /// cannot tell what happens to red, so it leans towards the same gain for each channel.
    static func change(from before: [SIMD3<Float>], to after: [SIMD3<Float>]) -> simd_float3x3 {
        guard before.count >= 8 else { return matrix_identity_float3x3 }
        var inputs = simd_double3x3(0)
        var outputs = simd_double3x3(0)
        var gain = SIMD3<Double>.zero
        var energy = SIMD3<Double>.zero
        for (a, b) in zip(before, after) {
            let (a, b) = (SIMD3<Double>(a), SIMD3<Double>(b))
            inputs += simd_double3x3(a * a.x, a * a.y, a * a.z)
            outputs += simd_double3x3(b * a.x, b * a.y, b * a.z)
            gain += a * b
            energy += a * a
        }
        guard energy.min() > 1e-6 else { return matrix_identity_float3x3 }
        let plain = simd_double3x3(diagonal: gain / energy)
        let lean = 0.02 * (inputs[0, 0] + inputs[1, 1] + inputs[2, 2]) / 3
        let found =
            (outputs + lean * plain)
            * (inputs + simd_double3x3(diagonal: SIMD3(repeating: lean))).inverse
        return simd_float3x3(
            SIMD3<Float>(found.columns.0), SIMD3<Float>(found.columns.1), SIMD3<Float>(found.columns.2))
    }
}
