import CoreGraphics
import Foundation
import RPCore

/// The three "Màu" sliders that describe the **light** a photo was taken in:
/// temperature, tint and exposure. What auto white balance, the white picker
/// and "Khớp màu" write (docs/ADR-0029) — ordinary slider values, so the user
/// can go on adjusting them.
public struct LightCorrection: Sendable, Equatable {
    /// `wbTemperature`, −100…100.
    public var temperature: Double
    /// `wbTint`, −100…100.
    public var tint: Double
    /// `exposure`, −100…100; `nil` leaves the photo's exposure alone.
    public var exposure: Double?
    /// The answer lay outside a slider's range, so the result is only as close
    /// as the sliders reach.
    public var isLimited = false

    public init(
        temperature: Double, tint: Double, exposure: Double? = nil, isLimited: Bool = false
    ) {
        self.temperature = temperature
        self.tint = tint
        self.exposure = exposure
        self.isLimited = isLimited
    }

    /// `state` with these values written over its own.
    public func applied(to state: EditState) -> EditState {
        var state = state
        let color = EditState.SectionKey.color
        state.setSlider(ColorSliders.Key.wbTemperature, in: color, to: temperature)
        state.setSlider(ColorSliders.Key.wbTint, in: color, to: tint)
        if let exposure { state.setSlider(ColorSliders.Key.exposure, in: color, to: exposure) }
        return state
    }
}

/// The same exposure + white-balance arithmetic as step 2 of
/// `ColorShaders.metal`, on one **linear sRGB** colour, and its inverse: which
/// slider values carry one colour to another. `ColorMatchTests` holds it to
/// `ColorReference`, which `ColorRenderNodeTests` holds to the GPU.
public enum ColorMatch {
    /// `kRPWBTintGain`, `kRPExposureStops`, `kRPLuma` in `ColorShaders.metal`.
    static let tintGain = 0.12
    static let exposureStops = 5.0
    static let luma = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    static func luminance(_ c: SIMD3<Double>) -> Double { (c * luma).sum() }

    /// What the render does to `color` with these slider amounts (−100…100),
    /// before clipping.
    public static func apply(
        temperature: Double, tint: Double, exposure: Double, to color: SIMD3<Double>
    ) -> SIMD3<Double> {
        let matrix = WhiteBalance.linearRGBGain(
            amount: temperature / 100, neutralKelvin: WhiteBalance.defaultNeutralKelvin)
        let green = SIMD3(1, pow(1 - tintGain, tint / 100), 1)
        let white = (matrix * SIMD3(1, 1, 1)) * green
        return (matrix * color) * green * exp2(exposure / 100 * exposureStops)
            / max(luminance(white), 1e-4)
    }

    /// The slider values that give `source` the hue and saturation of `target`,
    /// and its brightness too when `matchesBrightness`.
    ///
    /// Tint scales green alone, so the red/blue ratio depends on temperature
    /// only and rises steadily with it: bisect for that, then tint and exposure
    /// follow directly.
    public static func correction(
        from source: SIMD3<Double>, to target: SIMD3<Double>, matchesBrightness: Bool
    ) -> LightCorrection? {
        guard source.min() > 1e-5, target.min() > 1e-5 else { return nil }
        func balanced(_ amount: Double) -> SIMD3<Double> {
            let c =
                WhiteBalance.linearRGBGain(
                    amount: amount, neutralKelvin: WhiteBalance.defaultNeutralKelvin) * source
            return SIMD3(max(c.x, 1e-9), max(c.y, 1e-9), max(c.z, 1e-9))
        }
        func redBlue(_ c: SIMD3<Double>) -> Double { log(c.x / c.z) }

        let goal = redBlue(target)
        var low = -1.0
        var high = 1.0
        var isLimited = redBlue(balanced(low)) > goal || redBlue(balanced(high)) < goal
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if redBlue(balanced(middle)) < goal { low = middle } else { high = middle }
        }
        let temperature = rounded((low + high) / 2 * 100)

        let c = balanced(temperature / 100)
        let greenRatio = (target.y / (target.x * target.z).squareRoot())
            / (c.y / (c.x * c.z).squareRoot())
        let wantedTint = log(greenRatio) / log(1 - tintGain)
        if abs(wantedTint) > 1 { isLimited = true }
        let tint = rounded(min(1, max(-1, wantedTint)) * 100)

        var exposure: Double?
        if matchesBrightness {
            let now = luminance(apply(temperature: temperature, tint: tint, exposure: 0, to: source))
            let wanted = log2(luminance(target) / max(now, 1e-9)) / exposureStops
            if abs(wanted) > 1 { isLimited = true }
            exposure = rounded(min(1, max(-1, wanted)) * 100)
        }
        return LightCorrection(
            temperature: temperature, tint: tint, exposure: exposure, isLimited: isLimited)
    }

    /// The slider values that make `color` a neutral grey.
    public static func neutralising(_ color: SIMD3<Double>) -> LightCorrection? {
        correction(from: color, to: SIMD3(1, 1, 1), matchesBrightness: false)
    }

    /// Tenths: fine enough to be invisible (0.35 mired), short in the JSON.
    private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}

