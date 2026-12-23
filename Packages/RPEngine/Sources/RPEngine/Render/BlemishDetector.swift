import Accelerate
import CoreGraphics
import Foundation
import RPCore

/// A mark ``BlemishDetector`` found on a face.
public struct DetectedBlemish: Hashable, Sendable {
    /// Where to heal, in the units of ``BlemishSpot``.
    public var spot: BlemishSpot
    /// How much darker than the skin around it, in natural-log units of linear
    /// green light: 0.05 is barely visible, 0.3 is obvious.
    public var contrast: Double
    /// As dark in red light as in green: pigment, not blood. People usually keep
    /// their moles.
    public var isMole: Bool

    public init(spot: BlemishSpot, contrast: Double, isMole: Bool) {
        self.spot = spot
        self.contrast = contrast
        self.isMole = isMole
    }
}

/// The skin area as the user corrected it, for a search (docs/ADR-0039): in the
/// pixels of the searched picture.
public struct SkinCorrection: Sendable {
    public var added: RenderMask
    public var removed: RenderMask
    /// See ``SkinRegionCoverage/faceWidth``.
    public var faceWidth: CGFloat

    public init(added: RenderMask, removed: RenderMask, faceWidth: CGFloat) {
        self.added = added
        self.removed = removed
        self.faceWidth = faceWidth
    }
}

/// Finds pimples, marks and moles on faces (docs/ADR-0034) the way a retoucher's
/// "check layer" shows them: blood and pigment absorb green light, so a mark is
/// a dark dot in the green channel. In red light a pimple all but disappears and
/// a mole stays.
///
/// A dot counts when the skin is lighter **all the way round** it. That is what
/// tells it from a hair, a lash, a fold or the edge of a collar, which go on past
/// the dot in at least one direction.
///
/// Two kinds are looked for besides (docs/ADR-0039): a head of pus is *lighter*
/// than the skin and much yellower, and inflamed spots, which stand in clusters
/// and swell, are looked for by their redness. Hairs and folds are not red.
public enum BlemishDetector {
    /// What ``detect(in:faces:)`` reads from a face.
    public static let maskKinds: Set<RenderMaskKind> = [
        .skin, .nose, .eyes, .brows, .lips, .mouth, .hair, .eyeglasses,
    ]

    /// The face is measured at this width at most. All lengths below are
    /// fractions of the face's width.
    static let workingFaceWidth = 800.0
    /// A smaller face has no visible pores or pimples to find.
    static let minimumFaceWidth = 120.0
    static let blobSigmas = [0.0035, 0.005, 0.007, 0.010, 0.014]
    static let minimumContrast = 0.05
    /// Inflamed spots, by the measurements of ADR-0039: redder than the skin
    /// around by so much, which is so large a share of how much darker they are,
    /// and at most one sector darker than so many times the spot. Any larger
    /// sigma finds nostrils.
    static let inflamedSigmas = [0.005, 0.007, 0.010, 0.014]
    static let inflamed = (redness: 0.07, share: 0.45, crowding: 1.25)
    /// Lighter and yellower than the skin around by this much at a head of pus.
    /// A gap between dark hairs reaches 0.07 in the second.
    /// A smaller one is glitter.
    static let pusSigmas = [0.005, 0.007, 0.010]
    static let pus = (lightness: 0.10, yellowness: 0.12)

    /// Whether the face is large enough, and was cut out well enough, to search.
    public static func canSearch(_ face: FaceRenderInput) -> Bool {
        Double(face.faceWidth) >= minimumFaceWidth && face.masks[.skin] != nil
    }

