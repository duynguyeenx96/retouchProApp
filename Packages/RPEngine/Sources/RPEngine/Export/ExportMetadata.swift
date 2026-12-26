import Foundation
import ImageIO

/// The camera's facts about a photo, carried from the original to its export.
///
/// Without them a delivered file has no capture time, so the client's gallery
/// and Lightroom both sort a whole shoot by the minute it was exported.
///
/// **An allow-list, not a copy.** Much of a source's metadata describes the
/// *source's pixels* — orientation, pixel dimensions, colour space, subject
/// coordinates, RAW mosaic layout — and is wrong on a file that has been
/// rotated, resized and re-encoded. Two more things are left out on purpose:
///
/// * **GPS.** The file goes to other people, and where a shoot happened (often
///   the client's home) is not something to hand out without being asked.
/// * Camera and lens serial numbers, for the same reason.
///
/// Nothing about the project or the edits is written: an export stays a
/// finished file with no link back (docs/PLAN.md, 2026-09-23).
enum ExportMetadata {
    static var exifKeys: [CFString] { [
        kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
        kCGImagePropertyExifOffsetTime, kCGImagePropertyExifOffsetTimeOriginal,
        kCGImagePropertyExifOffsetTimeDigitized,
        kCGImagePropertyExifSubsecTime, kCGImagePropertyExifSubsecTimeOriginal,
        kCGImagePropertyExifSubsecTimeDigitized,
        kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber,
        kCGImagePropertyExifExposureProgram, kCGImagePropertyExifExposureMode,
        kCGImagePropertyExifExposureBiasValue, kCGImagePropertyExifISOSpeedRatings,
        kCGImagePropertyExifShutterSpeedValue, kCGImagePropertyExifApertureValue,
        kCGImagePropertyExifMaxApertureValue, kCGImagePropertyExifBrightnessValue,
        kCGImagePropertyExifMeteringMode, kCGImagePropertyExifFlash,
        kCGImagePropertyExifWhiteBalance, kCGImagePropertyExifLightSource,
        kCGImagePropertyExifSceneCaptureType,
        kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm,
        kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel,
        kCGImagePropertyExifLensSpecification,
    ] }

    static var tiffKeys: [CFString] { [
        kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
        kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright,
    ] }

    /// Properties for `CGImageDestinationAddImage`. Empty when the source has no
    /// readable metadata — that is a perfectly good export, not an error.
    static func properties(fromImageAt url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return [:] }
        return properties(from: all)
    }

    static func properties(from source: [CFString: Any]) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        let exif = pick(exifKeys, from: source[kCGImagePropertyExifDictionary])
        if !exif.isEmpty { out[kCGImagePropertyExifDictionary] = exif }
        let tiff = pick(tiffKeys, from: source[kCGImagePropertyTIFFDictionary])
        if !tiff.isEmpty { out[kCGImagePropertyTIFFDictionary] = tiff }
        // The decode already turned the pixels upright.
        if !out.isEmpty { out[kCGImagePropertyOrientation] = 1 }
        return out
    }

    /// A photo that was taken now, by nothing in particular.
    static func fresh(at date: Date = Date(), zone: TimeZone = .current) -> [CFString: Any] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        func text(_ pattern: String) -> String {
            format.dateFormat = pattern
            return format.string(from: date)
        }
        let (time, offset, part) = (text("yyyy:MM:dd HH:mm:ss"), text("xxx"), text("SSS"))
        return [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: time,
                kCGImagePropertyExifDateTimeDigitized: time,
                kCGImagePropertyExifOffsetTime: offset,
                kCGImagePropertyExifOffsetTimeOriginal: offset,
                kCGImagePropertyExifOffsetTimeDigitized: offset,
                kCGImagePropertyExifSubsecTimeOriginal: part,
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: time],
            kCGImagePropertyOrientation: 1,
        ]
    }

    private static func pick(_ keys: [CFString], from value: Any?) -> [CFString: Any] {
        guard let dictionary = value as? [CFString: Any] else { return [:] }
        return dictionary.filter { keys.contains($0.key) }
    }
}
