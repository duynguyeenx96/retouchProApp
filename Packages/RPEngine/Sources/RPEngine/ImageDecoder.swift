import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decode-only ImageIO front end. **No edits are applied here and none will
/// be** — this exists so Phase 1's UI can put pixels on screen before the
/// Phase 2 `RenderGraph` exists.
///
/// Phase 2 replaces the RAW path with `CIRAWFilter` (docs/PLAN.md §1.4 /
/// spike S4); ImageIO decodes an ARW today by handing back the camera's
/// embedded preview, which is fine for a filmstrip thumbnail and honest for a
/// canvas placeholder, but is not a RAW development.
public enum ImageDecoder {
    /// Decodes `url` with its longest edge at most `maxPixelSize`, applying the
    /// EXIF orientation.
    ///
    /// Uses `CGImageSourceCreateThumbnailAtIndex`, which reads only as much of
    /// the file as it needs: for a 24 MP ARW it returns the embedded JPEG
    /// preview instead of decoding the mosaic.
    public static func decode(contentsOf url: URL, maxPixelSize: Int) throws -> PreviewImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw RPEngineError.cannotOpenImage(path: url.path)
        }
        if UnreadableDNG.contains(url),
            let image = UnreadableDNG.preview(of: source, maxPixelSize: maxPixelSize)
        {
            return PreviewImage(cgImage: image, sourcePixelSize: pixelSize(ofImageAt: url))
        }
        if mayReturnPreview(url),
            let image = autoreleasepool(invoking: { develop(url, longEdge: maxPixelSize) })
        {
            return PreviewImage(cgImage: image, sourcePixelSize: pixelSize(ofImageAt: url))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            throw RPEngineError.cannotDecodeImage(path: url.path)
        }
        return PreviewImage(cgImage: image, sourcePixelSize: pixelSize(of: source))
    }

    /// Whether ImageIO might answer with the finished JPEG inside a RAW file.
    /// For a Lightroom DNG it often does, whatever `FromImageAlways` says and
    /// depending on the calls before. That JPEG carries Lightroom's edits and
    /// grain, and the first touch of a white balance slider would swap it for
    /// the RAW (docs/ADR-0038). Sony files were measured and are developed;
    /// other makers' were not, so they are developed here too.
    ///
    /// On iOS it answers with the camera's small JPEG for every RAW file, Sony's
    /// included: 1080×1616 of a 24 MP photo.
    private static func mayReturnPreview(_ url: URL) -> Bool {
        let kind = url.pathExtension.lowercased()
        guard ExportRenderer.isRawExtension(kind) else { return false }
        #if os(macOS)
            return kind != "arw"
        #else
            return RPEngineFeatureFlags.rawDevelopment
        #endif
    }

    /// Whether ``decode(contentsOf:maxPixelSize:)`` develops `url` as ``RAWDeveloper`` does
    /// with every slider at 0.
    static func develops(_ url: URL) -> Bool {
        mayReturnPreview(url) && !UnreadableDNG.contains(url)
    }

    private static let developing = CIContext(options: [
        .workingColorSpace: SpikeTextureIO.PixelSpace.linearSRGB.cgColorSpace,
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
    ])

    /// The file developed as ``RAWDeveloper`` does it with every slider at 0.
    static func develop(_ url: URL, longEdge: Int) -> CGImage? {
        guard let (output, size) = development(of: url, longEdge: longEdge) else { return nil }
        return developing.createCGImage(
            RAWDeveloper.fitted(output, width: size.width, height: size.height),
            from: CGRect(origin: .zero, size: size), format: .RGBA16,
            colorSpace: SpikeTextureIO.PixelSpace.sRGBEncoded.cgColorSpace)
    }

    /// What ``develop(_:longEdge:)`` draws, and how large. Nothing is developed yet.
    private static func development(of url: URL, longEdge: Int) -> (CIImage, CGSize)? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        let native = max(filter.nativeSize.width, filter.nativeSize.height)
        guard native > 0 else { return nil }
        let wanted = min(1, Double(max(1, longEdge)) / native)
        filter.scaleFactor = RAWDeveloper.scaleFactor(for: wanted)
        guard let output = filter.outputImage, !output.extent.isInfinite,
            output.extent.width >= 1, output.extent.height >= 1
        else { return nil }
        let extent = output.extent
        let factor = min(1, Double(longEdge) / max(extent.width, extent.height))
        let size = CGSize(
            width: max(1, (extent.width * factor).rounded()),
            height: max(1, (extent.height * factor).rounded()))
        return (output, size)
    }

    /// The size ``decode(contentsOf:maxPixelSize:)`` gives the RAW file at `url`, without
    /// the 0.6 to 1 s of decoding it. `nil` when only decoding can tell.
    static func decodedSize(ofRAWAt url: URL, maxPixelSize: Int) -> CGSize? {
        guard ExportRenderer.isRawExtension(url.pathExtension), !UnreadableDNG.contains(url)
        else { return nil }
        if mayReturnPreview(url) { return development(of: url, longEdge: maxPixelSize)?.1 }
        guard let size = pixelSize(ofImageAt: url),
            max(size.width, size.height) <= CGFloat(maxPixelSize)
        else { return nil }
        return size
    }

    /// The camera's own picture inside a RAW file, enlarged to `longEdge`: something to
    /// look at while the file is developed. `nil` when there is only a tiny one.
    public static func cameraPreview(contentsOf url: URL, longEdge: Int) -> PreviewImage? {
        CameraJPEG.image(in: url, longEdge: longEdge, least: 1000).map { PreviewImage(cgImage: $0) }
    }

    /// Decodes a **grid-sized** image, taking a RAW file's embedded camera JPEG
    /// when it is big enough.
    ///
    /// On macOS ``decode(contentsOf:maxPixelSize:)`` develops the whole mosaic
    /// even for a 256 px cell — hundreds of ms per ARW, against 16 ms for the
    /// embedded preview (a6300, measured 2026-12-23). RAW only: a JPEG's embedded
    /// thumbnail is 160 px and often letterboxed, and its normal decode is
    /// already fast. The preview carries the camera's rendering, so its colour
    /// can differ slightly from the developed file on the canvas.
    public static func decodeThumbnail(contentsOf url: URL, maxPixelSize: Int) throws
        -> PreviewImage
    {
        #if os(iOS)
            // Or the library stays empty for 5 to 10 s after a launch.
            if let image = CameraJPEG.image(in: url, longEdge: maxPixelSize, least: maxPixelSize) {
                return PreviewImage(cgImage: image)
            }
        #endif
        if ExportRenderer.isRawExtension(url.pathExtension),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary),
                max(image.width, image.height) >= maxPixelSize
            {
                return PreviewImage(cgImage: image, sourcePixelSize: pixelSize(of: source))
            }
        }
        return try decode(contentsOf: url, maxPixelSize: maxPixelSize)
    }

    /// The pixels a RAW file holds, before the camera was turned upright. `nil` for
    /// a file that cannot be developed.
    public static func rawSize(of url: URL) -> CGSize? {
        guard let size = CIRAWFilter(imageURL: url)?.nativeSize, size.width >= 1, size.height >= 1
        else { return nil }
        return size
    }

    /// Full-resolution pixel size read from the file header, orientation
    /// applied. `nil` when the file is not readable as an image.
    public static func pixelSize(ofImageAt url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // The preview may be cropped otherwise than the picture beside it.
        if UnreadableDNG.contains(url),
            let image = UnreadableDNG.preview(of: source, maxPixelSize: 20_000)
        {
            return CGSize(width: image.width, height: image.height)
        }
        #if !os(macOS)
            // ImageIO describes the camera's JPEG here too.
            if mayReturnPreview(url), let size = CIRAWFilter(imageURL: url)?.outputImage?.extent.size,
                size.width >= 1, size.height >= 1, size.width.isFinite, size.height.isFinite
            {
                return CGSize(width: size.width.rounded(), height: size.height.rounded())
            }
        #endif
        return pixelSize(of: source)
    }

    private static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
        else { return nil }

        // EXIF orientations 5–8 swap the axes.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }
}
