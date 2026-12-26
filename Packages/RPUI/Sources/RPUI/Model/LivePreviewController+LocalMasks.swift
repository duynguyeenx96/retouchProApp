import CoreGraphics
import Foundation
import RPCore
import RPEngine

/// Where one mask works, and what it was worked out from.
struct LocalCoverage {
    var parts: [MaskPart]
    /// `nil` when the photo has nothing of the kind, or while it is being looked for.
    var mask: RenderMask?
    var isDone: Bool
}

/// Somebody the user can pick for a mask.
struct PersonCard: Identifiable, @unchecked Sendable {
    let id: Int
    let place: CGPoint
    let portrait: CGImage?
    /// What there is to see of them.
    let kinds: [MaskPart.Kind]

    static func cards(_ builder: LocalMaskBuilder) -> [PersonCard] {
        builder.sources.people.enumerated().map { index, person in
            PersonCard(
                id: index, place: person.centre, portrait: portrait(person, builder.sources),
                kinds: MaskPart.Kind.ofPerson.filter { builder.has($0, person: index) })
        }
    }

    /// The face, or the top of a body whose face was not found.
    private static func portrait(_ person: MaskedPerson, _ sources: LocalMaskSources) -> CGImage? {
        let (width, height) = (CGFloat(sources.image.width), CGFloat(sources.image.height))
        var centre = CGPoint(x: person.centre.x * width, y: person.centre.y * height)
        var side = height * 0.2
        if let face = person.face {
            side = sources.faces[face].faceWidth * 2
        } else if let head = top(of: person.region) {
            centre = CGPoint(x: head.midX, y: head.midY)
            side = head.width
        }
        side = min(max(side, 16), width, height).rounded()
        let square = CGRect(
            x: min(max(0, centre.x - side / 2), width - side).rounded(),
            y: min(max(0, centre.y - side / 2), height - side).rounded(),
            width: side, height: side)
        guard let crop = sources.image.cropping(to: square),
            let context = CGContext(
                data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // Its own small picture: a crop would keep the whole photo in memory.
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 96, height: 96))
        return context.makeImage()
    }

    /// A square round the upper quarter of what `region` covers, in image pixels.
    static func top(of region: RenderMask) -> CGRect? {
        let rows = (0..<region.height).filter { y in
            region.values[y * region.width..<(y + 1) * region.width].contains { $0 > 127 }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        let side = max(4, (last - first + 1) / 4)
        var (sum, count) = (0, 0)
        for y in first..<min(region.height, first + side) {
            for x in 0..<region.width where region.values[y * region.width + x] > 127 {
                sum += x
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return CGRect(
            x: Double(sum) / Double(count) - Double(side) / 2, y: Double(first),
            width: Double(side), height: Double(side)
        ).applying(region.maskToImage)
    }
}

/// The masks of the open photo (docs/ADR-0065).
extension LivePreviewController {

    public var people: [MaskedPerson] { localMaskBuilder?.sources.people ?? [] }

    /// Every mask that changes the picture has its region.
    var localMasksReady: Bool {
        editState.localMasks.allSatisfy { $0.isNeutral || localCoverage[$0.id]?.isDone == true }
    }

    /// The photo has nothing this mask asks for.
    public func isMissing(_ mask: LocalMask) -> Bool {
        guard let found = localCoverage[mask.id], found.isDone else { return false }
        return found.mask == nil && localBrushes[mask.id]?.isEmpty != false
    }

    /// Looks for the people in the open photo, once.
    public func findPeople() async {
        guard localMaskBuilder == nil, !isFindingPeople, shotMasksReady, let picture,
            let hash = openContentHash
        else { return }
        isFindingPeople = true
        defer { isFindingPeople = false }
        let (faces, subject, provider) = (faces, subjectMask, subjectProvider)
        let erased = erasedArea
        let (builder, cards) = await Task.detached(priority: .userInitiated) {
            let builder = LocalMaskBuilder(
                await LocalMaskSources.find(
                    in: picture, contentHash: hash, faces: faces, subject: subject,
                    provider: provider), erased: erased)
            return (builder, PersonCard.cards(builder))
        }.value
        // The photo may have changed meanwhile; the new one asks for itself.
        guard openContentHash == hash else { return }
        localMaskBuilder =
            erased == erasedArea ? builder : LocalMaskBuilder(builder.sources, erased: erasedArea)
        personCards = cards
        Self.log.log("masks: \(builder.sources.people.count, privacy: .public) people")
        refreshLocalMasks()
    }

    /// Works out the regions the document asks for and does not have yet.
    func refreshLocalMasks() {
        let masks = editState.localMasks
        let known = Set(masks.map(\.id))
        if localCoverage.keys.contains(where: { !known.contains($0) }) {
            localCoverage = localCoverage.filter { known.contains($0.key) }
        }
        if paintedMask == nil, paintedMasks != Set(localBrushes.keys) { replayMaskCorrections() }
        let wanted = masks.filter {
            localCoverage[$0.id]?.parts != $0.parts && (!$0.isNeutral || $0.id == tintedMask)
        }
        guard !wanted.isEmpty, let hash = openContentHash else { return }
        guard let builder = localMaskBuilder else {
            // Tried again when the photo's own masks are ready, and when people are found.
            Task { await findPeople() }
            return
        }
        for mask in wanted {
            // What was there stays on screen until the new region is ready.
            localCoverage[mask.id] = LocalCoverage(
                parts: mask.parts, mask: localCoverage[mask.id]?.mask, isDone: false)
        }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                wanted.map { ($0, builder.coverage(of: $0)) }
            }.value
            guard openContentHash == hash else { return }
            for (mask, region) in found where localCoverage[mask.id]?.parts == mask.parts {
                localCoverage[mask.id] = LocalCoverage(
                    parts: mask.parts, mask: region, isDone: true)
            }
            invalidate()
        }
    }

    // MARK: - Correcting a mask with the brush

    public func beginMaskCorrection(
        at point: CGPoint, of mask: LocalMask.ID, settings: ManualMaskBrushSettings
    ) {
        guard let session = correction(of: mask) else { return }
        paintedMask = mask
        session.beginStroke(
            radius: settings.radiusInMaskPixels, hardness: settings.hardnessFraction,
            flow: settings.flowFraction, mode: settings.mode, at: BrushPoint(location: point))
        invalidate()
    }

    public func extendMaskCorrection(to point: CGPoint) {
        guard let paintedMask else { return }
        localBrushes[paintedMask]?.extendStroke(to: BrushPoint(location: point))
        invalidate()
    }

    public func endMaskCorrection() -> (stroke: BrushStroke, mask: LocalMask.ID)? {
        guard let id = paintedMask, let session = localBrushes[id] else { return nil }
        paintedMask = nil
        guard let finished = session.endStroke() else { return nil }
        var stroke = finished.normalized(imageSize: session.pixelSize, target: .region)
        stroke.maskID = id
        manualMaskDocument.append(stroke)
        invalidate()
        return (finished, id)
    }

    private func correction(of mask: LocalMask.ID) -> SkinRegionSession? {
        if let session = localBrushes[mask] { return session }
        guard let size = manualMaskPixelSize else { return nil }
        do {
            localBrushes[mask] = try SkinRegionSession(
                context: renderer.context, width: Int(size.width), height: Int(size.height))
        } catch {
            Self.log.error(
                "mask brush failed: \(String(describing: error), privacy: .public)")
        }
        return localBrushes[mask]
    }

    /// The masks that somebody has painted on.
    private var paintedMasks: Set<LocalMask.ID> {
        Set(manualMaskDocument.painting(.region).compactMap(\.maskID))
            .intersection(editState.localMasks.map(\.id))
    }

    func replayMaskCorrections() {
        let painted = paintedMasks
        let strokes = Dictionary(
            grouping: manualMaskDocument.painting(.region), by: { $0.maskID ?? "" }
        ).filter { painted.contains($0.key) }
        localBrushes = localBrushes.filter { strokes[$0.key] != nil }
        for (id, strokes) in strokes {
            guard let session = correction(of: id) else { continue }
            let wanted = strokes.map { BrushStroke($0, imageSize: session.pixelSize) }
            guard session.strokes != wanted else { continue }
            do {
                try session.replaceStrokes(wanted)
            } catch {
                Self.log.error(
                    "mask brush replay failed: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
