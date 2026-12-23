import CoreGraphics
import Metal
import RPCore

/// Cuts a rendered photo down to its crop, turned and straightened
/// (docs/ADR-0031). Runs after the graph, so every retouch works on the whole
/// photo and none of its coordinates know about the crop.
enum CropPass {
    struct Params {
        var matrix: SIMD4<Float>
        var offset: SIMD2<Float>
        var exact: UInt32
    }

    static func render(
        _ source: any MTLTexture, crop: PhotoCrop, context: MetalContext
    ) throws -> any MTLTexture {
        let frame = CropFrame.cropped(
            crop, imageSize: CGSize(width: source.width, height: source.height))
        let destination = try SpikeTextureIO.makeTexture(
            width: Int(frame.size.width), height: Int(frame.size.height), device: context.device,
            pixelFormat: source.pixelFormat, usage: [.shaderRead, .shaderWrite, .renderTarget])
        let pipeline = try context.computePipeline("rp_crop")
        guard let commandBuffer = context.commandQueue.makeCommandBuffer(),
            let encoder = commandBuffer.makeComputeCommandEncoder()
        else { throw MetalContext.Failure.noCommandQueue }
        let t = frame.toImage
        var params = Params(
            matrix: SIMD4(Float(t.a), Float(t.b), Float(t.c), Float(t.d)),
            offset: SIMD2(Float(t.tx), Float(t.ty)), exact: frame.isPixelExact ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        let dispatch = MetalContext.threadgroups(
            forWidth: destination.width, height: destination.height, pipeline: pipeline)
        encoder.dispatchThreadgroups(
            dispatch.threadgroups, threadsPerThreadgroup: dispatch.threadsPerThreadgroup)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw error }
        return destination
    }
}
