import CoreGraphics
import CoreImage
import Foundation
import Metal
import RPCore

/// The photo's own exposure and white balance as `CIRAWFilter` takes them
/// (docs/ADR-0033).
public struct RAWDevelopment: Hashable, Sendable {
    /// −1…1, the "Phơi sáng" slider.
    public var exposure: Double
    /// −1…1, the "Nhiệt độ" slider.
    public var temperature: Double
    /// −1…1, the "Sắc độ" slider.
    public var tint: Double
    /// ``RPCore/LensProfile/falloff`` to make up for (docs/ADR-0043), or empty.
    public var falloff: [Double] = []

    public init(exposure: Double = 0, temperature: Double = 0, tint: Double = 0) {
        self.exposure = exposure
        self.temperature = temperature
        self.tint = tint
    }

    /// What `state` asks of the RAW file at `url`, or `nil` when the photo is not
    /// RAW, or has nothing that is done in the RAW: no correction made there
    /// (older photos have theirs multiplied on) and no lens profile in use.
    public init?(_ state: EditState, url: URL) {
        guard RPEngineFeatureFlags.rawDevelopment,
            ExportRenderer.isRawExtension(url.pathExtension), !UnreadableDNG.contains(url)
        else { return nil }
        let falloff =
            LensSettings(state).usesProfile
            ? LensProfileReader.profile(of: url)?.falloff ?? [] : []
        let corrects = state.correctsInRAW && state.hasCorrection
        guard corrects || !falloff.isEmpty else { return nil }
        self.init()
        self.falloff = falloff
        guard corrects else { return }
        let color = state[section: EditState.SectionKey.color]
        exposure = color.slider(ColorSliders.Key.exposure) / 100
        temperature = color.slider(ColorSliders.Key.wbTemperature) / 100
        tint = color.slider(ColorSliders.Key.wbTint) / 100
    }

    /// `state` without what the development already did.
    public static func remainder(of state: EditState) -> EditState {
        guard state.correctsInRAW else { return state }
        var color = state[section: EditState.SectionKey.color]
        for key in EditState.correctionParameters { color.setSlider(key, to: 0) }
        var state = state
        state[section: EditState.SectionKey.color] = color
        return state
    }
}

/// Develops one RAW file again and again with different ``RAWDevelopment``s.
///
/// The first development reads the mosaic (~0.2–0.3 s for 24 MP on an M1 Pro);
/// later ones only change parameters (~2–9 ms), which is why the canvas keeps
/// one alive. Thread-safe; one development at a time.
public final class RAWDeveloper: @unchecked Sendable {
    public enum Failure: Error { case cannotOpen(String), renderFailed }

    /// How far a slider moves `neutralTemperature` (of the mired step it takes on
    /// a JPEG) and `neutralTint`, fitted on five a6300 photos so that a grey ends
    /// up within 12 % of where the same slider puts it on a JPEG.
    static let temperatureScale = 0.8
    static let tintUnits = 18.0

    #if os(iOS)
        /// What the kept context may hold. iOS's own limit is under the 262 MB a 33 MP
        /// mosaic takes: it was read again on every change, 158 ms instead of 6
        /// (iPhone 16 Pro, docs/ADR-0055).
        static let keptMegabytes = 1024
    #endif

    private let lock = NSLock()
    private let context: MetalContext
    private let ciContext: CIContext
    private let filter: CIRAWFilter
    private let asShotKelvin: Double
    private let asShotTint: Double
    public let url: URL
    public let width: Int
    public let height: Int

    /// - Parameters:
    ///   - size: the pixels ImageIO decodes the same file to, so faces, masks and
    ///     spots measured on that picture fit this one.
    ///   - keepsIntermediates: `true` when the same photo is developed repeatedly.
    public init(
        url: URL, size: CGSize, context: MetalContext, keepsIntermediates: Bool = false
    ) throws {
        guard let filter = CIRAWFilter(imageURL: url), size.width >= 1, size.height >= 1,
            filter.nativeSize.width > 0
        else { throw Failure.cannotOpen(url.lastPathComponent) }
        self.context = context
        self.filter = filter
        self.url = url
        width = Int(size.width)
        height = Int(size.height)
        asShotKelvin = Double(filter.neutralTemperature)
        asShotTint = Double(filter.neutralTint)
        var options: [CIContextOption: Any] = [
            .workingColorSpace: SpikeTextureIO.PixelSpace.linearSRGB.cgColorSpace,
            .workingFormat: CIFormat.RGBAh, .cacheIntermediates: keepsIntermediates,
        ]
        #if os(iOS)
            if keepsIntermediates { options[.memoryTarget] = Self.keptMegabytes }
        #endif
        ciContext = CIContext(mtlCommandQueue: context.commandQueue, options: options)
        let native = filter.nativeSize
        filter.scaleFactor = Self.scaleFactor(
            for: max(size.width, size.height) / max(native.width, native.height))
    }