/// What a photo says about its own light, measured on the **untouched**
/// original. All colours are linear sRGB.
public struct ColorMeasurement: Sendable, Equatable {
    /// The colour a neutral grey surface has in this photo, up to brightness.
    /// An estimate: a frame that really is one colour reads as a cast.
    public var neutral: SIMD3<Double>?
    /// 0…1: how much grey the frame offered to estimate ``neutral`` from. Near
    /// 0 the estimate is simply "as shot".
    public var neutralTrust = 0.0
    /// The typical lit skin of the largest face, brightness included.
    public var skin: SIMD3<Double>?

    public init(
        neutral: SIMD3<Double>? = nil, neutralTrust: Double = 1, skin: SIMD3<Double>? = nil
    ) {
        self.neutral = neutral
        self.neutralTrust = neutral == nil ? 0 : neutralTrust
        self.skin = skin
    }

    /// The masks ``measure(_:faces:)`` can use.
    public static let maskKinds: Set<RenderMaskKind> = [.skin, .neck, .ears, .nose, .lips, .hair]

    /// - Parameter faces: in `image`'s pixels, with their ``maskKinds`` masks.
    public static func measure(_ image: CGImage, faces: [FaceRenderInput] = []) -> ColorMeasurement {
        guard let pixels = LinearPixels(image, maxPixelSize: 512) else { return ColorMeasurement() }
        let masks = faces.compactMap { face in face.masks[.skin].map { (face.faceWidth, $0) } }
        let largest = masks.max { $0.0 < $1.0 }?.1
        let grey = neutral(
            in: pixels,
            excluding: faces.flatMap { face in maskKinds.compactMap { face.masks[$0] } })
        return ColorMeasurement(
            neutral: grey?.color, neutralTrust: grey?.trust ?? 0,
            skin: largest.flatMap { skin(in: pixels, mask: $0) })
    }

    /// The lightness of the whole frame, linear, for ``AutoAdjustment/tones(of:stops:)``.
    static func luminances(of image: CGImage) -> [Double]? {
        LinearPixels(image, maxPixelSize: 256)?.colors.map(ColorMatch.luminance)
    }

