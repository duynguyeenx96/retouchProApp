import CoreGraphics
import Foundation

/// Gives every person a region and a number from the left (docs/ADR-0065).
///
/// Vision tells four people apart. In a larger group several faces fall into one region,
/// or into none: those regions are divided between the faces.
public enum PeopleSorter {
    /// Smaller than this share of the photo is nobody.
    static let leastShare = 0.0004

    public static func people(
        regions: [RenderMask], subject: RenderMask?, faces: [FaceRenderInput], imageSize: CGSize
    ) -> [MaskedPerson] {
        let known = faces.indices.filter { !faces[$0].isSkinOnly && !faces[$0].landmarks.isEmpty }
        var owner: [Int: Int] = [:]
        for face in known {
            let sure = regions.indices.map { (region: $0, value: value(of: regions[$0], at: faces[face])) }
            if let best = sure.max(by: { $0.value < $1.value }), best.value > 0.5 {
                owner[face] = best.region
            }
        }
        var people: [MaskedPerson] = []
        for (index, region) in regions.enumerated() {
            let inside = known.filter { owner[$0] == index }
            if inside.count > 1 {
                people += divided(region, between: inside, faces: faces, imageSize: imageSize)
                continue
            }
            guard let middle = middle(of: region) else { continue }
            let centre = inside.first.map { self.centre(of: faces[$0]) } ?? middle
            people.append(
                MaskedPerson(
                    region: region, centre: unit(centre, imageSize), face: inside.first))
        }
        let missed = known.filter { owner[$0] == nil }
        if let subject, !missed.isEmpty {
            let left = without(regions, subject)
            people += divided(left, between: missed, faces: faces, imageSize: imageSize)
        }
        return people.sorted { $0.centre.x < $1.centre.x }
    }

    static func centre(of face: FaceRenderInput) -> CGPoint {
        let sum = face.landmarks.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let count = CGFloat(max(1, face.landmarks.count))
        return CGPoint(x: sum.x / count, y: sum.y / count)
    }

    private static func unit(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height))
    }

    private static func value(of mask: RenderMask, at face: FaceRenderInput) -> Double {
        let middle = centre(of: face)
        let reach = face.faceWidth * 0.25
        var sum = 0.0
        for dy in -2...2 {
            for dx in -2...2 {
                let p = CGPoint(
                    x: middle.x + CGFloat(dx) / 2 * reach, y: middle.y + CGFloat(dy) / 2 * reach
                ).applying(mask.imageToMask)
                guard p.x >= 0, p.y >= 0, p.x < CGFloat(mask.width), p.y < CGFloat(mask.height)
                else { continue }
                sum += Double(mask.values[Int(p.y) * mask.width + Int(p.x)]) / 255
            }
        }
        return sum / 25
    }

    /// The middle of a region in the image, `nil` when there is hardly any of it.
    private static func middle(of mask: RenderMask) -> CGPoint? {
        var (x, y, sum) = (0.0, 0.0, 0.0)
        for row in 0..<mask.height {
            var (rowSum, rowX) = (0, 0)
            for column in 0..<mask.width {
                let value = Int(mask.values[row * mask.width + column])
                rowSum += value
                rowX += value * column
            }
            sum += Double(rowSum)
            x += Double(rowX)
            y += Double(rowSum * row)
        }
        guard sum > leastShare * 255 * Double(mask.values.count) else { return nil }
        return CGPoint(x: x / sum + 0.5, y: y / sum + 0.5).applying(mask.maskToImage)
    }

    private static func without(_ regions: [RenderMask], _ subject: RenderMask) -> RenderMask {
        var left = subject
        for region in regions {
            let t = subject.maskToImage.concatenating(region.imageToMask)
            for y in 0..<left.height {
                for x in 0..<left.width where left.values[y * left.width + x] > 0 {
                    let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(t)
                    guard p.x >= 0, p.y >= 0, p.x < CGFloat(region.width),
                        p.y < CGFloat(region.height)
                    else { continue }
                    let taken = Int(region.values[Int(p.y) * region.width + Int(p.x)])
                    let i = y * left.width + x
                    left.values[i] = UInt8(Int(left.values[i]) * (255 - taken) / 255)
                }
            }
        }
        return left
    }

    /// Each pixel goes to the face it hangs under: beside counts more than below, and of
    /// two faces above it the lower one stands in front.
    private static func divided(
        _ region: RenderMask, between indices: [Int], faces: [FaceRenderInput], imageSize: CGSize
    ) -> [MaskedPerson] {
        let heads = indices.map { (centre: centre(of: faces[$0]), width: max(1, faces[$0].faceWidth)) }
        var values = indices.map { _ in [UInt8](repeating: 0, count: region.values.count) }
        for y in 0..<region.height {
            for x in 0..<region.width {
                let i = y * region.width + x
                guard region.values[i] > 0 else { continue }
                let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(region.maskToImage)
                var best = (index: 0, distance: CGFloat.infinity)
                for (index, head) in heads.enumerated() {
                    let across = abs(p.x - head.centre.x) / head.width
                    let down = (p.y - head.centre.y) / head.width
                    let distance = down < 0 ? hypot(across, down) : across + 0.15 * down
                    if distance < best.distance { best = (index, distance) }
                }
                values[best.index][i] = region.values[i]
            }
        }
        return zip(indices, zip(heads, values)).map { face, found in
            MaskedPerson(
                region: RenderMask(
                    width: region.width, height: region.height, values: found.1,
                    maskToImage: region.maskToImage),
                centre: unit(found.0.centre, imageSize), face: face)
        }
    }
}
