import CoreGraphics
import Foundation

/// Finds the bare skin outside the face for "Sửa da" (docs/ADR-0049).
///
/// Nothing here knows what colour skin is. The face in the photo says so: its own
/// skin is the example, and the hair and clothes round it, which the parsing model
/// has labelled too, are the counter-examples. So a dark or a badly lit skin is
/// found as well as any other, and wood or straw behind the person is not looked at,
/// because only the person is.
///
/// Cloth of the very colour of the skin cannot be told apart this way. "Hiện vùng da"
/// shows it and "Bớt vùng da" takes it out.
public enum BodySkinFinder {
    public static let maskKinds: Set<RenderMaskKind> = [
        .skin, .bareSkin, .hair, .lips, .eyes, .brows, .mouth, .eyeglasses, .headCover,
    ]

    /// Long side of the grid the search runs on.
    static let gridLongEdge = 680
    /// Grid cells of facial skin below which there is nothing to learn from.
    static let minimumSample = 40

    public struct Result: Sendable, Equatable {
        public var mask: RenderMask
        /// Mean of the mask, 0…1.
        public var coverageFraction: Double
    }

    /// - Parameters:
    ///   - faces: in `image`'s pixels, with ``maskKinds``.
    ///   - subject: where the people are. Without it nothing is found: colour alone
    ///     would take a wooden wall for skin.
    public static func mask(
        image: CGImage, faces: [FaceRenderInput], subject: RenderMask?
    ) throws -> Result {
        let scale = min(1, Double(gridLongEdge) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw SpikeTextureIO.Failure.cannotMakeBitmapContext }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let gridToImage = CGAffineTransform(
            scaleX: CGFloat(image.width) / CGFloat(width),
            y: CGFloat(image.height) / CGFloat(height))
        let coverage = find(
            rgba: bytes, width: width, height: height, gridToImage: gridToImage,
            faces: faces.filter { !$0.isSkinOnly }, subject: subject)
        return Result(
            mask: RenderMask(
                width: width, height: height, values: coverage, maskToImage: gridToImage),
            coverageFraction: Double(coverage.reduce(0) { $0 + Int($1) })
                / Double(coverage.count * 255))
    }