    /// The average colour around `point` (image pixels) for the white picker,
    /// or `nil` when the spot is blown out or too dark to carry a colour.
    public static func spot(in image: CGImage, at point: CGPoint) -> SIMD3<Double>? {
        let radius = max(2, CGFloat(max(image.width, image.height)) * 0.002).rounded()
        let rect = CGRect(
            x: point.x.rounded(.down) - radius, y: point.y.rounded(.down) - radius,
            width: 2 * radius + 1, height: 2 * radius + 1
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !rect.isEmpty, let crop = image.cropping(to: rect),
            let pixels = LinearPixels(crop, maxPixelSize: 64)
        else { return nil }
        var sum = SIMD3<Double>()
        var count = 0.0
        for color in pixels.colors where isUsable(color) {
            sum += color
            count += 1
        }
        guard count * 2 > Double(pixels.colors.count) else { return nil }
        return sum / count
    }

    /// Not clipped in any channel, and bright enough to have a colour at all.
    private static func isUsable(_ c: SIMD3<Double>) -> Bool { c.max() < 0.93 && c.min() > 0.002 }

    /// Median hue of the middle brightness band of the skin: neither the
    /// highlights (which show the lamp) nor the shadow side (which shows the
    /// surroundings).
    private static func skin(in pixels: LinearPixels, mask: RenderMask) -> SIMD3<Double>? {
        let colors = pixels.colors(coveredBy: mask).filter(isUsable)
        guard colors.count >= 60 else { return nil }
        let sorted = colors.sorted { ColorMatch.luminance($0) < ColorMatch.luminance($1) }
        let band = sorted[(sorted.count * 35 / 100)..<(sorted.count * 85 / 100)]
        let middle = ColorMatch.luminance(band[(band.startIndex + band.endIndex) / 2])
        func median(_ value: (SIMD3<Double>) -> Double) -> Double {
            let values = band.map(value).sorted()
            return values[values.count / 2]
        }
        let ratio = SIMD3(
            median { $0.x / ColorMatch.luminance($0) }, median { $0.y / ColorMatch.luminance($0) },
            median { $0.z / ColorMatch.luminance($0) })
        return ratio * middle / ColorMatch.luminance(ratio)
    }

    /// Starts from the shades-of-grey average (Finlayson & Trezzi 2004, p = 6)
    /// and refines it on the pixels that look nearly grey under the current
    /// answer. The face, neck and hair are left out: they are never grey and
    /// pull every portrait toward blue.
    private static func neutral(
        in pixels: LinearPixels, excluding skins: [RenderMask]
    ) -> (color: SIMD3<Double>, trust: Double)? {
        let isSkin = pixels.coverage(of: skins)
        var colors: [SIMD3<Double>] = []
        colors.reserveCapacity(pixels.colors.count / 4)
        for index in stride(from: 0, to: pixels.colors.count, by: 3)
        where !isSkin[index] && isUsable(pixels.colors[index])
            && ColorMatch.luminance(pixels.colors[index]) > 0.02
        {
            colors.append(pixels.colors[index])
        }
        guard colors.count >= 200 else { return nil }

        var sum = SIMD3<Double>()
        for c in colors {
            let square = c * c
            sum += square * square * square
        }
        let mean = sum / Double(colors.count)
        var confidence = 0.0
        var light = SIMD3(pow(mean.x, 1 / 6), pow(mean.y, 1 / 6), pow(mean.z, 1 / 6))
        light /= ColorMatch.luminance(light)

        for _ in 0..<12 {
            var total = SIMD3<Double>()
            var weight = 0.0
            for color in colors {
                let c = color / light
                let y = ColorMatch.luminance(c)
                let red = log(max(c.x, 1e-6) / y)
                let blue = log(max(c.z, 1e-6) / y)
                let distance = (red * red + blue * blue) / (0.12 * 0.12)
                guard distance < 9 else { continue }
                // Dark cloth and hair carry little light and a lot of the
                // camera's own shadow tint: count them for less.
                let w = exp(-distance / 2) * min(1, ColorMatch.luminance(color) / 0.4)
                total += color / ColorMatch.luminance(color) * w
                weight += w
            }
            // Almost nothing in the frame is near grey: keep the average.
            guard weight > Double(colors.count) * 0.01 else { break }
            light = total / weight
            confidence = weight / Double(colors.count)
        }
        // Too little grey to go by (a face against leaves): lean back on the
        // white balance the camera chose. Limits from the ten-photo set in
        // docs/ADR-0029, where the one bad estimate scored 0.05.
        let t = min(1, max(0, (confidence - 0.04) / 0.05))
        let trust = t * t * (3 - 2 * t)
        light /= ColorMatch.luminance(light)
        return (SIMD3(pow(light.x, trust), pow(light.y, trust), pow(light.z, trust)), trust)
    }
}

/// A small CPU copy of a picture in linear sRGB.
private struct LinearPixels {
    let width: Int
    let height: Int
    /// Small pixel → original pixel.
    let scale: CGFloat
    let colors: [SIMD3<Double>]

    private static let toLinear: [Double] = (0...255).map {
        let v = Double($0) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    init?(_ image: CGImage, maxPixelSize: Int) {
        let longSide = max(image.width, image.height)
        guard longSide > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let factor = min(1, CGFloat(maxPixelSize) / CGFloat(longSide))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.scale = CGFloat(image.width) / CGFloat(width)
        let table = Self.toLinear
        self.colors = (0..<(width * height)).map {
            SIMD3(table[Int(bytes[$0 * 4])], table[Int(bytes[$0 * 4 + 1])], table[Int(bytes[$0 * 4 + 2])])
        }
    }

    func colors(coveredBy mask: RenderMask) -> [SIMD3<Double>] {
        let covered = coverage(of: [mask])
        return colors.indices.lazy.filter { covered[$0] }.map { colors[$0] }
    }

    /// Which pixels lie well inside any of `masks`.
    func coverage(of masks: [RenderMask]) -> [Bool] {
        var covered = [Bool](repeating: false, count: colors.count)
        for mask in masks where mask.width > 0 && mask.height > 0 {
            let transform = mask.imageToMask
            // Only the part of the frame the mask can reach.
            let reach = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
                .applying(mask.maskToImage)
                .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
                .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
            guard !reach.isEmpty else { continue }
            for y in Int(reach.minY)..<min(height, Int(reach.maxY)) {
                for x in Int(reach.minX)..<min(width, Int(reach.maxX)) {
                    let p = CGPoint(x: (CGFloat(x) + 0.5) * scale, y: (CGFloat(y) + 0.5) * scale)
                        .applying(transform)
                    let mx = Int(p.x.rounded(.down))
                    let my = Int(p.y.rounded(.down))
                    guard mx >= 0, my >= 0, mx < mask.width, my < mask.height else { continue }
                    if mask.values[my * mask.width + mx] > 200 { covered[y * width + x] = true }
                }
            }
        }
        return covered
    }
}
