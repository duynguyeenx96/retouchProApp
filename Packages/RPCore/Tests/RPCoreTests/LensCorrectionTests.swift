import CoreGraphics
import Testing

@testable import RPCore

@Suite("Lens correction")
struct LensCorrectionTests {
    /// About what a tele zoom and a wide prime write.
    private static let pincushion = (0..<11).map { 1 + 0.05 * pow((Double($0) + 0.5) / 10, 2) }
    private static let barrel = (0..<16).map { 1 - 0.02 * pow((Double($0) + 0.5) / 15, 2) }
    private static let sizes = [
        CGSize(width: 6000, height: 4000), CGSize(width: 4000, height: 6000),
        CGSize(width: 3000, height: 3000),
    ]

    private func near(_ a: CGPoint, _ b: CGPoint, _ slack: CGFloat = 0.01) -> Bool {
        hypot(a.x - b.x, a.y - b.y) < slack
    }

    @Test("Nothing set changes nothing")
    func neutral() {
        #expect(LensSettings(EditState()).warp(profile: LensProfile(distortion: Self.barrel), imageSize: Self.sizes[0]) == nil)
        var state = EditState()
        state[section: EditState.SectionKey.lens]["profile"] = .bool(true)
        #expect(LensSettings(state).warp(profile: nil, imageSize: Self.sizes[0]) == nil)
        #expect(LensSettings(state).warp(profile: LensProfile(distortion: Array(repeating: 1, count: 11)), imageSize: Self.sizes[0]) == nil)
        #expect(LensSettings(state).warp(profile: LensProfile(distortion: Self.barrel), imageSize: Self.sizes[0]) != nil)
    }

    @Test("The straight picture fills its frame, and touches the photo's edge somewhere",
        arguments: sizes, [-1.0, -0.3, 0, 0.3, 1])
    func noEmptyEdges(size: CGSize, manual: Double) throws {
        for profile in [[], Self.pincushion, Self.barrel] where manual != 0 || !profile.isEmpty {
            let warp = try #require(LensWarp(profile: profile, manual: manual, imageSize: size))
            var gap = Double.infinity
            for step in 0...400 {
                let t = Double(step) / 400
                for edge in [
                    CGPoint(x: size.width * t, y: 0), CGPoint(x: size.width, y: size.height * t),
                ] {
                    let p = warp.toPhoto(edge, imageSize: size)
                    let inside = min(p.x, p.y, size.width - p.x, size.height - p.y)
                    #expect(inside > -0.5, "\(manual) \(edge) \(p)")
                    gap = min(gap, inside)
                }
            }
            #expect(gap < 3, "\(gap) px wasted")
        }
    }

    @Test("Going to the photo and back ends where it began", arguments: [0, 1, 3], [0.0, -7.5])
    func roundTrip(turns: Int, angle: Double) throws {
        let size = Self.sizes[0]
        var crop = PhotoCrop()
        crop.quarterTurns = turns
        crop.angle = angle
        for manual in [-1.0, 0, 1] {
            let warp = LensWarp(profile: Self.pincushion, manual: manual, imageSize: size)
            let frame = CropFrame.cropped(crop, imageSize: size, lens: warp)
            #expect(!frame.isPixelExact)
            for x in stride(from: 0, through: frame.size.width, by: frame.size.width / 7) {
                for y in stride(from: 0, through: frame.size.height, by: frame.size.height / 7) {
                    let point = CGPoint(x: x, y: y)
                    let back = frame.outputPoint(ofImage: frame.imagePoint(point))
                    #expect(near(back, point), "\(point) → \(back)")
                }
            }
        }
    }

    @Test("Plus straightens a barrel: the edge of the picture comes from nearer the middle")
    func direction() throws {
        let size = Self.sizes[0]
        let warp = try #require(LensWarp(profile: [], manual: 1, imageSize: size))
        #expect(warp.table.last! < warp.table.first!)
        let other = try #require(LensWarp(profile: [], manual: -1, imageSize: size))
        #expect(other.table.last! > other.table.first!)
    }

