import CoreGraphics
import Foundation
import RPCore

@testable import RPEngine

/// `Double` CPU control for ``BlemishHealRenderNode`` (docs/ADR-0028), written
/// from the maths in the node's doc comment. Two concessions to the GPU, both
/// about *inputs* rather than arithmetic, and both stated so they cannot hide a
/// bug:
///
/// * the direction table is the node's own `Float` table (the shader never
///   calls cos/sin, so neither does this);
/// * the donor offset is rounded in `Float`, exactly as the shader's
///   `rint(dir * distance)` — a whole-pixel offset is a discrete choice and a
///   Double product that lands on the other side of .5 would pick a different
///   texel, which is a disagreement about rounding, not about healing.
///
/// Everything else — the ring taps, the scores, the membrane, the feather — is
/// Double.
enum BlemishHealReference {
    struct Choice: Equatable {
        var offsetX: Int
        var offsetY: Int
        var candidate: Int
    }

    /// Bilinear, clamp-to-edge, pixel-centre convention.
    static func bilinear(_ px: [Float], width: Int, height: Int, x: Double, y: Double) -> SIMD3<Double> {
        let u = x - 0.5
        let v = y - 0.5
        let fx0 = u.rounded(.down)
        let fy0 = v.rounded(.down)
        let fx = u - fx0
        let fy = v - fy0
        func at(_ xx: Int, _ yy: Int) -> SIMD3<Double> {
            let cx = min(max(xx, 0), width - 1)
            let cy = min(max(yy, 0), height - 1)
            let i = (cy * width + cx) * 4
            return SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
        }
        let x0 = Int(fx0)
        let y0 = Int(fy0)
        let a = at(x0, y0)
        let b = at(x0 + 1, y0)
        let c = at(x0, y0 + 1)
        let d = at(x0 + 1, y0 + 1)
        let top = a + (b - a) * fx
        let bottom = c + (d - c) * fx
        return top + (bottom - top) * fy
    }

    static var directions: [SIMD2<Double>] {
        BlemishHealRenderNode.directions.map { SIMD2(Double($0.x), Double($0.y)) }
    }

    static func ringDirection(_ k: Int) -> SIMD2<Double> { directions[k * 3 + 1] }

    static func ring(
        _ px: [Float], width: Int, height: Int, center: SIMD2<Double>, radius r: Double
    ) -> [SIMD3<Double>] {
        let dirs = directions
        return (0..<32).map { k in
            var sum = SIMD3<Double>(0, 0, 0)
            for j in 0..<3 {
                let dir = dirs[k * 3 + j]
                for a in [1.05, 1.15, 1.25] {
                    let p = center + dir * (a * r)
                    sum += bilinear(px, width: width, height: height, x: p.x, y: p.y)
                }
            }
            return sum / 9
        }
    }

    static func membrane(
        _ q: SIMD2<Double>, R: Double, ring: [SIMD3<Double>], side: [Double]? = nil
    ) -> SIMD3<Double> {
        let rho2 = (q.x * q.x + q.y * q.y) / (R * R)
        var sum = SIMD3<Double>(0, 0, 0)
        var weights = 0.0
        for k in 0..<32 {
            let e = ringDirection(k)
            let denominator = 1 - 2 * (q.x * e.x + q.y * e.y) / R + rho2
            let w = (side?[k] ?? 1) * (1 - rho2) / max(denominator, 1e-6)
            sum += w * ring[k]
            weights += w
        }
        return sum / max(weights, 1e-12)
    }

    static func squared(_ v: SIMD3<Double>) -> Double { v.x * v.x + v.y * v.y + v.z * v.z }

    struct Edge {
        var side = [Double](repeating: 1, count: 32)
        var own = SIMD3<Double>(0, 0, 0)
        var other = SIMD3<Double>(0, 0, 0)
        /// As the shader stores it: 0 none, 1 an outline, 2 nothing to heal from.
        var state = 0
    }

