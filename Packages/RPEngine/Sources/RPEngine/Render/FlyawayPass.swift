import CoreGraphics
import Foundation
import Metal

/// Takes single hairs off what is behind them, for a stroke of "Tóc con"
/// (docs/ADR-0060): thin lines on calm ground go, hair lying on hair stays. With
/// ``RetouchStroke/takesAll`` everything under the brush gives way to that ground.
///
/// The search runs on the part of the picture round the stroke, shrunk so that the
/// brush is at most ``workingRadius`` pixels, or enlarged to ``leastRadius``.
final class FlyawayPass: @unchecked Sendable {
    static let workingRadius = 48.0
    /// On the canvas a small brush is some ten pixels, and the disk that finds the lines
    /// was thinner than a hair: only its core went.
    static let leastRadius = 32.0
    /// How much of the brush a stroke's softness can take. The search already keeps to the
    /// hairs; a stroke soft from its middle out left them all as a shadow.
    static let softShare = 0.35
    /// The search looks as far as with a brush this wide, in long sides: a hair is no
    /// thinner because the brush is.
    static let narrowest = 0.006
    /// How far round the stroke, in brush radii.
    static let margin = 3.0
    /// Radii of the disks, in brush radii.
    static let lineRadius = 0.2
    static let nearRadius = 0.13
    static let bodyMargin = 0.15
    static func closing(_ takesAll: Bool) -> Double { takesAll ? 0.16 : 0.09 }
    static func opening(_ takesAll: Bool) -> Double { takesAll ? 0.34 : 0.9 }
    static let binCount = 512

    static let kernels = [
        "rp_fly_shrink", "rp_fly_soft", "rp_fly_squeeze", "rp_fly_lines", "rp_fly_count",
        "rp_fly_calm", "rp_fly_mark", "rp_fly_reach", "rp_fly_spread", "rp_fly_lone",
        "rp_fly_seed", "rp_fly_push", "rp_fly_pull", "rp_fly_settle", "rp_fly_apply",
    ]

    /// One stroke on a `width × height` picture.
    struct Plan {
        var params: FlyawayParams
        var line: [SIMD2<Float>]
        var ways: [SIMD2<Int32>]
        /// The brush of the search in the small picture.
        var radius: Double
    }

    static func plan(_ stroke: RetouchStroke, width: Int, height: Int) -> Plan? {
        let longSide = Double(max(width, height))
        let limits = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = stroke.radius * longSide
        let reach = max(stroke.radius, narrowest) * longSide
        let bounds = CGRect(
            x: stroke.bounds.minX * longSide, y: stroke.bounds.minY * longSide,
            width: stroke.bounds.width * longSide, height: stroke.bounds.height * longSide)
        let box = bounds.integral.intersection(limits)
        guard box.width >= 1, box.height >= 1 else { return nil }
        let area = bounds.insetBy(dx: -margin * reach, dy: -margin * reach).integral
            .intersection(limits)
        let shrink = min(max(1, leastRadius / reach), workingRadius / reach)
        let small = SIMD2(
            UInt32(max(1, (area.width * shrink).rounded())),
            UInt32(max(1, (area.height * shrink).rounded())))
        let step = SIMD2(Float(area.width) / Float(small.x), Float(area.height) / Float(small.y))
        var ways: [SIMD2<Int32>] = []
        for distance in [0.8, 1.4, 2.2] {
            for turn in 0..<8 {
                let angle = Double(turn) * .pi / 4 + 0.3
                ways.append(
                    SIMD2(
                        Int32((distance * reach * cos(angle)).rounded()),
                        Int32((distance * reach * sin(angle)).rounded())))
            }
        }
        return Plan(
            params: FlyawayParams(
                size: SIMD2(UInt32(width), UInt32(height)),
                origin: SIMD2(UInt32(area.minX), UInt32(area.minY)),
                area: SIMD2(UInt32(area.width), UInt32(area.height)), small: small,
                box: SIMD2(UInt32(box.minX), UInt32(box.minY)),
                boxSize: SIMD2(UInt32(box.width), UInt32(box.height)), step: step,
                taps: UInt32(max(1, (1 / shrink).rounded(.up))),
                pointCount: UInt32(stroke.points.count), radius: Float(radius),
                feather: Float(softShare * stroke.feather), opacity: Float(stroke.opacity),
                takesAll: stroke.takesAll ? 1 : 0),
            line: stroke.points.map { SIMD2(Float($0.x * longSide), Float($0.y * longSide)) },
            ways: ways, radius: reach * shrink)
    }

