import Accelerate
import CoreGraphics
import Foundation

/// How uneven the skin of one face is, in the bands a retoucher separates by hand:
/// bumps, colour patches, shine and the shade under the eyes (docs/ADR-0051).
///
/// Measured on the untouched photo. Lengths are shares of the face's width and
/// colours are logarithms, so neither framing nor exposure changes the answer. The
/// spreads are taken in small windows and the *calmer* half of the face answers:
/// nostrils, the bridge of the nose and a strand of hair are uneven on every face.
public struct SkinMeasurement: Sendable, Equatable {
    /// Bumps coarser than pores: spread of the lightness, 0.006…0.03 of a face,
    /// without what the photo's own grain adds.
    public var roughness: Double
    /// Patches of another colour: spread of the redness, 0.01…0.03 of a face, as a
    /// share of the skin's own redness (warm light widens both alike).
    public var blotchiness: Double
    /// Share of the skin that is clearly redder than the skin close round it. Blush
    /// is wide and soft, so it hardly counts.
    public var redShare: Double
    /// How much redder the reddest wide areas are than the rest, as a share of the
    /// skin's own redness: blush, over 0.2 where the face is made up.
    public var blush: Double
    /// Share of the skin that is lighter and paler than the skin round it.
    public var shineShare: Double
    /// Grain: spread of the lightness below 0.006 of a face.
    public var grain: Double
    /// How much darker the skin under the eyes is than the cheek, 0 when not seen.
    public var underEyes: Double

    public init(
        roughness: Double = 0, blotchiness: Double = 0, redShare: Double = 0, blush: Double = 0,
        shineShare: Double = 0, grain: Double = 0, underEyes: Double = 0
    ) {
        self.roughness = roughness
        self.blotchiness = blotchiness
        self.redShare = redShare
        self.blush = blush
        self.shineShare = shineShare
        self.grain = grain
        self.underEyes = underEyes
    }

    public static let maskKinds: Set<RenderMaskKind> = [.skin]
    /// Width of a face on the grid it is measured on.
    static let faceOnGrid = 160.0
    /// A narrower face in the picture shows no skin to judge.
    static let smallestFace = 60.0
    static let fewestCells = 900

    /// The mean over the people the photo is about: faces at least half as wide as
    /// the widest. `nil` when none can be judged.
    public static func measure(_ image: CGImage, faces: [FaceRenderInput]) -> SkinMeasurement? {
        let widest = faces.map(\.faceWidth).max() ?? 0
        let all = faces.filter { $0.faceWidth * 2 >= widest }.compactMap { measure(image, face: $0) }
        guard !all.isEmpty else { return nil }
        func mean(_ value: (SkinMeasurement) -> Double) -> Double {
            all.map(value).reduce(0, +) / Double(all.count)
        }
        return SkinMeasurement(
            roughness: mean(\.roughness), blotchiness: mean(\.blotchiness),
            redShare: mean(\.redShare), blush: mean(\.blush), shineShare: mean(\.shineShare),
            grain: mean(\.grain), underEyes: mean(\.underEyes))
    }

    /// `nil` when the face is too small or shows too little skin.
    public static func measure(_ image: CGImage, face: FaceRenderInput) -> SkinMeasurement? {
        guard Double(face.faceWidth) >= smallestFace, let mask = face.masks[.skin],
            let grid = Grid(image, mask: mask, scale: faceOnGrid / face.faceWidth)
        else { return nil }
        return grid.measure(landmarks: face.landmarks)
    }

    // MARK: -

    private struct Grid {
        let width: Int
        let height: Int
        let imageToGrid: CGAffineTransform
        var lightness: [Float]
        var redness: [Float]
        var inside: [Float]

        init?(_ image: CGImage, mask: RenderMask, scale: Double) {
            let reach = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
                .applying(mask.maskToImage)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                .integral
            guard !reach.isEmpty, let crop = image.cropping(to: reach),
                let space = CGColorSpace(name: CGColorSpace.sRGB)
            else { return nil }
            let width = max(1, Int(reach.width * scale))
            let height = max(1, Int(reach.height * scale))
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard
                    let context = CGContext(
                        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                context.interpolationQuality = .high
                context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.width = width
            self.height = height
            imageToGrid = CGAffineTransform(translationX: -reach.minX, y: -reach.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            lightness = [Float](repeating: 0, count: width * height)
            redness = lightness
            inside = lightness
            let toMask = imageToGrid.inverted().concatenating(mask.imageToMask)
            let logs = (0...255).map { log(Float($0) / 255 + 0.01) }
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let r = logs[Int(bytes[i * 4])]
                    let g = logs[Int(bytes[i * 4 + 1])]
                    lightness[i] = 0.30 * r + 0.59 * g + 0.11 * logs[Int(bytes[i * 4 + 2])]
                    redness[i] = r - g
                    let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(toMask)
                    guard p.x >= 0, p.y >= 0, p.x < CGFloat(mask.width), p.y < CGFloat(mask.height)
                    else { continue }
                    if mask.values[Int(p.y) * mask.width + Int(p.x)] > 229 { inside[i] = 1 }
                }
            }
        }