    /// Marks on every face, strongest first.
    ///
    /// - Parameters:
    ///   - image: the untouched photo, as large as there is: at preview size a
    ///     pimple is two pixels wide.
    ///   - faces: in the pixels of `image`, with ``maskKinds``.
    ///   - correction: what the user painted in is searched, what they painted out
    ///     is not.
    public static func detect(
        in image: CGImage, faces: [FaceRenderInput], correction: SkinCorrection? = nil
    ) -> [DetectedBlemish] {
        let longSide = Double(max(image.width, image.height))
        var found: [DetectedBlemish] = []
        var areas = faces
        if let correction, correction.added.values.contains(where: { $0 > 128 }) {
            areas.append(
                FaceRenderInput(
                    faceWidth: faces.map(\.faceWidth).max() ?? correction.faceWidth,
                    masks: [.skin: correction.added], isSkinOnly: true))
        }
        for (index, face) in areas.enumerated() {
            guard
                let patch = FacePatch(
                    image: image, face: face,
                    without: index < faces.count ? correction?.removed : nil)
            else { continue }
            for mark in patch.marks() {
                let spot = BlemishSpot(
                    x: (patch.origin.x + mark.x / patch.scale) / longSide,
                    y: (patch.origin.y + mark.y / patch.scale) / longSide,
                    radius: max(BlemishSpots.radiusRange.lowerBound, mark.radius / patch.scale / longSide))
                // Two faces close together share skin.
                guard !found.contains(where: { $0.spot.contains(CGPoint(x: spot.x, y: spot.y)) })
                else { continue }
                found.append(
                    DetectedBlemish(spot: spot, contrast: mark.contrast, isMole: mark.isMole))
            }
        }
        return found.sorted { $0.contrast > $1.contrast }
    }
}

/// One face cut out and brought to the working size.
private struct FacePatch {
    struct Mark {
        var x: Double
        var y: Double
        var radius: Double
        var contrast: Double
        var isMole: Bool
    }

    let width: Int
    let height: Int
    /// Patch pixels per photo pixel.
    let scale: Double
    let origin: CGPoint
    /// Face width in patch pixels.
    let face: Double
    /// Logarithm of linear light.
    let red: [Float]
    let green: [Float]
    let blue: [Float]
    /// Where a mark may be, and what counts as skin around it.
    let searched: [Bool]
    let skin: [Bool]
    /// Roughly: seen from below they lie well above these.
    let nostrils: [CGPoint]
    /// Set when there are no landmarks to tell the nostrils from moles by.
    let nose: [Bool]

    init?(image: CGImage, face input: FaceRenderInput, without removed: RenderMask?) {
        guard BlemishDetector.canSearch(input), let bounds = Self.bounds(of: input) else {
            return nil
        }
        let w = input.faceWidth
        let rect = bounds.insetBy(dx: -w * 0.12, dy: -w * 0.15).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard rect.width >= 32, rect.height >= 32, let crop = image.cropping(to: rect),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let scale = min(1, BlemishDetector.workingFaceWidth / Double(w))
        let width = Int(Double(rect.width) * scale)
        let height = Int(Double(rect.height) * scale)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        let logarithm: [Float] = (0...255).map {
            let v = Double($0) / 255
            let linear = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            return Float(log(linear + 0.004))
        }
        red = (0..<(width * height)).map { logarithm[Int(bytes[$0 * 4])] }
        green = (0..<(width * height)).map { logarithm[Int(bytes[$0 * 4 + 1])] }
        blue = (0..<(width * height)).map { logarithm[Int(bytes[$0 * 4 + 2])] }
        self.width = width
        self.height = height
        self.scale = scale
        self.origin = rect.origin
        self.face = Double(w) * scale

        let faceWidth = self.face
        func plane(_ kind: RenderMaskKind) -> [UInt8]? {
            input.masks[kind].map {
                Self.rasterise($0, width: width, height: height, origin: rect.origin, scale: scale)
            }
        }
        var cover = plane(.skin) ?? []
        nose =
            input.landmarks.isEmpty
            ? (plane(.nose).map {
                Self.spread($0, width: width, height: height, by: 0.03 * faceWidth, shrink: false)
            } ?? []).map { $0 > 90 } : []
        if let nose = plane(.nose) {
            for i in cover.indices { cover[i] = UInt8(min(255, Int(cover[i]) + Int(nose[i]))) }
        }
        if let removed {
            let out = Self.rasterise(
                removed, width: width, height: height, origin: rect.origin, scale: scale)
            for i in cover.indices { cover[i] = UInt8(max(0, Int(cover[i]) - Int(out[i]))) }
        }
        skin = cover.map { $0 > 128 }
        var allowed = cover.map { $0 > 200 ? UInt8(255) : 0 }
        allowed = Self.spread(allowed, width: width, height: height, by: 0.012 * faceWidth, shrink: true)
        let margins: [(RenderMaskKind, Double)] = [
            (.eyes, 0.045), (.brows, 0.02), (.lips, 0.035), (.mouth, 0.035), (.hair, 0.012),
            (.eyeglasses, 0.02),
        ]
        for (kind, margin) in margins {
            guard let mask = plane(kind) else { continue }
            let blocked = Self.spread(
                mask.map { $0 > 90 ? 255 : 0 }, width: width, height: height,
                by: margin * faceWidth, shrink: false)
            for i in allowed.indices where blocked[i] > 0 { allowed[i] = 0 }
        }
        // The nostrils are round, dark and surrounded by skin.
        var nostrils: [CGPoint] = []
        if input.landmarks.count > 327 {
            for (a, b) in [(97, 98), (326, 327)] {
                let p = input.landmarks[a]
                let q = input.landmarks[b]
                let x = (Double(p.x + q.x) / 2 - Double(rect.minX)) * scale
                let y = (Double(p.y + q.y) / 2 - Double(rect.minY)) * scale
                nostrils.append(CGPoint(x: x, y: y))
                let reach = 0.065 * faceWidth
                // On half a face a nostril can lie outside the photo.
                func span(_ centre: Double, _ limit: Int) -> Range<Int> {
                    let from = min(limit, max(0, Int(centre - reach)))
                    return from..<max(from, min(limit, Int(centre + reach) + 1))
                }
                for row in span(y, height) {
                    for column in span(x, width)
                    where hypot(Double(column) - x, Double(row) - y) < reach {
                        allowed[row * width + column] = 0
                    }
                }
            }
        }
        self.nostrils = nostrils
        searched = allowed.map { $0 > 0 }
    }