    private let context: MetalContext
    private let lock = NSLock()
    private var bins: (any MTLBuffer)?

    init(context: MetalContext) { self.context = context }

    func prewarm() throws {
        for kernel in Self.kernels { _ = try context.computePipeline(kernel) }
    }

    func encode(
        _ plan: Plan, into commandBuffer: any MTLCommandBuffer, picture: any MTLTexture,
        patch: any MTLTexture
    ) throws {
        let (width, height) = (Int(plan.params.small.x), Int(plan.params.small.y))
        func texture(_ format: MTLPixelFormat = .rgba16Float) throws -> any MTLTexture {
            try SpikeTextureIO.makeTexture(
                width: width, height: height, device: context.device, pixelFormat: format,
                usage: [.shaderRead, .shaderWrite])
        }
        let (small, soft, low, high) = (try texture(), try texture(), try texture(), try texture())
        let (areas, made) = (try texture(.rg8Unorm), try texture())
        let (marks, body, near, lone) = (
            try texture(.r8Unorm), try texture(.r8Unorm), try texture(.r8Unorm),
            try texture(.r8Unorm)
        )
        let faint = try texture(.r8Unorm)
        let (reach, spare) = (try texture(.r16Float), try texture(.rg8Unorm))
        let (bright, dark) = (try texture(), try texture())
        let (lifted, sunk) = (try texture(), try texture())
        let seeds = try levels(width: width, height: height)
        let fills = try levels(width: width, height: height)
        let bins = try histogram()
        guard
            let least = context.device.makeBuffer(length: 8, options: .storageModePrivate),
            let line = context.device.makeBuffer(
                bytes: plan.line, length: MemoryLayout<SIMD2<Float>>.stride * plan.line.count,
                options: .storageModeShared),
            let compute = commandBuffer.makeComputeCommandEncoder()
        else { throw MetalContext.Failure.noCommandQueue }
        defer { compute.endEncoding() }
        var params = plan.params

        func dispatch(_ kernel: String, _ bound: [any MTLTexture], _ width: Int, _ height: Int)
            throws
        {
            let pipeline = try context.computePipeline(kernel)
            compute.setComputePipelineState(pipeline)
            for (index, texture) in bound.enumerated() { compute.setTexture(texture, index: index) }
            let size = MetalContext.threadgroups(
                forWidth: width, height: height, pipeline: pipeline)
            compute.dispatchThreadgroups(
                size.threadgroups, threadsPerThreadgroup: size.threadsPerThreadgroup)
        }
        func run(_ kernel: String, _ bound: [any MTLTexture], disk: FlyawayDisk? = nil) throws {
            compute.setBytes(&params, length: MemoryLayout<FlyawayParams>.stride, index: 0)
            compute.setBuffer(bins, offset: 0, index: 1)
            compute.setBuffer(least, offset: 0, index: 2)
            if var disk {
                compute.setBytes(&disk, length: MemoryLayout<FlyawayDisk>.stride, index: 3)
            }
            try dispatch(kernel, bound, width, height)
        }
        /// `share` of the brush, at least a pixel.
        func grow(_ from: any MTLTexture, _ to: any MTLTexture, _ share: Double, shrinks: Bool)
            throws
        {
            let disk = FlyawayDisk(
                radius: Float(max(1, share * plan.radius)), shrinks: shrinks ? 1 : 0)
            try run("rp_fly_reach", [from, reach], disk: disk)
            try run("rp_fly_spread", [reach, to], disk: disk)
        }

        let takesAll = plan.params.takesAll != 0
        let thin = FlyawayDisk(radius: Float(max(1, Self.lineRadius * plan.radius)), shrinks: 0)
        try run("rp_fly_shrink", [picture, small])
        try run("rp_fly_soft", [small, soft])
        try run("rp_fly_squeeze", [soft, low, high], disk: thin)
        try run("rp_fly_lines", [soft, low, high, bright, dark], disk: thin)
        try run("rp_fly_count", [bright])
        try run("rp_fly_calm", [])
        try run("rp_fly_mark", [bright, marks, faint, soft])
        try grow(faint, near, Self.closing(takesAll), shrinks: false)
        try grow(near, body, Self.closing(takesAll), shrinks: true)
        try grow(body, near, Self.opening(takesAll), shrinks: true)
        try grow(near, body, Self.opening(takesAll), shrinks: false)
        try run("rp_fly_lone", [marks, body, near])
        try grow(near, lone, Self.nearRadius, shrinks: false)
        try grow(marks, near, Self.nearRadius, shrinks: false)
        if takesAll {
            try grow(body, marks, Self.bodyMargin, shrinks: false)
        }
        try run("rp_fly_seed", [small, near, takesAll ? marks : body, lone, seeds[0], areas])
        try run("rp_fly_soft", [areas, spare])
        try run("rp_fly_soft", [spare, areas])

        for (fine, coarse) in zip(seeds, seeds.dropFirst()) {
            try dispatch("rp_fly_push", [fine, coarse], coarse.width, coarse.height)
        }
        for level in seeds.indices.reversed() {
            var isTop: UInt32 = level == seeds.count - 1 ? 1 : 0
            compute.setBytes(&isTop, length: 4, index: 0)
            let above = isTop != 0 ? seeds[level] : fills[level + 1]
            try dispatch(
                "rp_fly_pull", [seeds[level], above, fills[level]], fills[level].width,
                fills[level].height)
        }
        if !takesAll {
            // Where hairs cross, and along their edges, less of them is found than there
            // is: what the line shows close by counts there too.
            try run("rp_fly_squeeze", [bright, low, lifted], disk: thin)
            try run("rp_fly_squeeze", [dark, low, sunk], disk: thin)
        }
        try run("rp_fly_settle", [soft, lifted, sunk, fills[0], areas, made])

        compute.setBytes(&params, length: MemoryLayout<FlyawayParams>.stride, index: 0)
        compute.setBuffer(line, offset: 0, index: 1)
        compute.setBytes(
            plan.ways, length: MemoryLayout<SIMD2<Int32>>.stride * plan.ways.count, index: 2)
        try dispatch(
            "rp_fly_apply", [picture, made, seeds[0], patch], Int(params.boxSize.x),
            Int(params.boxSize.y))
    }