    /// The ring in two colours far apart, each in one piece.
    static func edge(_ ring: [SIMD3<Double>], middle: SIMD3<Double>) -> Edge {
        let mean = ring.reduce(SIMD3<Double>(0, 0, 0), +) / 32
        var a = ring.max { squared($0 - mean) < squared($1 - mean) }!
        var b = ring.max { squared($0 - a) < squared($1 - a) }!
        var inA = [Bool]()
        for _ in 0..<3 {
            inA = ring.map { squared($0 - a) < squared($0 - b) }
            let first = zip(ring, inA).filter(\.1).map(\.0)
            let second = zip(ring, inA).filter { !$0.1 }.map(\.0)
            guard !first.isEmpty, !second.isEmpty else { return Edge() }
            a = first.reduce(SIMD3<Double>(0, 0, 0), +) / Double(first.count)
            b = second.reduce(SIMD3<Double>(0, 0, 0), +) / Double(second.count)
        }
        let apart = squared(a - b)
        let within = zip(ring, inA).map { squared($0 - ($1 ? a : b)) }.reduce(0, +) / 32
        let turns = (0..<32).filter { inA[$0] != inA[($0 + 1) % 32] }.count
        guard apart >= 0.04, within <= 0.0625 * apart, turns == 2 else { return Edge() }
        let count = inA.filter { $0 }.count
        let ownIsA =
            abs(count * 2 - 32) <= 8 ? squared(middle - a) < squared(middle - b) : count * 2 > 32
        return Edge(
            side: inA.map { $0 == ownIsA ? 1 : 0 }, own: ownIsA ? a : b, other: ownIsA ? b : a,
            state: 1)
    }

    /// Donor choice and ring difference per spot.
    static func choose(
        _ px: [Float], width: Int, height: Int, spots: [BlemishSpotGPU]
    ) -> [(choice: Choice, diff: [SIMD3<Double>], edge: Edge)] {
        let W = Double(width)
        let H = Double(height)
        return spots.indices.map { i in
            let spot = spots[i]
            let r = Double(spot.radius)
            let c = SIMD2(Double(spot.center.x), Double(spot.center.y))
            let R = 1.15 * r
            let target = ring(px, width: width, height: height, center: c, radius: r)
            var middle = SIMD3<Double>(0, 0, 0)
            for s in 0..<9 {
                let p = c + (s == 0 ? SIMD2<Double>(0, 0) : ringDirection((s - 1) * 4) * (0.5 * r))
                middle += bilinear(px, width: width, height: height, x: p.x, y: p.y)
            }
            var edge = Self.edge(target, middle: middle / 9)
            var bestStray = 0
            var bestScore = Double.infinity
            var best = Choice(offsetX: 0, offsetY: 0, candidate: 0)
            var bestRing = target
            for j in 0..<16 {
                let dirF = BlemishHealRenderNode.directions[((j % 8) * 4) * 3 + 1]
                let distanceF: Float = (j < 8 ? 2.25 : 3.0) * spot.radius
                let offsetF = (dirF * distanceF).rounded(.toNearestOrEven)
                let offset = SIMD2(Double(offsetF.x), Double(offsetF.y))
                let m = c + offset
                var penalty = 0.0
                let extent = 1.25 * r
                if m.x - extent < 0 || m.y - extent < 0 || m.x + extent > W || m.y + extent > H {
                    penalty = 1e6
                }
                for l in spots.indices where l != i {
                    let dl = m - SIMD2(Double(spots[l].center.x), Double(spots[l].center.y))
                    let reach = extent + Double(spots[l].radius)
                    if dl.x * dl.x + dl.y * dl.y < reach * reach { penalty = 1e6 }
                }
                let candidateRing = ring(px, width: width, height: height, center: m, radius: r)
                var ringError = 0.0
                for k in 0..<32 { ringError += edge.side[k] * squared(candidateRing[k] - target[k]) }
                ringError /= edge.side.reduce(0, +)
                let stray =
                    edge.state == 0
                    ? 0
                    : candidateRing.filter {
                        squared($0 - edge.other) < squared($0 - edge.own)
                    }.count
                penalty += 1e6 * Double(stray)
                var interiorError = 0.0
                for s in 0..<9 {
                    let q = s == 0 ? SIMD2<Double>(0, 0) : ringDirection((s - 1) * 4) * (0.5 * r)
                    let p = m + q
                    let value = bilinear(px, width: width, height: height, x: p.x, y: p.y)
                    interiorError += squared(value - membrane(q, R: R, ring: candidateRing))
                }
                interiorError /= 9
                let score = ringError + interiorError + penalty
                if score < bestScore {
                    bestScore = score
                    best = Choice(offsetX: Int(offsetF.x), offsetY: Int(offsetF.y), candidate: j)
                    bestRing = candidateRing
                    bestStray = stray
                }
            }
            if edge.state == 1, bestStray > 2 { edge.state = 2 }
            return (best, (0..<32).map { target[$0] - bestRing[$0] }, edge)
        }
    }