    /// In the photo's pixels: the face, or without one the skin itself.
    private static func bounds(of input: FaceRenderInput) -> CGRect? {
        var box = CGRect.null
        if input.landmarks.isEmpty {
            guard let mask = input.masks[.skin] else { return nil }
            var columns = (least: mask.width, most: -1)
            var rows = (least: mask.height, most: -1)
            for y in 0..<mask.height {
                for x in 0..<mask.width where mask.values[y * mask.width + x] > 128 {
                    columns = (min(columns.least, x), max(columns.most, x))
                    rows = (min(rows.least, y), max(rows.most, y))
                }
            }
            guard columns.most >= 0 else { return nil }
            box = CGRect(
                x: columns.least, y: rows.least, width: columns.most - columns.least + 1,
                height: rows.most - rows.least + 1
            ).applying(mask.maskToImage)
        }
        for point in input.landmarks { box = box.union(CGRect(origin: point, size: .zero)) }
        return box
    }

    // MARK: - Detection

    /// Every kind, a place marked once: pus first, because the red skin round it
    /// would leave the head standing.
    func marks() -> [Mark] {
        var all = pusMarks()
        let calm = zip(green, red).map { $0 - $1 }
        for mark in dots(in: green, sigmas: BlemishDetector.blobSigmas, count: 500, mark: darkMark)
            + dots(
                in: calm, sigmas: BlemishDetector.inflamedSigmas, count: 300, mark: inflamedMark)
        where !all.contains(where: { hypot($0.x - mark.x, $0.y - mark.y) < 0.8 * $0.radius }) {
            all.append(mark)
        }
        return all
    }