    /// Halves down to one pixel.
    private func levels(width: Int, height: Int) throws -> [any MTLTexture] {
        var (width, height) = (width, height)
        var out: [any MTLTexture] = []
        while true {
            out.append(
                try SpikeTextureIO.makeTexture(
                    width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
                    usage: [.shaderRead, .shaderWrite]))
            if width == 1, height == 1 { return out }
            (width, height) = ((width + 1) / 2, (height + 1) / 2)
        }
    }

    private func histogram() throws -> any MTLBuffer {
        lock.lock()
        defer { lock.unlock() }
        if let bins { return bins }
        let length = Self.binCount * MemoryLayout<UInt32>.stride
        guard let made = context.device.makeBuffer(length: length, options: .storageModeShared)
        else { throw MetalContext.Failure.cannotMakeBuffer(bytes: length) }
        memset(made.contents(), 0, length)
        bins = made
        return made
    }
}

// Must match FlyawayShaders.metal; `FlyawayTests` pins the strides.

struct FlyawayParams {
    var size: SIMD2<UInt32>
    var origin: SIMD2<UInt32>
    var area: SIMD2<UInt32>
    var small: SIMD2<UInt32>
    var box: SIMD2<UInt32>
    var boxSize: SIMD2<UInt32>
    var step: SIMD2<Float>
    var taps: UInt32
    var pointCount: UInt32
    var radius: Float
    var feather: Float
    var opacity: Float
    var takesAll: UInt32
}

struct FlyawayDisk {
    var radius: Float
    var shrinks: UInt32
}