    static func find(
        rgba: [UInt8], width: Int, height: Int, gridToImage: CGAffineTransform,
        faces: [FaceRenderInput], subject: RenderMask?
    ) -> [UInt8] {
        let count = width * height
        let nothing = [UInt8](repeating: 0, count: count)
        guard let subject, !faces.isEmpty else { return nothing }
        let grid = Grid(width: width, height: height, toImage: gridToImage)

        let tone = Tone(rgba: rgba, width: width, height: height)
        let person = grid.plane([subject])
        func plane(_ kinds: [RenderMaskKind]) -> [Float] {
            grid.plane(faces.flatMap { face in kinds.compactMap { face.masks[$0] } })
        }
        let hair = plane([.hair, .headCover])
        let bare = plane([.bareSkin, .skin])
        let features = plane([.lips, .eyes, .brows, .mouth, .eyeglasses])
        let crop = grid.plane(
            faces.compactMap { face in
                face.masks[.skin].map {
                    RenderMask(
                        width: $0.width, height: $0.height,
                        values: [UInt8](repeating: 255, count: $0.values.count),
                        maskToImage: $0.maskToImage)
                }
            })

        // One look per face: people in a group do not share a skin colour.
        var looks: [Look] = []
        for face in faces {
            guard let skin = face.masks[.skin] else { continue }
            let own = grid.plane([skin])
            let cells = (0..<count).filter { own[$0] > 0.9 && hair[$0] < 0.1 && person[$0] > 0.5 }
            if cells.count >= minimumSample, let look = Look(tone: tone, cells: cells) {
                looks.append(look)
            }
        }
        guard !looks.isEmpty else { return nothing }

        let skinCells = (0..<count).filter { bare[$0] > 0.9 }
        let otherCells = (0..<count).filter {
            person[$0] > 0.6 && (hair[$0] > 0.5
                || crop[$0] > 0.5 && bare[$0] < 0.05 && features[$0] < 0.05)
        }
        let odds = otherCells.count >= minimumSample
            ? Odds(tone: tone, skin: skinCells, other: otherCells) : nil

        var found = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let who = ramp(person[i], 0.4, 0.8) * (1 - hair[i])
            guard who > 0 else { continue }
            var best: Float = 0
            for look in looks { best = max(best, look.likeness(tone, i)) }
            guard best > 0 else { continue }
            found[i] = best * who * (odds?.favour(tone, i) ?? 1)
        }
        // Strands and creases agree with nothing round them; an arm does.
        let near = blur(found, width: width, height: height, passes: 1)
        for i in 0..<count { found[i] *= ramp(near[i], 0.25, 0.5) }
        let smallest = max(minimumSample, Int(0.03 * Double(looks.map(\.size).max() ?? 0)))
        dropSpecks(&found, width: width, height: height, smallest: smallest)
        return blur(found, width: width, height: height, passes: 2)
            .map { UInt8(clamping: Int(($0 * 255).rounded())) }
    }

    private static func ramp(_ value: Float, _ from: Float, _ to: Float) -> Float {
        min(max((value - from) / (to - from), 0), 1)
    }

    /// Two ratios, which light and shade leave nearly alone, and the lightness.
    private struct Tone {
        let red: [Float]
        let green: [Float]
        let light: [Float]

        init(rgba: [UInt8], width: Int, height: Int) {
            func channel(_ k: Int) -> [Float] {
                let raw = (0..<(width * height)).map { Float(rgba[$0 * 4 + k]) + 4 }
                return BodySkinFinder.blur(raw, width: width, height: height, passes: 2)
            }
            let r = channel(0)
            let g = channel(1)
            let b = channel(2)
            red = zip(r, g).map { log($0 / $1) }
            green = zip(g, b).map { log($0 / $1) }
            light = r.indices.map { log(0.3 * r[$0] + 0.59 * g[$0] + 0.11 * b[$0]) }
        }
    }

    /// The skin of one face: the middle and spread of its colour, and how light it is.
    private struct Look {
        let size: Int
        private let middle: SIMD2<Float>
        private let inverse: (xx: Float, xy: Float, yy: Float)
        private let light: Float
        private let darkest: Float

        init?(tone: Tone, cells: [Int]) {
            func centre(_ values: [Float]) -> (Float, Float) {
                let sorted = values.sorted()
                let middle = sorted[sorted.count / 2]
                let off = values.map { abs($0 - middle) }.sorted()
                return (middle, 1.4826 * off[off.count / 2] + 0.001)
            }
            let (red, redSpread) = centre(cells.map { tone.red[$0] })
            let (green, greenSpread) = centre(cells.map { tone.green[$0] })
            let kept = cells.filter {
                abs(tone.red[$0] - red) < 2.5 * redSpread
                    && abs(tone.green[$0] - green) < 2.5 * greenSpread
            }
            guard kept.count > 8 else { return nil }
            let n = Float(kept.count)
            let mean = SIMD2(
                kept.reduce(0) { $0 + tone.red[$1] } / n,
                kept.reduce(0) { $0 + tone.green[$1] } / n)
            var xx: Float = 0.04 * 0.04
            var yy: Float = 0.035 * 0.035
            var xy: Float = 0
            for i in kept {
                let x = tone.red[i] - mean.x
                let y = tone.green[i] - mean.y
                xx += x * x / n
                yy += y * y / n
                xy += x * y / n
            }
            let determinant = xx * yy - xy * xy
            guard determinant > 0 else { return nil }
            let lights = cells.map { tone.light[$0] }.sorted()
            size = cells.count
            middle = mean
            inverse = (yy / determinant, -xy / determinant, xx / determinant)
            light = lights[lights.count / 2]
            darkest = max(light - 1.3, lights[lights.count / 50] - 0.6)
        }

        func likeness(_ tone: Tone, _ i: Int) -> Float {
            let x = tone.red[i] - middle.x
            let y = tone.green[i] - middle.y
            let distance =
                (x * x * inverse.xx + 2 * x * y * inverse.xy + y * y * inverse.yy).squareRoot()
            guard distance < 3 else { return 0 }
            return (1 - ramp(distance, 2, 3)) * ramp(tone.light[i], darkest, darkest + 0.3)
                * (1 - ramp(tone.light[i], light + 0.6, light + 0.8))
        }
    }

    /// How much more often a colour is this photo's skin than its hair or clothes.
    private struct Odds {
        private static let side = 32
        private let skin: [Float]
        private let other: [Float]

        init(tone: Tone, skin: [Int], other: [Int]) {
            self.skin = Self.histogram(tone, skin)
            self.other = Self.histogram(tone, other)
        }

        func favour(_ tone: Tone, _ i: Int) -> Float {
            let bin = Self.bin(tone, i)
            // The constant lets a colour neither has seen pass.
            let share = (skin[bin] + 2e-6) / (skin[bin] + other[bin] + 2e-6)
            return ramp(share, 0.35, 0.75)
        }

        private static func bin(_ tone: Tone, _ i: Int) -> Int {
            func cell(_ value: Float, _ from: Float, _ step: Float) -> Int {
                min(max(Int((value - from) / step), 0), side - 1)
            }
            return (cell(tone.red[i], -0.6, 0.06) * side + cell(tone.green[i], -0.6, 0.06)) * side
                + cell(tone.light[i], 0, 0.25)
        }

        private static func histogram(_ tone: Tone, _ cells: [Int]) -> [Float] {
            var out = [Float](repeating: 0, count: side * side * side)
            guard !cells.isEmpty else { return out }
            for i in cells { out[bin(tone, i)] += 1 / Float(cells.count) }
            for step in [1, side, side * side] {
                for _ in 0..<2 {
                    let before = out
                    for i in out.indices {
                        let position = i / step % side
                        let low = position > 0 ? before[i - step] : 0
                        let high = position < side - 1 ? before[i + step] : 0
                        out[i] = 0.5 * before[i] + 0.25 * (low + high)
                    }
                }
            }
            return out
        }
    }

    private struct Grid {
        let width: Int
        let height: Int
        let toImage: CGAffineTransform

        /// The largest of `masks` at each cell, 0…1.
        func plane(_ masks: [RenderMask]) -> [Float] {
            var out = [Float](repeating: 0, count: width * height)
            for mask in masks {
                let toMask = toImage.concatenating(mask.imageToMask)
                let box = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
                    .applying(toMask.inverted())
                    .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
                guard !box.isEmpty else { continue }
                for y in Int(box.minY)..<min(height, Int(box.maxY)) {
                    for x in Int(box.minX)..<min(width, Int(box.maxX)) {
                        let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(toMask)
                        guard p.x >= 0, p.y >= 0, p.x < Double(mask.width),
                            p.y < Double(mask.height)
                        else { continue }
                        let value = Float(mask.values[Int(p.y) * mask.width + Int(p.x)]) / 255
                        if value > out[y * width + x] { out[y * width + x] = value }
                    }
                }
            }
            return out
        }
    }

    /// Three-tap box, `passes` times, edges repeated.
    private static func blur(_ values: [Float], width: Int, height: Int, passes: Int) -> [Float] {
        var out = values
        for _ in 0..<passes {
            var across = out
            for y in 0..<height {
                let row = y * width
                for x in 0..<width {
                    across[row + x] =
                        (out[row + max(x - 1, 0)] + out[row + x] + out[row + min(x + 1, width - 1)])
                        / 3
                }
            }
            for y in 0..<height {
                let above = max(y - 1, 0) * width
                let below = min(y + 1, height - 1) * width
                for x in 0..<width {
                    out[y * width + x] =
                        (across[above + x] + across[y * width + x] + across[below + x]) / 3
                }
            }
        }
        return out
    }

    private static func dropSpecks(
        _ values: inout [Float], width: Int, height: Int, smallest: Int
    ) {
        var seen = [Bool](repeating: false, count: values.count)
        for start in values.indices where !seen[start] && values[start] > 0.4 {
            var patch = [start]
            seen[start] = true
            var next = 0
            while next < patch.count {
                let i = patch[next]
                next += 1
                let x = i % width
                for j in [x > 0 ? i - 1 : -1, x < width - 1 ? i + 1 : -1, i - width, i + width]
                where values.indices.contains(j) && !seen[j] && values[j] > 0.4 {
                    seen[j] = true
                    patch.append(j)
                }
            }
            if patch.count < smallest { for i in patch { values[i] = 0 } }
        }
        // What is left of a speck's soft edge, and faint patches with no core.
        let core = values.map { $0 > 0.4 ? Float(1) : 0 }
        let reach = blur(core, width: width, height: height, passes: 2)
        for i in values.indices where reach[i] == 0 { values[i] = 0 }
    }
}