    /// Dark dots of `plane` at any of `sigmas`, those `mark` accepts.
    private func dots(
        in plane: [Float], sigmas: [Double], count limit: Int, mark: (Int, Double) -> Mark?
    ) -> [Mark] {
        let count = width * height
        var best = [Float](repeating: 0, count: count)
        var scaleIndex = [UInt8](repeating: 0, count: count)
        for (index, fraction) in sigmas.enumerated() {
            let sigma = max(1, fraction * face)
            let blurred = Self.blurred(plane, width: width, height: height, sigma: sigma)
            let gain = Float(sigma * sigma)
            blurred.withUnsafeBufferPointer { g in
                searched.withUnsafeBufferPointer { inside in
                    best.withUnsafeMutableBufferPointer { best in
                        scaleIndex.withUnsafeMutableBufferPointer { chosen in
                            for y in 1..<(height - 1) {
                                for x in 1..<(width - 1) {
                                    let i = y * width + x
                                    guard inside[i] else { continue }
                                    let a = g[i - width - 1], b = g[i - width], c = g[i - width + 1]
                                    let d = g[i - 1], e = g[i], f = g[i + 1]
                                    let p = g[i + width - 1], q = g[i + width], r = g[i + width + 1]
                                    let xx = (a - 2 * b + c + 2 * (d - 2 * e + f) + p - 2 * q + r) / 4
                                    let yy = (a - 2 * d + p + 2 * (b - 2 * e + q) + c - 2 * f + r) / 4
                                    let xy = (a - c - p + r) / 4
                                    let mean = (xx + yy) / 2
                                    let half = (xx - yy) / 2
                                    let spread = (half * half + xy * xy).squareRoot()
                                    // Dark in every direction, and about equally.
                                    let low = mean - spread
                                    guard low > 0.45 * (mean + spread), low * gain > best[i]
                                    else { continue }
                                    best[i] = low * gain
                                    chosen[i] = UInt8(index)
                                }
                            }
                        }
                    }
                }
            }
        }

        let reach = max(1, Int(0.008 * face))
        let margin = Int(0.03 * face)
        var peaks: [(index: Int, score: Float)] = []
        for y in margin..<max(margin, height - margin) {
            for x in margin..<max(margin, width - margin) {
                let i = y * width + x
                let value = best[i]
                guard value > 0.006 else { continue }
                var isPeak = true
                search: for dy in -reach...reach where y + dy >= 0 && y + dy < height {
                    for dx in -reach...reach where x + dx >= 0 && x + dx < width {
                        let j = i + dy * width + dx
                        if best[j] > value || (best[j] == value && j < i) {
                            isPeak = false
                            break search
                        }
                    }
                }
                if isPeak { peaks.append((i, value)) }
            }
        }
        return peaks.sorted { $0.score > $1.score }.prefix(limit).compactMap {
            mark($0.index, sigmas[Int(scaleIndex[$0.index])] * face)
        }
    }

    /// Redder than the skin round it, in which other spots may stand.
    private func inflamedMark(at index: Int, sigma: Double) -> Mark? {
        let ring = self.ring(at: index, sigma: sigma)
        guard ring.red.count >= 20, !ring.sectors.contains(where: \.isEmpty) else { return nil }
        var values = zip(ring.red, ring.green).map { $0 - $1 }
        let usual = Self.percentile(&values, 0.5)
        var deviations = values.map { abs($0 - usual) }
        let noise = 1.4826 * Double(Self.percentile(&deviations, 0.5))
        let redness = ring.inside.red - ring.inside.green - Double(usual)
        var greens = ring.green
        let contrast = Double(Self.percentile(&greens, 0.5)) - ring.inside.green
        guard redness >= BlemishDetector.inflamed.redness, redness > 2.5 * noise,
            contrast > 0, contrast < 0.7,
            redness >= BlemishDetector.inflamed.share * contrast
        else { return nil }
        let level = Self.percentile(&greens, 0.5)
        let darker = ring.sectors.filter { sector in
            var values = sector.map { green[$0] }
            return Double(level - Self.percentile(&values, 0.05))
                > BlemishDetector.inflamed.crowding * contrast
        }
        guard darker.count <= 1 else { return nil }
        return Mark(
            x: Double(index % width) + 0.5, y: Double(index / width) + 0.5,
            radius: max(0.009 * face, 2.6 * sigma), contrast: contrast, isMole: false)
    }