    /// The filter's own scaling is softer or harsher than ImageIO's, so it only
    /// takes whole halvings; ``fitted(_:width:height:)`` does the last step.
    static func scaleFactor(for wanted: Double) -> Float {
        var scale = 1.0
        while scale / 2 >= wanted, scale > 1.0 / 64 { scale /= 2 }
        return Float(scale)
    }

    /// `output` from the origin on, at most white, sampled down to `width` × `height`.
    static func fitted(_ output: CIImage, width: Double, height: Double) -> CIImage {
        let extent = output.extent
        // The picture ImageIO decodes stops at white too; the graph expects it.
        let picture =
            output
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .applyingFilter("CIColorClamp").clampedToExtent()
        let across = width / extent.width
        let down = height / extent.height
        guard min(across, down) < 0.99 else { return picture }
        return picture.transformed(
            by: CGAffineTransform(scaleX: across, y: down), highQualityDownsample: true)
    }

    /// A developer that has already read the mosaic, so its next development
    /// takes milliseconds. `nil` when the file cannot be developed.
    public static func warmed(
        url: URL, size: CGSize, context: MetalContext
    ) async -> RAWDeveloper? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard
                    let made = try? RAWDeveloper(
                        url: url, size: size, context: context, keepsIntermediates: true),
                    (try? made.developed(RAWDevelopment())) != nil
                else { return nil }
                return made
            }
        }.value
    }

    /// An `rgba16Float` texture of sRGB code values, like the decoded picture's.
    public func developed(_ settings: RAWDevelopment) throws -> any MTLTexture {
        let texture = try SpikeTextureIO.makeTexture(
            width: width, height: height, device: context.device, pixelFormat: .rgba16Float,
            usage: [.shaderRead, .shaderWrite, .renderTarget])
        try develop(settings, into: texture)
        return texture
    }

    public func develop(_ settings: RAWDevelopment, into texture: any MTLTexture) throws {
        lock.lock()
        defer { lock.unlock() }
        filter.exposure = Float(settings.exposure * ColorMatch.exposureStops)
        filter.neutralTemperature = Float(
            Self.kelvin(slider: settings.temperature, asShot: asShotKelvin))
        filter.neutralTint = Float(asShotTint + settings.tint * Self.tintUnits)
        filter.linearSpaceFilter =
            settings.falloff.isEmpty ? nil : FalloffFilter(settings.falloff)
        guard let output = filter.outputImage, output.extent.width > 0, output.extent.height > 0,
            let commands = context.commandQueue.makeCommandBuffer()
        else { throw Failure.renderFailed }

        let picture = Self.fitted(output, width: Double(width), height: Double(height))
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: commands)
        // Row 0 of the texture is the top of the photo.
        destination.isFlipped = true
        destination.colorSpace = SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace
        destination.alphaMode = .none
        _ = try ciContext.startTask(
            toRender: picture, from: CGRect(x: 0, y: 0, width: width, height: height),
            to: destination, at: .zero)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    /// The same step along the mired scale as the JPEG slider takes from its
    /// 6500 K, taken from the camera's own reading.
    static func kelvin(slider amount: Double, asShot: Double) -> Double {
        let neutral = WhiteBalance.defaultNeutralKelvin
        let declared = WhiteBalance.declaredKelvin(amount: amount, neutralKelvin: neutral)
        let step = (WhiteBalance.mired(declared) - WhiteBalance.mired(neutral)) * temperatureScale
        return 1_000_000 / min(500, max(20, WhiteBalance.mired(asShot) + step))
    }
}

extension AsShotWhiteBalance {
    private final class Known: @unchecked Sendable {
        let lock = NSLock()
        var values: [URL: AsShotWhiteBalance] = [:]
    }
    private static let known = Known()

    /// What the camera wrote into the RAW file at `url`; `nil` for any other photo. Reads
    /// the file's header once, about 0.1 s.
    public static func of(_ url: URL) -> AsShotWhiteBalance? {
        guard ExportRenderer.isRawExtension(url.pathExtension), !UnreadableDNG.contains(url)
        else { return nil }
        if let value = known.lock.withLock({ known.values[url] }) { return value }
        guard let filter = CIRAWFilter(imageURL: url), filter.neutralTemperature > 1000 else {
            return nil
        }
        let value = AsShotWhiteBalance(
            kelvin: Double(filter.neutralTemperature), tint: Double(filter.neutralTint))
        known.lock.withLock { known.values[url] = value }
        return value
    }

    /// For rendering `state`: only a preset that names a white balance asks for it.
    public static func of(_ url: URL, for state: EditState) -> AsShotWhiteBalance? {
        state.visible.scaledLook.slider(EditState.PresetWhiteBalance.kelvin) > 0 ? of(url) : nil
    }
}

/// How one RAW photo's colours answer to the sliders. ``ColorMatch`` solves with
/// the arithmetic used on a JPEG; a development also bends the colour through the
/// camera's profile and tone curve, so on RAW that answer is only a first guess.
public final class RAWColorResponse {
    private let developer: RAWDeveloper
    private let queue: any MTLCommandQueue
    private let asShot: [SIMD3<Double>]