    @Test("A profile is followed: relative to the middle, the table is the profile")
    func followsProfile() throws {
        let size = Self.sizes[0]
        let warp = try #require(LensWarp(profile: Self.pincushion, manual: 0, imageSize: size))
        let scale = warp.table[0]
        for step in stride(from: 4, to: LensWarp.steps, by: 6) {
            let radius = Double(step) / Double(LensWarp.steps - 1)
            let wanted = LensProfile.value(Self.pincushion, at: radius * scale) * scale
            #expect(abs(warp.table[step] / warp.table[0] * LensProfile.value(Self.pincushion, at: 0) - wanted / scale) < 1e-4)
        }
    }

    // MARK: - Perspective (docs/ADR-0047)

    private static let perspectives = [
        LensPerspective(vertical: -1), LensPerspective(vertical: 1), LensPerspective(horizontal: 0.6),
        LensPerspective(aspect: 1), LensPerspective(aspect: -1),
        LensPerspective(vertical: -1, horizontal: 1, aspect: 1),
        LensPerspective(vertical: 0.4, horizontal: -1, aspect: -0.5),
    ]

    @Test("Perspective: no empty edge, none wasted, the middle stays, and back again",
        arguments: sizes, perspectives)
    func perspective(size: CGSize, perspective: LensPerspective) throws {
        for (profile, manual) in [([], 0.0), (Self.pincushion, 0.7), ([], -1)] {
            let warp = try #require(
                LensWarp(profile: profile, manual: manual, perspective: perspective, imageSize: size))
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            #expect(near(warp.toPhoto(middle, imageSize: size), middle))
            var gap = Double.infinity
            for step in 0...200 {
                let t = Double(step) / 200
                for edge in [
                    CGPoint(x: size.width * t, y: 0), CGPoint(x: size.width * t, y: size.height),
                    CGPoint(x: 0, y: size.height * t), CGPoint(x: size.width, y: size.height * t),
                ] {
                    let p = warp.toPhoto(edge, imageSize: size)
                    let inside = min(p.x, p.y, size.width - p.x, size.height - p.y)
                    #expect(inside > -0.5, "\(edge) \(p)")
                    gap = min(gap, inside)
                    #expect(near(warp.fromPhoto(p, imageSize: size), edge))
                }
            }
            if manual == 0 { #expect(gap < 1, "\(gap) px wasted") }
        }
    }

    @Test("Minus on Dọc opens the top out, plus on Ngang the right, plus on Tỉ lệ makes taller")
    func perspectiveDirections() throws {
        let size = Self.sizes[0]
        func width(_ p: LensPerspective, atY y: Double) -> Double {
            let warp = LensWarp(profile: [], manual: 0, perspective: p, imageSize: size)!
            return warp.toPhoto(CGPoint(x: 6000, y: y), imageSize: size).x
                - warp.toPhoto(CGPoint(x: 0, y: y), imageSize: size).x
        }
        // Less of the photo over the same width: larger.
        #expect(width(LensPerspective(vertical: -1), atY: 0) < 0.8 * width(LensPerspective(vertical: -1), atY: 4000))
        #expect(width(LensPerspective(vertical: 1), atY: 0) > 1.2 * width(LensPerspective(vertical: 1), atY: 4000))
        func height(atX x: Double) -> Double {
            let warp = LensWarp(
                profile: [], manual: 0, perspective: LensPerspective(horizontal: 1), imageSize: size)!
            return warp.toPhoto(CGPoint(x: x, y: 4000), imageSize: size).y
                - warp.toPhoto(CGPoint(x: x, y: 0), imageSize: size).y
        }
        #expect(height(atX: 6000) < 0.8 * height(atX: 0))
        // + narrower: the whole width of the photo, but not the whole height.
        #expect(abs(width(LensPerspective(aspect: 1), atY: 0) - 6000) < 1)
    }