        func measure(landmarks: [CGPoint]) -> SkinMeasurement? {
            let count = width * height
            // Away from the border of the mask, without hairs and nostrils.
            let border = blur(inside, 0.02)
            let around = mean(lightness, inside, 0.13)
            var cells = (0..<count).filter { inside[$0] > 0 && border[$0] > 0.97 }
            guard cells.count >= SkinMeasurement.fewestCells else { return nil }
            let usual = quantile(cells.map { redness[$0] }, 0.5)
            var skin = [Float](repeating: 0, count: count)
            for i in cells where lightness[i] - around[i] > -0.8 && redness[i] > 0.35 * usual {
                skin[i] = 1
            }
            let whole = blur(skin, 0.012)
            cells = cells.filter { skin[$0] > 0 && whole[$0] > 0.9 }
            guard cells.count >= SkinMeasurement.fewestCells else { return nil }

            let own = max(usual, 0.1)
            let bumps = difference(lightness, skin, 0.006, 0.03)
            let patches = difference(redness, skin, 0.010, 0.03)
            let wide = difference(redness, skin, 0.05, 0.20)
            let form = difference(lightness, skin, 0.012, 0.15)
            let fine = vDSP.subtract(lightness, mean(lightness, skin, 0.006))
            let grain = Double(calm(spread(fine, skin), cells))
            let rough = Double(calm(spread(bumps, skin), cells))
            // A highlight shows the lamp: lighter than round it and without the
            // colour of the skin. The lit side of a face keeps its colour.
            let shining = cells.filter {
                form[$0] > 0.12 && lightness[$0] > -0.25 && redness[$0] < 0.6 * usual
            }
            return SkinMeasurement(
                roughness: max(0, rough * rough - pow(0.25 * grain, 2)).squareRoot(),
                blotchiness: Double(calm(spread(patches, skin), cells) / own),
                redShare: Double(cells.filter { patches[$0] > 0.06 * own }.count)
                    / Double(cells.count),
                blush: Double(quantile(cells.map { wide[$0] / own }, 0.95)),
                shineShare: Double(shining.count) / Double(cells.count),
                grain: grain, underEyes: underEyes(landmarks, skin: skin))
        }

        /// Pairs of a point under an eye and one on the cheek below it, in the
        /// 478-point mesh.
        private static let eyeAndCheek = [(230, 50), (231, 101), (450, 280), (451, 330)]

        private func underEyes(_ landmarks: [CGPoint], skin: [Float]) -> Double {
            guard landmarks.count >= 468 else { return 0 }
            let soft = mean(lightness, skin, 0.015)
            func value(_ index: Int) -> Float? {
                let p = landmarks[index].applying(imageToGrid)
                guard p.x >= 0, p.y >= 0, p.x < CGFloat(width), p.y < CGFloat(height) else {
                    return nil
                }
                let i = Int(p.y) * width + Int(p.x)
                return skin[i] > 0 ? soft[i] : nil
            }
            let steps = Self.eyeAndCheek.compactMap { eye, cheek -> Float? in
                guard let e = value(eye), let c = value(cheek) else { return nil }
                return c - e
            }
            guard steps.count >= 2 else { return 0 }
            return Double(max(0, quantile(steps, 0.5)))
        }

        private func calm(_ values: [Float], _ cells: [Int]) -> Float {
            quantile(cells.map { values[$0] }, 0.35)
        }

        private func quantile(_ values: [Float], _ q: Double) -> Float {
            let sorted = values.sorted()
            return sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * q)]
        }

        private func difference(
            _ values: [Float], _ weight: [Float], _ fine: Double, _ coarse: Double
        ) -> [Float] {
            vDSP.subtract(mean(values, weight, fine), mean(values, weight, coarse))
        }

        /// Standard deviation inside windows of 0.045 of a face.
        private func spread(_ values: [Float], _ weight: [Float]) -> [Float] {
            let middle = mean(values, weight, 0.045)
            let squares = mean(vDSP.square(values), weight, 0.045)
            let variance = vDSP.subtract(squares, vDSP.square(middle))
            return vForce.sqrt(vDSP.threshold(variance, to: 0, with: .clampToThreshold))
        }

        /// Blur over the weighted cells alone.
        private func mean(_ values: [Float], _ weight: [Float], _ sigma: Double) -> [Float] {
            let top = blur(vDSP.multiply(values, weight), sigma)
            let share = vDSP.threshold(blur(weight, sigma), to: 1e-3, with: .clampToThreshold)
            return vDSP.divide(top, share)
        }

        /// Gaussian; `sigma` is a share of the face's width. Outside counts as 0.
        private func blur(_ values: [Float], _ sigma: Double) -> [Float] {
            let sigma = sigma * SkinMeasurement.faceOnGrid
            let reach = Int((sigma * 3).rounded(.up))
            var kernel = (-reach...reach).map { Float(exp(-0.5 * pow(Double($0) / sigma, 2))) }
            let total = kernel.reduce(0, +)
            for k in kernel.indices { kernel[k] /= total }
            var values = values
            var result = [Float](repeating: 0, count: values.count)
            let status = values.withUnsafeMutableBytes { input in
                result.withUnsafeMutableBytes { output in
                    func buffer(_ raw: UnsafeMutableRawBufferPointer) -> vImage_Buffer {
                        vImage_Buffer(
                            data: raw.baseAddress, height: vImagePixelCount(height),
                            width: vImagePixelCount(width), rowBytes: width * MemoryLayout<Float>.stride)
                    }
                    var source = buffer(input)
                    var destination = buffer(output)
                    return vImageSepConvolve_PlanarF(
                        &source, &destination, nil, 0, 0, kernel, UInt32(kernel.count), kernel,
                        UInt32(kernel.count), 0, 0, vImage_Flags(kvImageBackgroundColorFill))
                }
            }
            precondition(status == kvImageNoError, "vImage blur failed: \(status)")
            return result
        }
    }
}