    /// The whole node. `px` must already be the half-float-quantised source the
    /// GPU sees.
    static func render(_ px: [Float], width: Int, height: Int, spots: [BlemishSpot]) -> (
        pixels: [Float], choices: [Choice]
    ) {
        let gpu = BlemishHealRenderNode.gpuSpots(spots, width: width, height: height)
        let chosen = choose(px, width: width, height: height, spots: gpu)
        var out = px
        for y in 0..<height {
            for x in 0..<width {
                let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                let i = (y * width + x) * 4
                var value = SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
                var touched = false
                for (s, spot) in gpu.enumerated() {
                    let c = SIMD2(Double(spot.center.x), Double(spot.center.y))
                    let r = Double(spot.radius)
                    let q = p - c
                    let d2 = q.x * q.x + q.y * q.y
                    guard d2 < r * r else { continue }
                    let d = d2.squareRoot()
                    let t = min(max((d - 0.6 * r) / (0.4 * r), 0), 1)
                    var w = 1 - t * t * (3 - 2 * t)
                    let sx = min(max(x + chosen[s].choice.offsetX, 0), width - 1)
                    let sy = min(max(y + chosen[s].choice.offsetY, 0), height - 1)
                    let j = (sy * width + sx) * 4
                    let donor = SIMD3(Double(px[j]), Double(px[j + 1]), Double(px[j + 2]))
                    let edge = chosen[s].edge
                    guard edge.state < 2 else { continue }
                    var healed =
                        donor + membrane(q, R: 1.15 * r, ring: chosen[s].diff, side: edge.side)
                    if edge.state == 1 {
                        let here = SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
                        let skin =
                            (squared(here - edge.other) / squared(edge.own - edge.other))
                            .squareRoot()
                        let share = min(max((skin - 0.08) / 0.84, 0), 1)
                        healed = edge.other + (healed - edge.other) * share
                        let u = min(1, share / 0.25)
                        w *= u * u * (3 - 2 * u)
                    }
                    value = value + (healed - value) * w
                    touched = true
                }
                if touched {
                    out[i] = Float(value.x)
                    out[i + 1] = Float(value.y)
                    out[i + 2] = Float(value.z)
                }
            }
        }
        return (out, chosen.map(\.choice))
    }

    // MARK: - Fixture

    /// A skin-like synthetic patch: warm base, a gentle light gradient, a
    /// pore-scale texture (a few incommensurate sinusoids plus seeded noise) and
    /// one dark, reddish Gaussian blob — the "mụn" — at ``blobCenter``. Values
    /// are quantised to half float so the CPU sees exactly what the GPU does.
    static let width = 192
    static let height = 144
    static let blobCenter = SIMD2<Double>(70, 60)
    static let blobSigma = 3.5

    static func skin(withBlob: Bool = true, seed: UInt64 = 9001) -> [Float] {
        var state = seed &* 6_364_136_223_846_793_005 &+ 1
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        var px = [Float](repeating: 1, count: width * height * 4)
        let base = SIMD3<Double>(0.78, 0.56, 0.46)
        let blob = SIMD3<Double>(0.16, 0.30, 0.27)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x)
                let fy = Double(y)
                let gradient = 0.10 * fx / Double(width) - 0.06 * fy / Double(height)
                let pores =
                    0.018 * sin(fx * 1.31 + fy * 0.47) * sin(fy * 1.13 - fx * 0.29)
                    + 0.012 * sin(fx * 2.7 + 1.3) * cos(fy * 2.3 + 0.4)
                let noise = (next() - 0.5) * 0.02
                var value = base + SIMD3(repeating: gradient + pores + noise)
                if withBlob {
                    let dx = fx + 0.5 - blobCenter.x
                    let dy = fy + 0.5 - blobCenter.y
                    let g = exp(-(dx * dx + dy * dy) / (2 * blobSigma * blobSigma))
                    value -= blob * g
                }
                let i = (y * width + x) * 4
                px[i] = Float(value.x)
                px[i + 1] = Float(value.y)
                px[i + 2] = Float(value.z)
            }
        }
        return SpikeTextureIO.float16ToFloat32(SpikeTextureIO.float32ToFloat16(px))
    }

    /// The blob spot plus a second spot on clean skin, in long-side fractions.
    static var spots: [BlemishSpot] {
        let long = Double(max(width, height))
        return [
            BlemishSpot(x: blobCenter.x / long, y: blobCenter.y / long, radius: 11 / long),
            BlemishSpot(x: 140 / long, y: 96 / long, radius: 8 / long),
        ]
    }

    /// Indices (pixel) inside any spot's disk.
    static func insideAnySpot(_ spots: [BlemishSpot], width: Int, height: Int) -> [Bool] {
        let gpu = BlemishHealRenderNode.gpuSpots(spots, width: width, height: height)
        var inside = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                for spot in gpu {
                    let q = p - spot.center
                    if q.x * q.x + q.y * q.y < spot.radius * spot.radius {
                        inside[y * width + x] = true
                    }
                }
            }
        }
        return inside
    }

    static func luma(_ px: [Float], _ i: Int) -> Double {
        0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
    }
}
