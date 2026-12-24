import CoreGraphics
import Foundation
import RPCore
import Testing

@testable import RPEngine

/// docs/ADR-0043: the profile in the file, and what the lens node does with it.
@Suite("Lens correction", .serialized)
struct LensRenderNodeTests {
    private static let lens = EditState.SectionKey.lens
    private let width = 1800
    private let height = 1200

    private func state(_ sliders: [String: Double] = [:], profile: Bool = false) -> EditState {
        var state = EditState()
        for (key, value) in sliders { state.setSlider(key, in: Self.lens, to: value) }
        if profile { state[section: Self.lens][LensSettings.Key.profile] = .bool(true) }
        return state
    }

    private func render(
        _ state: EditState, profile: LensProfile? = nil, _ colour: (Double, Double) -> SIMD3<Double>
    ) throws -> (Int, Int) -> SIMD3<Double> {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = colour(Double(x) + 0.5, Double(y) + 0.5)
                for i in 0..<3 { pixels[(y * width + x) * 4 + i] = Float(c[i]) }
            }
        }
        var request = RenderRequest(editState: state)
        request.lensProfile = profile
        let out = try RenderGraph.standard(context: context).renderPixels(
            pixels, width: width, height: height, request: request
        ).pixels
        return { x, y in
            let at = (y * width + x) * 4
            return SIMD3(Double(out[at]), Double(out[at + 1]), Double(out[at + 2]))
        }
    }

    @Test("Runs only when something is asked and there is something to do")
    func active() throws {
        let context = try #require(SpikeS3Support.context)
        let flags = RPEngineTestFlags.enterColorRenderGraph()
        defer { flags.leave { RPEngineFeatureFlags.disableColorRenderGraph() } }
        let node = try LensRenderNode(context: context)
        let fringed = LensProfile(red: [1, 1.0002], blue: [1, 0.9998])
        func isActive(_ state: EditState, _ profile: LensProfile?) -> Bool {
            var request = RenderRequest(editState: state)
            request.lensProfile = profile
            return node.isActive(for: request)
        }
        #expect(!isActive(state(), fringed), "the switch is off")
        #expect(!isActive(state(profile: true), nil))
        #expect(!isActive(state(profile: true), LensProfile(red: [1, 1], blue: [1, 1])))
        #expect(isActive(state(profile: true), fringed))
        #expect(!isActive(state([LensSettings.Key.midpoint: 40]), fringed), "a place, no amount")
        #expect(!isActive(state([LensSettings.Key.distortion: 40]), nil), "not this node's")
        #expect(isActive(state([LensSettings.Key.defringeGreen: 10]), nil))
    }

    @Test("Red and blue go back over green")
    func colours() throws {
        let profile = LensProfile(
            red: Array(repeating: 1.0008, count: 11), blue: Array(repeating: 0.9994, count: 11))
        let middle = SIMD2(Double(width), Double(height)) / 2
        func grey(_ x: Double, _ y: Double) -> Double { 0.5 + 0.3 * sin(x / 6) * cos(y / 7) }
        func shifted(_ x: Double, _ y: Double, _ by: Double) -> Double {
            let p = (SIMD2(x, y) - middle) / by + middle
            return grey(p.x, p.y)
        }
        let photo: (Double, Double) -> SIMD3<Double> = { x, y in
            SIMD3(shifted(x, y, 1.0008), grey(x, y), shifted(x, y, 0.9994))
        }
        let before = photo(1700.5, 1100.5)
        #expect(abs(before.x - before.y) > 0.02, "a fringe to begin with")
        let after = try render(state(profile: true), profile: profile, photo)
        for (x, y) in [(1700, 1100), (60, 40), (900, 30), (1720, 610)] {
            let c = after(x, y)
            #expect(abs(c.x - c.y) < 0.004 && abs(c.z - c.y) < 0.004, "(\(x), \(y)) \(c)")
        }
    }

    @Test("A coloured line along a bright edge goes; a coloured thing stays")
    func defringe() throws {
        let purple = SIMD3(0.55, 0.3, 0.7)
        let green = SIMD3(0.35, 0.6, 0.38)
        // Dark | 2 px of fringe | white, a wide purple cloth, and a green one.
        let photo: (Double, Double) -> SIMD3<Double> = { x, y in
            if y > 1000 { return x < 900 ? purple : green }
            switch x {
            case ..<600: return SIMD3(repeating: 0.12)
            case ..<602: return purple
            case ..<1200: return SIMD3(repeating: 0.95)
            case ..<1202: return green
            default: return SIMD3(repeating: 0.12)
            }
        }
        func spread(_ c: SIMD3<Double>) -> Double { c.max() - c.min() }
        let both = try render(state(["defringePurple": 100, "defringeGreen": 100]), photo)
        for x in [600, 601, 1200, 1201] {
            #expect(spread(both(x, 400)) < 0.03, "x \(x): \(both(x, 400))")
        }
        for (x, y) in [(400, 1100), (1500, 1100), (898, 1100), (400, 1001), (1500, 1002)] {
            #expect(spread(both(x, y)) > 0.22, "(\(x), \(y)): \(both(x, y))")
        }
        #expect(abs(both(300, 400).x - 0.12) < 0.002 && abs(both(900, 400).x - 0.95) < 0.002)
        let purpleOnly = try render(state(["defringePurple": 100]), photo)
        #expect(spread(purpleOnly(601, 400)) < 0.03 && spread(purpleOnly(1201, 400)) > 0.2)
        let half = try render(state(["defringePurple": 50]), photo)
        #expect(abs(spread(half(601, 400)) - 0.2) < 0.03)
    }

    @Test("A fringe is what neither side has: brown hair keeps its brown, a red cord its red")
    func fringeBesideColours() throws {
        let hair = SIMD3(0.28, 0.23, 0.17)
        let white = SIMD3(0.88, 0.9, 0.92)
        let cord = SIMD3(0.8, 0.06, 0.1)
        let petal = SIMD3(0.95, 0.6, 0.72)
        let vein = SIMD3(0.85, 0.35, 0.55)
        let leaf = SIMD3(0.3, 0.55, 0.2)
        // Hair | 3 px between the two, too purple | white; a cord on white; a vein in
        // a petal; a leaf before the dark.
        let photo: (Double, Double) -> SIMD3<Double> = { x, _ in
            switch x {
            case ..<300: return hair
            case ..<303: return (hair + white) / 2 + SIMD3(0.06, -0.02, 0.06)
            case ..<700: return white
            case ..<705: return cord
            case ..<1000: return white
            case ..<1100: return petal
            case ..<1104: return vein
            case ..<1200: return petal
            case ..<1400: return SIMD3(repeating: 0.1)
            case ..<1405: return leaf
            default: return SIMD3(repeating: 0.1)
            }
        }
        let out = try render(state(["defringePurple": 100, "defringeGreen": 100]), photo)
        func cast(_ c: SIMD3<Double>) -> Double { (c.x + c.z) / 2 - c.y }
        #expect(cast(photo(302, 0)) > 0.07)
        for x in 300...302 {
            #expect(abs(cast(out(x, 600))) < 0.02, "x \(x): \(out(x, 600))")
        }
        for x in [298, 702, 1102, 1402] {
            let was = photo(Double(x) + 0.5, 0)
            let now = out(x, 600)
            #expect((now - was).max() < 0.01 && (was - now).max() < 0.01, "x \(x): \(now)")
        }
    }

    @Test("Measures the fringes, and not what is coloured itself")
    func measured() throws {
        let context = try #require(SpikeS3Support.context)
        func measure(_ colour: (Int, Int) -> SIMD3<Double>) throws -> LensFringes {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let c = colour(x, y)
                    for i in 0..<3 { bytes[(y * width + x) * 4 + i] = UInt8((c[i] * 255).rounded()) }
                }
            }
            let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
            let image = try #require(
                CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent))
            return try LensFringes.measure(image, profile: nil, context: context)
        }
        let dark = SIMD3(repeating: 0.12)
        let white = SIMD3(repeating: 0.92)
        func edge(_ line: SIMD3<Double>) -> (Int, Int) -> SIMD3<Double> {
            { x, _ in x < 600 ? dark : x < 602 ? line : white }
        }
        let clean = try measure(edge((dark + white) / 2))
        #expect(clean == LensFringes(purple: 0, green: 0))
        // 2 of 1800 columns are 11 ten-thousandths.
        let purple = try measure(edge(SIMD3(0.6, 0.4, 0.65)))
        #expect(purple.purple > 9 && purple.purple < 13 && purple.green == 0, "\(purple)")
        let green = try measure(edge(SIMD3(0.4, 0.6, 0.45)))
        #expect(green.green > 9 && green.green < 13 && green.purple == 0, "\(green)")
        let cloth = try measure { x, _ in
            x < 600 ? dark : x < 602 ? SIMD3(0.6, 0.4, 0.65) : x < 640 ? SIMD3(0.6, 0.4, 0.65) : white
        }
        #expect(cloth.purple < 1, "\(cloth)")

        #expect(AutoAdjustment.defringe(clean) == clean)
        #expect(AutoAdjustment.defringe(LensFringes(purple: 3.6, green: 9)).purple == 0)
        #expect(AutoAdjustment.defringe(LensFringes(purple: 3.6, green: 9)).green == 80)
    }

    @Test("Plus lifts the corners, minus darkens them, the middle stays")
    func vignette() throws {
        func grey(_ sliders: [String: Double]) throws -> (Int, Int) -> SIMD3<Double> {
            try render(state(sliders)) { _, _ in SIMD3(0.5, 0.4, 0.3) }
        }
        let up = try grey(["vignette": 50])
        let down = try grey(["vignette": -50])
        #expect(up(10, 10).x > 0.65 && down(10, 10).x < 0.38)
        for out in [up, down] { #expect(abs(out(900, 600).x - 0.5) < 0.002) }
        // Same hue: light in the same proportion.
        func linear(_ v: Double) -> Double { pow((v + 0.055) / 1.055, 2.4) }
        let c = up(10, 10)
        #expect(abs(linear(c.x) / linear(c.z) - linear(0.5) / linear(0.3)) < 0.05)
        // The midpoint moves it out.
        let far = try grey(["vignette": 50, "vignetteMidpoint": 80])
        #expect(far(400, 260).x < up(400, 260).x - 0.01)
        // Nothing goes past white, or changes colour getting there.
        let bright = try render(state(["vignette": 100])) { _, _ in SIMD3(0.98, 0.9, 0.8) }
        #expect(bright(5, 5).max() <= 1.0001 && bright(5, 5).z < 0.85)
    }

    // MARK: - Reading the file

    /// A little RAW file: a header, IFD0 with a SubIFD, and the tables in it.
    private func file(
        little: Bool, distortion: [Int], falloff: [Int], fringes: [Int]
    ) -> Data {
        var bytes = [UInt8]()
        func put(_ value: Int, _ size: Int) {
            let all = (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
            bytes += little ? all : all.reversed()
        }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) {
            put(tag, 2); put(type, 2); put(count, 4); put(value, 4)
        }
        bytes += little ? [0x49, 0x49] : [0x4D, 0x4D]
        put(42, 2); put(8, 4)
        put(1, 2); entry(0x14A, 4, 1, 26); put(0, 4)  // 8…26
        let tables = [(0x7032, falloff), (0x7035, fringes), (0x7037, distortion)]
        var data = 26 + 2 + 12 * 3 + 4
        put(3, 2)
        for (tag, table) in tables {
            entry(tag, 8, table.count, data)
            data += table.count * 2
        }
        put(0, 4)
        for (_, table) in tables { for value in table { put(value, 2) } }
        return Data(bytes)
    }

    private func parsed(_ data: Data) -> LensProfile? {
        LensProfileReader.parse { offset, count in
            guard offset < data.count else { return Data() }
            return data.subdata(in: offset..<min(data.count, offset + count))
        }
    }

    @Test("Reads the three tables, in either byte order", arguments: [true, false])
    func reads(little: Bool) throws {
        let data = file(
            little: little, distortion: [3, 0, -164, 819], falloff: [3, 0, 4096, 8192],
            fringes: [4, 0, 210, 0, -420])
        let profile = try #require(parsed(data))
        #expect(profile.distortion.count == 3 && abs(profile.distortion[1] - 0.98999) < 1e-4)
        #expect(abs(profile.distortion[2] - 1.04999) < 1e-4)
        #expect(profile.falloff[0] == 1 && abs(profile.falloff[2] - pow(2, -0.5)) < 1e-9)
        #expect(abs(profile.red[1] - 1.0001) < 1e-5 && abs(profile.blue[1] - 0.9998) < 1e-5)
    }

    @Test("Anything else is no profile, and never a crash")
    func refuses() {
        let good = file(
            little: true, distortion: [3, 0, -164, 819], falloff: [3, 0, 1, 2],
            fringes: [4, 0, 210, 0, -420])
        for length in 0..<good.count { _ = parsed(good.prefix(length)) }
        for index in good.indices {
            var broken = good
            broken[index] = 0xFF
            _ = parsed(broken)
        }
        #expect(parsed(Data("not a photo".utf8)) == nil)
        #expect(
            parsed(file(little: true, distortion: [2, 30000, 30000], falloff: [], fringes: [])) == nil,
            "no lens does that")
        #expect(LensProfileReader.profile(of: URL(fileURLWithPath: "/x/a.jpg")) == nil)
        #expect(LensProfileReader.profile(of: URL(fileURLWithPath: "/x/none.arw")) == nil)
    }

    @Test("The corners get their light back as an exposure would give it",
        .enabled(if: RAWDeveloperTests.hasPhoto))
    func falloffInRAW() throws {
        let context = try #require(MetalContext.shared)
        let url = RAWDeveloperTests.photo
        let profile = try #require(LensProfileReader.profile(of: url))
        #expect(profile.distortion.count == 11 && profile.falloff.count == 11)
        // The photo stands upright.
        let size = CGSize(width: 400, height: 600)
        let developer = try RAWDeveloper(url: url, size: size, context: context)
        func pixels(_ settings: RAWDevelopment) throws -> [Float] {
            try SpikeTextureIO.floatPixels(
                of: developer.developed(settings), queue: context.commandQueue)
        }
        var settings = RAWDevelopment()
        settings.falloff = profile.falloff
        let corrected = try pixels(settings)
        let plain = try pixels(RAWDevelopment())
        for radius in [0.15, 0.6, 0.9] {
            let gain = 1 / LensProfile.value(profile.falloff, at: radius)
            let exposed = try pixels(
                RAWDevelopment(exposure: log2(gain) / ColorMatch.exposureStops))
            var (off, moved, count) = (0.0, 0.0, 0.0)
            for y in 0..<600 {
                for x in 0..<400 {
                    let r = hypot(Double(x) - 199.5, Double(y) - 299.5) / hypot(200, 300)
                    guard abs(r - radius) < 0.01 else { continue }
                    for c in 0..<3 {
                        let at = (y * 400 + x) * 4 + c
                        off += Double(abs(corrected[at] - exposed[at]))
                        moved += Double(abs(corrected[at] - plain[at]))
                        count += 1
                    }
                }
            }
            #expect(off / count < 0.004, "radius \(radius): \(off / count)")
            if radius == 0.9 { #expect(moved / count > 0.04) }
        }
    }
}