    public init(url: URL, imageSize: CGSize, context: MetalContext) throws {
        let factor = min(1, 512 / max(imageSize.width, imageSize.height, 1))
        developer = try RAWDeveloper(
            url: url,
            size: CGSize(
                width: (imageSize.width * factor).rounded(),
                height: (imageSize.height * factor).rounded()),
            context: context, keepsIntermediates: true)
        queue = context.commandQueue
        asShot = try Self.linear(developer.developed(RAWDevelopment()), queue: queue)
    }

    /// What `color` of the untouched photo becomes, judged by the pixels that
    /// have about that colour. `nil` when the photo has too few of them.
    ///
    /// - Parameter anyBrightness: `color` only means a hue and saturation (the
    ///   neutral a ``ColorMeasurement`` finds): the midtones of that hue answer.
    public func color(
        _ color: SIMD3<Double>, under settings: RAWDevelopment, anyBrightness: Bool
    ) throws -> SIMD3<Double>? {
        let result = try Self.linear(developer.developed(settings), queue: queue)
        for width in [0.06, 0.15, 0.35] {
            var gain = SIMD3<Double>()
            var weight = 0.0
            var used = 0
            for index in asShot.indices {
                let before = asShot[index]
                let after = result[index]
                guard before.min() > 0.002, before.max() < 0.95, after.min() > 0.0005,
                    after.max() < 0.98
                else { continue }
                var off = SIMD3(
                    log(before.x / color.x), log(before.y / color.y), log(before.z / color.z))
                if anyBrightness {
                    guard before.y > 0.05, before.y < 0.5 else { continue }
                    off -= off.sum() / 3
                }
                let distance = (off * off).sum() / (width * width)
                guard distance < 4 else { continue }
                let w = exp(-distance / 2)
                gain += after / before * w
                weight += w
                used += 1
            }
            if used >= 40 { return color * gain / weight }
        }
        return nil
    }

    /// `guess` corrected until the development really carries `source` to
    /// `target`. Returns `guess` when the photo cannot tell.
    public func refined(
        _ guess: LightCorrection, from source: SIMD3<Double>, to target: SIMD3<Double>,
        matchesBrightness: Bool
    ) throws -> LightCorrection {
        var answer = guess
        for _ in 0..<5 {
            let settings = RAWDevelopment(
                exposure: (answer.exposure ?? 0) / 100, temperature: answer.temperature / 100,
                tint: answer.tint / 100)
            guard let reached = try color(
                source, under: settings, anyBrightness: !matchesBrightness)
            else { break }
            let predicted = ColorMatch.apply(
                temperature: answer.temperature, tint: answer.tint, exposure: answer.exposure ?? 0,
                to: source)
            guard
                let next = ColorMatch.correction(
                    from: source * reached / predicted, to: target,
                    matchesBrightness: matchesBrightness)
            else { break }
            if next == answer { break }
            answer = next
        }
        return answer
    }

    private static func linear(
        _ texture: any MTLTexture, queue: any MTLCommandQueue
    ) throws -> [SIMD3<Double>] {
        let pixels = try SpikeTextureIO.floatPixels(of: texture, queue: queue)
        func decode(_ value: Float) -> Double {
            let v = Double(value)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return stride(from: 0, to: pixels.count, by: 4).map {
            SIMD3(decode(pixels[$0]), decode(pixels[$0 + 1]), decode(pixels[$0 + 2]))
        }
    }
}

/// Gives the corners back the light the lens kept from them. It runs inside the
/// RAW development, where the numbers are still amounts of light: the camera's
/// tone curve, which comes after, would turn the same gain into another one.
private final class FalloffFilter: CIFilter {
    /// Pixels of the gain picture along the long side; it is smooth.
    private static let side = 192.0

    @objc dynamic var inputImage: CIImage?
    private let falloff: [Double]

    init(_ falloff: [Double]) {
        self.falloff = falloff
        super.init()
        name = "RPFalloff"
    }

    required init?(coder: NSCoder) { nil }

    override var outputImage: CIImage? {
        guard let inputImage else { return nil }
        let extent = inputImage.extent
        guard extent.width >= 1, extent.height >= 1, !extent.isInfinite else { return inputImage }
        let shrink = min(1, Self.side / max(extent.width, extent.height))
        let width = max(2, Int((extent.width * shrink).rounded()))
        let height = max(2, Int((extent.height * shrink).rounded()))
        var gains = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let across = ((Double(x) + 0.5) / Double(width) * 2 - 1) * extent.width
                let down = ((Double(y) + 0.5) / Double(height) * 2 - 1) * extent.height
                let radius = hypot(across, down) / hypot(extent.width, extent.height)
                let gain = Float(1 / LensProfile.value(falloff, at: radius))
                for channel in 0..<3 { gains[(y * width + x) * 4 + channel] = gain }
            }
        }
        let picture = CIImage(
            bitmapData: gains.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
        return
            picture
            .clampedToExtent().samplingLinear()
            .transformed(
                by: CGAffineTransform(
                    scaleX: extent.width / Double(width), y: extent.height / Double(height))
            )
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
            .applyingFilter(
                "CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: inputImage])
    }
}
