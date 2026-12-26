import CoreGraphics
import Foundation
import RPCore

/// Somebody in the photo, and where they are (docs/ADR-0065).
public struct MaskedPerson: Sendable, Equatable {
    public var region: RenderMask
    /// The middle of the face, or of the body where no face was found, 0–1.
    public var centre: CGPoint
    /// Into the faces the people were found with.
    public var face: Int?

    public init(region: RenderMask, centre: CGPoint, face: Int? = nil) {
        self.region = region
        self.centre = centre
        self.face = face
    }
}

/// What the masks of a photo are made of.
public struct LocalMaskSources: Sendable {
    public var image: CGImage
    /// From left to right.
    public var people: [MaskedPerson]
    public var subject: RenderMask?
    public var faces: [FaceRenderInput]
    public var parts: BodyParts?
    public var bodySkin: RenderMask?

    public init(
        image: CGImage, people: [MaskedPerson] = [], subject: RenderMask? = nil,
        faces: [FaceRenderInput] = [], parts: BodyParts? = nil, bodySkin: RenderMask? = nil
    ) {
        self.image = image
        self.people = people
        self.subject = subject
        self.faces = faces
        self.parts = parts
        self.bodySkin = bodySkin
    }
}

extension LocalMaskSources {
    /// Everything the masks of `image` can ask for. What one model cannot find is left out,
    /// so the masks that do not need it still work.
    public static func find(
        in image: PreviewImage, contentHash: String, faces: [FaceRenderInput],
        subject known: RenderMask?, provider: any SubjectMaskProviding,
        quality: SubjectMaskQuality = .balanced
    ) async -> LocalMaskSources {
        async let regions = provider.people(for: image, contentHash: contentHash)
        var subject = known
        if subject == nil {
            subject = try? await provider.subjectMask(
                for: image, contentHash: contentHash, quality: quality)
        }
        let parts = try? await BodySkinFinder.parts(
            from: provider, image: image, faces: faces, subject: subject)
        let bodySkin = try? BodySkinFinder.mask(
            image: image.cgImage, faces: faces, subject: subject, parts: parts ?? nil)
        let people = PeopleSorter.people(
            regions: (try? await regions) ?? [], subject: subject, faces: faces,
            imageSize: image.pixelSize)
        return LocalMaskSources(
            image: image.cgImage, people: people, subject: subject, faces: faces,
            parts: parts ?? nil, bodySkin: bodySkin?.mask)
    }
}

/// Turns ``MaskPart``s into coverage. Slow parts are worked out once per photo.
public final class LocalMaskBuilder: @unchecked Sendable {
    public static let maskKinds: Set<RenderMaskKind> = [
        .skin, .nose, .hair, .headCover, .eyes, .brows, .lips, .mouth, .eyeglasses,
    ]
    /// Of the photo's longer side. Fine enough for strands at the edge of a head.
    static let gridSide = 1536

    public let sources: LocalMaskSources
    public let erased: ErasedArea?
    public let width: Int
    public let height: Int
    private let toImage: CGAffineTransform

    private let lock = NSLock()
    private var planes: [String: [Float]] = [:]