    /// The middle of a dot, and the skin 1.7 to 3 radii away in eight sectors.
    private func ring(at index: Int, sigma: Double) -> (
        inside: (green: Double, red: Double), green: [Float], red: [Float], sectors: [[Int]]
    ) {
        let x = index % width
        let y = index / width
        let radius = 1.5 * sigma
        let reach = Int(radius * 3) + 1
        var inside = (green: 0.0, red: 0.0)
        var count = 0.0
        var sectors = [[Int]](repeating: [], count: 8)
        for dy in -reach...reach where y + dy >= 0 && y + dy < height {
            for dx in -reach...reach where x + dx >= 0 && x + dx < width {
                let distance = hypot(Double(dx), Double(dy))
                let i = index + dy * width + dx
                if distance <= max(1, radius * 0.7) {
                    inside.green += Double(green[i])
                    inside.red += Double(red[i])
                    count += 1
                } else if distance >= radius * 1.7, distance <= radius * 3, skin[i] {
                    let turn = (atan2(Double(dy), Double(dx)) + .pi) / (2 * .pi)
                    sectors[min(7, Int(turn * 8))].append(i)
                }
            }
        }
        let all = sectors.joined()
        return (
            (inside.green / count, inside.red / count), all.map { green[$0] }, all.map { red[$0] },
            sectors
        )
    }

    /// A light, yellow dot on skin.
    private func pusMarks() -> [Mark] {
        let negative = green.map { -$0 }
        return dots(in: negative, sigmas: BlemishDetector.pusSigmas, count: 200) {
            index, sigma in
            let ring = self.ring(at: index, sigma: sigma)
            guard ring.green.count >= 20, !ring.sectors.contains(where: \.isEmpty) else {
                return nil
            }
            let core = max(1, Int(sigma))
            var yellow: [Float] = []
            for dy in -core...core {
                for dx in -core...core {
                    let i = index + dy * width + dx
                    if green.indices.contains(i) { yellow.append(green[i] - blue[i]) }
                }
            }
            var around = ring.sectors.joined().map { green[$0] - blue[$0] }
            var greens = ring.green
            let lightness = ring.inside.green - Double(Self.percentile(&greens, 0.5))
            let yellowness =
                Double(Self.percentile(&yellow, 0.5) - Self.percentile(&around, 0.5))
            guard lightness >= BlemishDetector.pus.lightness,
                yellowness >= BlemishDetector.pus.yellowness,
                ring.sectors.allSatisfy({ sector in
                    let mean = sector.reduce(0) { $0 + green[$1] } / Float(sector.count)
                    return ring.inside.green - Double(mean) > 0.4 * lightness
                })
            else { return nil }
            return Mark(
                x: Double(index % width) + 0.5, y: Double(index / width) + 0.5,
                // Wide enough to take the red rim along.
                radius: max(0.013 * face, 4 * sigma), contrast: lightness, isMole: false)
        }
    }

    /// Compares the dot with the ring of skin around it.
    private func darkMark(at index: Int, sigma: Double) -> Mark? {
        let x = index % width
        let y = index / width
        let radius = 1.5 * sigma
        let reach = Int(radius * 3) + 1
        var ringGreen: [Float] = []
        var ringRed: [Float] = []
        var sectors = [[Float]](repeating: [], count: 8)
        var inside = (green: 0.0, red: 0.0, count: 0.0)
        for dy in -reach...reach where y + dy >= 0 && y + dy < height {
            for dx in -reach...reach where x + dx >= 0 && x + dx < width {
                let distance = hypot(Double(dx), Double(dy))
                let i = index + dy * width + dx
                if distance <= max(1, radius * 0.7) {
                    inside.green += Double(green[i])
                    inside.red += Double(red[i])
                    inside.count += 1
                } else if distance >= radius * 1.7, distance <= radius * 3, skin[i] {
                    ringGreen.append(green[i])
                    ringRed.append(red[i])
                    let turn = (atan2(Double(dy), Double(dx)) + .pi) / (2 * .pi)
                    sectors[min(7, Int(turn * 8))].append(green[i])
                }
            }
        }
        guard ringGreen.count >= 20, !sectors.contains(where: \.isEmpty) else { return nil }
        let level = Self.percentile(&ringGreen, 0.5)
        let contrast = Double(level) - inside.green / inside.count
        guard contrast >= BlemishDetector.minimumContrast else { return nil }

        var deviations = ringGreen.map { abs($0 - level) }
        let noise = 1.4826 * Double(Self.percentile(&deviations, 0.5))
        guard contrast > 2 * noise else { return nil }
        var crowded = 0
        for index in sectors.indices {
            // A hair, fold or edge leaves the dot through one of the sectors.
            let darkest = Double(level - Self.percentile(&sectors[index], 0.05))
            let average = Double(level) - Double(sectors[index].reduce(0, +)) / Double(sectors[index].count)
            if darkest < 0.9 * contrast, average < 0.6 * contrast { continue }
            // One sector may hold the next pimple of a cluster: a small dark
            // spot, where a fold or an edge darkens the whole sector.
            crowded += 1
            guard crowded == 1, average < 0.3 * contrast, contrast > 0.1, contrast > 2.5 * noise
            else { return nil }
        }
        let redContrast = Double(Self.percentile(&ringRed, 0.5)) - inside.red / inside.count
        let isMole = contrast > 0.28 && redContrast > 0.78 * contrast
        // Blood alone never gets this dark: a nostril, a gap between fingers.
        guard isMole || contrast < 0.7 else { return nil }
        // A small mole by the nose can be as dark as a nostril, so size tells.
        if isMole, sigma >= 0.01 * face,
            nostrils.contains(where: {
                hypot(Double($0.x) - Double(x), Double($0.y) - Double(y)) < 0.09 * face
            })
        {
            return nil
        }
        if isMole, sigma >= 0.006 * face, !nose.isEmpty, nose[index] { return nil }
        return Mark(
            x: Double(x) + 0.5, y: Double(y) + 0.5,
            // The heal is at full strength out to 0.6 of its radius.
            radius: max(0.009 * face, 2.6 * sigma), contrast: contrast,
            isMole: isMole)
    }

