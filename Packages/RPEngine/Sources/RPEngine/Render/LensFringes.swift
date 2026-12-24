import CoreGraphics
import Foundation
import Metal
import RPCore

/// How much of a photo is coloured fringe (docs/ADR-0057), as `LensRenderNode` would
/// take it out. In ten-thousandths of the frame.
public struct LensFringes: Sendable, Equatable {
    public var purple: Double
    public var green: Double

    public init(purple: Double, green: Double) {
        self.purple = purple
        self.green = green
    }

    /// Must match `kRPFringeTile`.
    private static let tile = 32
    /// A few pixels in a tile are noise and glitter; a fringe is a line through it.
    private static let leastOfTile = 0.004
    /// Where the colour is also a thing's own, as in leaves and blossom, a thin part of
    /// it looks like a fringe.
    private static let mostOwnColour = 0.03

    /// - Parameters:
    ///   - image: the untouched photo at canvas size.
    ///   - profile: the correction it will be shown with, whose shift of the colours
    ///     already removes some of the fringes.
    public static func measure(
        _ image: CGImage, profile: LensProfile?, context: MetalContext
    ) throws -> LensFringes {
        let read = try SpikeTextureIO.floatPixels(of: image, space: .sRGBEncoded)
        let source = try SpikeTextureIO.makeTexture(
            fromFloatPixels: read.pixels, width: read.width, height: read.height,
            device: context.device)
        let across = read.width / tile
        let tiles = across * (read.height / tile)
        guard tiles > 0 else { return LensFringes(purple: 0, green: 0) }
        let length = tiles * 4 * MemoryLayout<UInt32>.stride
        guard let counts = context.device.makeBuffer(length: length, options: .storageModeShared)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: length) }
        guard let commands = context.commandQueue.makeCommandBuffer() else {
            throw RAWDeveloper.Failure.renderFailed
        }
        var params = LensRenderNode.Params(
            size: SIMD2(UInt32(read.width), UInt32(read.height)), purple: 0, green: 0, vignette: 0,
            falloffPower: 1, reach: LensRenderNode.reach(in: source),
            shiftsColours: profile == nil ? 0 : 1)
        try context.encodeEffect(
            "rp_lens_fringes", [source], &params,
            buffers: [try LensRenderNode.shifts(of: profile, context: context), counts],
            width: read.width, height: read.height, into: commands)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }

        let found = UnsafeBufferPointer(
            start: counts.contents().assumingMemoryBound(to: UInt32.self), count: tiles * 4)
        let area = Double(tile * tile)
        func share(_ first: Int) -> Double {
            var sum = 0.0
            for index in 0..<tiles {
                let fringe = Double(found[index * 4 + first]) / area
                let own = Double(found[index * 4 + first + 1]) / area
                if fringe > leastOfTile, own < mostOwnColour { sum += fringe }
            }
            return sum / Double(tiles) * 10_000
        }
        return LensFringes(purple: share(0), green: share(2))
    }
}