    @Test("A turned photo is corrected the way it stands on screen", arguments: 0..<4)
    func perspectiveOnTurnedPhoto(turns: Int) throws {
        var state = EditState()
        state.crop.quarterTurns = turns
        state.setSlider(LensSettings.Key.vertical, in: EditState.SectionKey.lens, to: -80)
        state.setSlider(LensSettings.Key.horizontal, in: EditState.SectionKey.lens, to: 30)
        state.setSlider(LensSettings.Key.aspect, in: EditState.SectionKey.lens, to: 50)
        let shown = CGSize(width: 6000, height: 4000)
        let stored = turns % 2 == 0 ? shown : CGSize(width: 4000, height: 6000)
        let frame = CropFrame.cropped(
            state.crop, imageSize: stored,
            lens: LensSettings(state).warp(profile: nil, imageSize: stored))
        let wanted = LensWarp(
            profile: [], manual: 0,
            perspective: LensPerspective(vertical: -0.8, horizontal: 0.3, aspect: 0.5),
            imageSize: shown)!
        for point in [CGPoint(x: 100, y: 200), CGPoint(x: 5900, y: 300), CGPoint(x: 2000, y: 3900)] {
            let photo = frame.imagePoint(point)
            let onScreen = photo.applying(frame.toImage.inverted())
            #expect(near(onScreen, wanted.toPhoto(point, imageSize: shown), 0.5))
        }
        #expect(LensSettings(state.withoutCrop).perspective.isIdentity)
    }

    @Test("Turning a straightened photo turns the picture and does not bend it", arguments: 0..<4, 0..<4)
    func turningKeepsPerspective(from: Int, to: Int) {
        var state = EditState()
        state.crop.quarterTurns = from
        for (key, value) in zip(LensSettings.Key.perspective, [-80.0, 30, 50]) {
            state.setSlider(key, in: EditState.SectionKey.lens, to: value)
        }
        let before = LensSettings(state).perspective
        var crop = state.crop
        crop.quarterTurns = to
        state.replaceCrop(crop)
        #expect(state.crop == crop && LensSettings(state).perspective == before)
        crop.quarterTurns = from
        state.replaceCrop(crop)
        #expect(state[section: EditState.SectionKey.lens].slider(LensSettings.Key.vertical) == -80)
    }

    @Test("The box around a face holds all of it")
    func box() throws {
        let size = Self.sizes[0]
        let warp = LensWarp(profile: [], manual: 1, imageSize: size)
        let frame = CropFrame.cropped(PhotoCrop(), imageSize: size, lens: warp)
        let rect = CGRect(x: 200, y: 200, width: 1500, height: 1200)
        let box = frame.outputRect(ofImage: rect).insetBy(dx: -1, dy: -1)
        for step in 0...50 {
            let p = frame.outputPoint(ofImage: CGPoint(x: rect.minX + rect.width * Double(step) / 50, y: rect.minY))
            #expect(box.contains(p))
        }
        #expect(frame.withoutLens.outputRect(ofImage: rect) == rect)
    }

    @Test("It stays with the photo's settings: pasted, never in a preset")
    func travels() {
        var state = EditState()
        state[section: EditState.SectionKey.lens]["profile"] = .bool(true)
        state.setSlider(LensSettings.Key.distortion, in: EditState.SectionKey.lens, to: -140)
        state.setSlider(LensSettings.Key.defringeGreen, in: EditState.SectionKey.lens, to: -5)
        #expect(LensSettings(state).distortion == -100)
        #expect(LensSettings(state).defringeGreen == 0)
        #expect(Preset(name: "p", from: state.flattenedForPreset).isEmpty)
        #expect(EditState().applying(Preset(name: "copy", from: state)) == state)
        #expect(!EditState.SectionKey.all.contains(EditState.SectionKey.lens))
        let rendered = state.withoutCrop
        #expect(LensSettings(rendered).distortion == 0 && LensSettings(rendered).usesProfile)
    }
}