    // MARK: - Pixels

    private static func percentile(_ values: inout [Float], _ fraction: Double) -> Float {
        values.sort()
        return values[min(values.count - 1, Int(fraction * Double(values.count)))]
    }

    private static func rasterise(
        _ mask: RenderMask, width: Int, height: Int, origin: CGPoint, scale: Double
    ) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        let t = mask.imageToMask
        for y in 0..<height {
            for x in 0..<width {
                let p = CGPoint(
                    x: Double(origin.x) + (Double(x) + 0.5) / scale,
                    y: Double(origin.y) + (Double(y) + 0.5) / scale
                ).applying(t)
                guard p.x >= 0, p.y >= 0 else { continue }
                let column = Int(p.x)
                let row = Int(p.y)
                guard column < mask.width, row < mask.height else { continue }
                out[y * width + x] = mask.values[row * mask.width + column]
            }
        }
        return out
    }

    /// Grows (or shrinks) the bright area by `distance` pixels.
    private static func spread(
        _ plane: [UInt8], width: Int, height: Int, by distance: Double, shrink: Bool
    ) -> [UInt8] {
        let size = vImagePixelCount(2 * max(1, Int(distance)) + 1)
        var source = plane
        var out = [UInt8](repeating: 0, count: plane.count)
        source.withUnsafeMutableBytes { source in
            out.withUnsafeMutableBytes { out in
                var from = vImage_Buffer(
                    data: source.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width)
                var to = vImage_Buffer(
                    data: out.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width)
                if shrink {
                    vImageMin_Planar8(&from, &to, nil, 0, 0, size, size, vImage_Flags(kvImageNoFlags))
                } else {
                    vImageMax_Planar8(&from, &to, nil, 0, 0, size, size, vImage_Flags(kvImageNoFlags))
                }
            }
        }
        return out
    }

    private static func blurred(
        _ plane: [Float], width: Int, height: Int, sigma: Double
    ) -> [Float] {
        let radius = Int((sigma * 4).rounded(.up))
        var kernel = (-radius...radius).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let total = kernel.reduce(0, +)
        kernel = kernel.map { $0 / total }
        var source = plane
        var out = [Float](repeating: 0, count: plane.count)
        source.withUnsafeMutableBytes { source in
            out.withUnsafeMutableBytes { out in
                var from = vImage_Buffer(
                    data: source.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width * 4)
                var to = vImage_Buffer(
                    data: out.baseAddress, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width * 4)
                vImageSepConvolve_PlanarF(
                    &from, &to, nil, 0, 0, kernel, UInt32(kernel.count), kernel,
                    UInt32(kernel.count), 0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return out
    }
}