    /// - Parameter erased: nobody is where something was deleted.
    public init(_ sources: LocalMaskSources, erased: ErasedArea? = nil) {
        self.sources = sources
        self.erased = erased
        let size = CGSize(width: sources.image.width, height: sources.image.height)
        let scale = min(1, Double(Self.gridSide) / max(size.width, size.height, 1))
        width = max(1, Int((size.width * scale).rounded()))
        height = max(1, Int((size.height * scale).rounded()))
        toImage = CGAffineTransform(
            scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height))
    }

    // MARK: - Whole masks

    /// Where `mask` works, without its strokes and before it is inverted. `nil` where the
    /// photo has nothing of what it asks for.
    public func coverage(of mask: LocalMask) -> RenderMask? {
        var total = [Float](repeating: 0, count: width * height)
        var found = false
        for part in mask.parts {
            guard let plane = plane(of: part) else { continue }
            if part.removes {
                for i in total.indices { total[i] *= 1 - plane[i] }
            } else {
                found = true
                for i in total.indices where plane[i] > total[i] { total[i] = plane[i] }
            }
        }
        guard found else { return nil }
        return RenderMask(
            width: width, height: height, values: total.map { UInt8($0 * 255 + 0.5) },
            maskToImage: toImage)
    }

    /// The coverage of every mask of `state` that changes the picture.
    public func coverage(of state: EditState) -> [LocalMask.ID: RenderMask] {
        state.localMasks.filter { !$0.isNeutral }.reduce(into: [:]) {
            $0[$1.id] = coverage(of: $1)
        }
    }

    /// Whether the photo has `kind` of this person at all.
    public func has(_ kind: MaskPart.Kind, person: Int?) -> Bool {
        guard let plane = plane(of: MaskPart(kind, person: person)) else { return false }
        // Eyes in a full-length photo are a few dozen of these pixels.
        var sum: Float = 0
        for value in plane { sum += value }
        return sum > 12
    }

    /// Who `part` is about in this photo.
    public func person(of part: MaskPart) -> Int? {
        guard let index = part.person else { return nil }
        if let place = part.place {
            let nearest = sources.people.enumerated().min {
                Self.distance($0.element.centre, place) < Self.distance($1.element.centre, place)
            }
            if let nearest, Self.distance(nearest.element.centre, place) < 0.1 {
                return nearest.offset
            }
        }
        return sources.people.indices.contains(index) ? index : nil
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: - Parts

    private func plane(of part: MaskPart) -> [Float]? {
        switch part.kind {
        case .object: return filled(part.outline)
        case .brush: return [Float](repeating: 0, count: width * height)
        case .background:
            guard let everyone = everyone() else { return nil }
            return everyone.map { 1 - $0 }
        default:
            guard part.person != nil else {
                return part.kind == .person ? everyone() : body(part.kind, person: nil)
            }
            guard let person = person(of: part) else { return nil }
            return part.kind == .person ? region(person) : body(part.kind, person: person)
        }
    }

    private func known(_ key: String, _ make: () -> [Float]?) -> [Float]? {
        lock.lock()
        let plane = planes[key]
        lock.unlock()
        if let plane { return plane.isEmpty ? nil : plane }
        let made = make()
        lock.lock()
        planes[key] = made ?? []
        lock.unlock()
        return made
    }

    private func left(of plane: [Float]) -> [Float] {
        guard let erased else { return plane }
        var plane = plane
        for i in plane.indices where plane[i] > 0 {
            let at = CGPoint(
                x: (Double(i % width) + 0.5) / Double(width),
                y: (Double(i / width) + 0.5) / Double(height))
            plane[i] *= Float(1 - erased.covers(at))
        }
        return plane
    }

    private func region(_ person: Int) -> [Float]? {
        known("person \(person)") { left(of: sampled([sources.people[person].region])) }
    }

    private func everyone() -> [Float]? {
        known("everyone") {
            let masks = sources.people.map(\.region) + [sources.subject].compactMap { $0 }
            guard !masks.isEmpty else { return nil }
            let plane = left(of: sampled(masks))
            return plane.contains { $0 > 0.5 } ? plane : nil
        }
    }

    private func body(_ kind: MaskPart.Kind, person: Int?) -> [Float]? {
        known("\(kind.rawValue) \(person.map(String.init) ?? "all")") {
            let all = sources.faces
            let faces: [FaceRenderInput]
            if let person {
                faces = sources.people[person].face.map { [all[$0]] } ?? []
            } else {
                faces = all
            }
            func ofFaces(_ kinds: RenderMaskKind...) -> [Float]? {
                let masks = faces.flatMap { face in kinds.compactMap { face.masks[$0] } }
                return masks.isEmpty ? nil : left(of: sampled(masks))
            }
            switch kind {
            case .faceSkin: return ofFaces(.skin, .nose).map(uncovered)
            case .eyes: return ofFaces(.eyes)
            case .brows: return ofFaces(.brows)
            case .lips: return ofFaces(.lips)
            case .teeth: return ofFaces(.mouth).map(teeth)
            case .hair, .bodySkin, .clothes:
                guard let shares = shares(), let who = person.map(region) ?? everyone() else {
                    return nil
                }
                let share =
                    kind == .hair ? shares.hair : kind == .bodySkin ? shares.skin : shares.covering
                return zip(share, who).map { $0 * $1 }
            case .person, .background, .object, .brush: return nil
            }
        }
    }

    private var bodyShares: (hair: [Float], skin: [Float], covering: [Float])?

    /// What each pixel of a person is, adding up to 1. The model's own numbers fade out
    /// towards the edge of the body, where the person's outline is the sharper one.
    private func shares() -> (hair: [Float], skin: [Float], covering: [Float])? {
        lock.lock()
        let done = bodyShares
        lock.unlock()
        if let done { return done }
        guard let parts = sources.parts else { return nil }
        let masks = sources.faces.flatMap { face in
            [.skin, .nose, .eyes, .brows, .lips, .mouth, .eyeglasses].compactMap { face.masks[$0] }
        }
        let face = uncovered(sampled(masks))
        let strands = sampled(sources.faces.compactMap { $0.masks[.hair] })
        var hair = sampled([parts.hair])
        var skin = sampled([parts.skin])
        var covering = sampled([parts.covering])
        let found = sources.bodySkin.map { sampled([$0]) }
        for i in hair.indices {
            // The face model sees strands the other does not, and takes a bright shoulder
            // or a sleeve for hair now and then.
            let sure = max(skin[i], covering[i])
            hair[i] = max(hair[i], strands[i] * (1 - min(1, max(0, (sure - 0.7) / 0.2))))
            if let found { skin[i] = max(skin[i] * 0.5, found[i]) }
            let sum = hair[i] + skin[i] + covering[i] + face[i]
            guard sum > 0.05 else {
                (hair[i], skin[i], covering[i]) = (0, 0, 0)
                continue
            }
            // A clear winner takes the pixel; between two the edge stays soft.
            let k = 1 / sum
            hair[i] = Self.firm(hair[i] * k)
            skin[i] = Self.firm(skin[i] * k)
            covering[i] = Self.firm(covering[i] * k)
        }
        lock.lock()
        bodyShares = (hair, skin, covering)
        lock.unlock()
        return (hair, skin, covering)
    }

    /// `face` without the sleeve or the hat before it, which the face model takes for skin
    /// (docs/ADR-0068; the same rule as `rp_body_skin_union`).
    private func uncovered(_ face: [Float]) -> [Float] {
        guard let covering = sources.parts?.covering else { return face }
        return zip(face, sampled([covering])).map { face, covering in
            let t = min(max((covering - 0.35) / 0.35, 0), 1)
            return face * (1 - t * t * (3 - 2 * t))
        }
    }

    private static func firm(_ value: Float) -> Float {
        let t = min(max((value - 0.2) / 0.6, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The bright, colourless part of an open mouth.
    private func teeth(_ mouth: [Float]) -> [Float] {
        guard let pixels = try? BodySkinFinder.pixels(of: sources.image, width: width, height: height)
        else { return mouth }
        var out = mouth
        for i in out.indices where out[i] > 0 {
            let (r, g, b) = (Float(pixels[4 * i]), Float(pixels[4 * i + 1]), Float(pixels[4 * i + 2]))
            let top = max(r, g, b)
            let colour = top > 0 ? (top - min(r, g, b)) / top : 0
            let bright = min(max((top / 255 - 0.32) / 0.2, 0), 1)
            let plain = min(max((0.55 - colour) / 0.2, 0), 1)
            out[i] *= bright * plain
        }
        return out
    }

    private func filled(_ outline: [[CGPoint]]) -> [Float]? {
        guard let mask = MaskOutline.filled(outline, width: width, height: height) else { return nil }
        return mask.map { Float($0) / 255 }
    }

    /// The largest of `masks` at each pixel, read between their own pixels, 0…1.
    private func sampled(_ masks: [RenderMask]) -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        for mask in masks where mask.width > 1 && mask.height > 1 {
            let t = toImage.concatenating(mask.imageToMask)
            let box = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
                .applying(t.inverted())
                .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
            guard !box.isEmpty else { continue }
            let columns = Int(box.minX)..<min(width, Int(box.maxX))
            let (maxU, maxV) = (Float(mask.width - 1), Float(mask.height - 1))
            let (a, b, c, d) = (Float(t.a), Float(t.b), Float(t.c), Float(t.d))
            let (tx, ty) = (Float(t.tx), Float(t.ty))
            let stride = mask.width
            mask.values.withUnsafeBufferPointer { values in
                out.withUnsafeMutableBufferPointer { out in
                    for y in Int(box.minY)..<min(height, Int(box.maxY)) {
                        for x in columns {
                            let (px, py) = (Float(x) + 0.5, Float(y) + 0.5)
                            let u = a * px + c * py + tx - 0.5
                            let v = b * px + d * py + ty - 0.5
                            guard u >= -0.5, v >= -0.5, u <= maxU + 0.5, v <= maxV + 0.5 else {
                                continue
                            }
                            let (cu, cv) = (min(max(u, 0), maxU), min(max(v, 0), maxV))
                            let i = min(Int(cu), stride - 2)
                            let j = min(Int(cv), mask.height - 2)
                            let (fx, fy) = (cu - Float(i), cv - Float(j))
                            let at = j * stride + i
                            let top = Float(values[at]) * (1 - fx) + Float(values[at + 1]) * fx
                            let low =
                                Float(values[at + stride]) * (1 - fx)
                                + Float(values[at + stride + 1]) * fx
                            let value = (top * (1 - fy) + low * fy) / 255
                            if value > out[y * width + x] { out[y * width + x] = value }
                        }
                    }
                }
            }
        }
        return out
    }
}

public enum MaskOutline {
    /// Coverage inside closed lines, 0–1 across and down; a line within a line is a hole.
    public static func filled(_ outline: [[CGPoint]], width: Int, height: Int) -> [UInt8]? {
        let path = CGMutablePath()
        for line in outline where line.count > 2 {
            path.addLines(
                between: line.map {
                    // Core Graphics counts from the bottom.
                    CGPoint(x: $0.x * CGFloat(width), y: (1 - $0.y) * CGFloat(height))
                })
            path.closeSubpath()
        }
        guard !path.isEmpty, width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            return true
        }
        return drawn ? bytes : nil
    }
}
