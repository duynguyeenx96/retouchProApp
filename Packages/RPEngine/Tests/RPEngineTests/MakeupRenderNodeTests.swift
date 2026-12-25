import Accelerate
import CoreGraphics
import Foundation
import Metal
import RPCore
import Testing

@testable import RPEngine

/// The maths of MakeupShaders.metal again, in `Double`, from docs/ADR-0059.
enum MakeupReference {
    typealias V = SIMD3<Double>

    static func step(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    static func lab(_ c: V) -> V {
        func linear(_ v: Double) -> Double {
            let v = min(1, max(0, v))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let l = V(linear(c.x), linear(c.y), linear(c.z))
        let m = V(
            cbrt((l * V(0.4122214708, 0.5363325363, 0.0514459929)).sum()),
            cbrt((l * V(0.2119034982, 0.6806995451, 0.1073969566)).sum()),
            cbrt((l * V(0.0883024619, 0.2817188376, 0.6299787005)).sum()))
        return V(
            (m * V(0.2104542553, 0.7936177850, -0.0040720468)).sum(),
            (m * V(1.9779984951, -2.4285922050, 0.4505937099)).sum(),
            (m * V(0.0259040371, 0.7827717662, -0.8086757660)).sum())
    }

    static func rgb(_ o: V) -> V {
        var m = V(
            o.x + 0.3963377774 * o.y + 0.2158037573 * o.z,
            o.x - 0.1055613458 * o.y - 0.0638541728 * o.z,
            o.x - 0.0894841775 * o.y - 1.2914855480 * o.z)
        m = m * m * m
        func gamma(_ v: Double) -> Double {
            let v = min(1, max(0, v))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return V(
            gamma((m * V(4.0767416621, -3.3077115913, 0.2309699292)).sum()),
            gamma((m * V(-1.2684380046, 2.6097574011, -0.3413193965)).sum()),
            gamma((m * V(-0.0041960863, -0.7034186147, 1.7076147010)).sum()))
    }

    static func warm(_ a0: Double, _ b0: Double) -> (Double, Double) {
        let a = max(a0, 0)
        let k = 1 - step(0, 0.02, b0 - 0.9 * a)
        return (a * k, min(0.35 * a, max(-0.35 * a, b0)) * k)
    }

    /// Bilinear between pixel centres, clamped to the edge.
    static func at(_ v: [Double], _ x: Double, _ y: Double, _ w: Int, _ h: Int) -> Double {
        let (u, t) = (x - 0.5, y - 0.5)
        let (x0, y0) = (Int(u.rounded(.down)), Int(t.rounded(.down)))
        let (fx, fy) = (u - Double(x0), t - Double(y0))
        func p(_ i: Int, _ j: Int) -> Double { v[min(h - 1, max(0, j)) * w + min(w - 1, max(0, i))] }
        return (p(x0, y0) * (1 - fx) + p(x0 + 1, y0) * fx) * (1 - fy)
            + (p(x0, y0 + 1) * (1 - fx) + p(x0 + 1, y0 + 1) * fx) * fy
    }

    static func blur(_ v: [Double], _ sigma: Double) -> [Double] {
        let (w, h) = (MakeupMap.width, MakeupMap.height)
        let r = Int((3 * sigma).rounded(.up))
        let k = (-r...r).map { exp(-0.5 * Double($0 * $0) / (sigma * sigma)) }
        let all = k.reduce(0, +)
        // Along the rows, and turned over for the next pass.
        func pass(_ v: [Double], _ w: Int, _ h: Int) -> [Double] {
            var out = [Double](repeating: 0, count: w * h)
            var line = [Double](repeating: 0, count: w + 2 * r)
            for y in 0..<h {
                for i in line.indices { line[i] = v[y * w + min(w - 1, max(0, i - r))] }
                var made = [Double](repeating: 0, count: w)
                vDSP_convD(line, 1, k, 1, &made, 1, vDSP_Length(w), vDSP_Length(k.count))
                for x in 0..<w { out[x * h + y] = made[x] / all }
            }
            return out
        }
        return pass(pass(v, w, h), h, w)
    }

    static func render(
        _ source: [Float], width: Int, height: Int, face: FaceRenderInput, sliders: MakeupSliders
    ) throws -> [Float] {
        let map = try #require(MakeupMap(face))
        let (w, h) = (MakeupMap.width, MakeupMap.height)
        let planes = (0..<3).map { c in
            stride(from: c, to: source.count, by: 4).map { Double(source[$0]) }
        }
        func texel(_ x: Double, _ y: Double) -> V {
            V(
                at(planes[0], x, y, width, height), at(planes[1], x, y, width, height),
                at(planes[2], x, y, width, height))
        }
        let taps = Int(min(8, max(1, (Double(face.faceWidth) / MakeupMap.faceWidth).rounded(.up))))
        var (l, qa, qb) = ([Double](), [Double](), [Double]())
        for y in 0..<h {
            for x in 0..<w {
                var sum = V()
                for j in 0..<taps {
                    for i in 0..<taps {
                        let p = CGPoint(
                            x: Double(x) + (Double(i) + 0.5) / Double(taps),
                            y: Double(y) + (Double(j) + 0.5) / Double(taps)
                        ).applying(map.toImage)
                        sum += texel(p.x, p.y)
                    }
                }
                let o = lab(sum / Double(taps * taps))
                l.append(o.x)
                qa.append(o.y / max(o.x, 0.02))
                qb.append(o.z / max(o.x, 0.02))
            }
        }
        func channel(_ bytes: [UInt8], _ c: Int) -> [Double] {
            stride(from: c, to: bytes.count, by: 4).map { Double(bytes[$0]) / 255 }
        }
        let bare = channel(map.first, 0)
        func median(_ v: [Double]) -> Double {
            let s = v.indices.filter { bare[$0] > 0.5 }.map { v[$0] }.sorted()
            return s[s.count / 2]
        }
        let skin = (median(qa), median(qb))
        let da = qa.map { $0 - skin.0 }
        let db = qb.map { $0 - skin.1 }
        let z = channel(map.first, 2)
        let wide = MakeupRenderNode.wideSigma * MakeupMap.faceWidth
        let close = MakeupRenderNode.closeSigma * MakeupMap.faceWidth
        let wa = blur(zip(da, z).map(*), wide)
        let wb = blur(zip(db, z).map(*), wide)
        let (wz, wl) = (blur(z, wide), blur(l, wide))
        let (ca, cb) = (blur(da, close), blur(db, close))
        let (lipMap, blushMap) = (channel(map.first, 1), channel(map.first, 3))
        let lidMap = channel(map.second, 0)
        var fields = [[Double]](repeating: [Double](repeating: 0, count: w * h), count: 7)
        for i in 0..<w * h {
            let cheek = warm(wa[i] / max(wz[i], 0.05), wb[i] / max(wz[i], 0.05))
            let lid = warm(ca[i], cb[i])
            let blush = blushMap[i] * step(0.006, 0.028, cheek.0)
            let shadow = lidMap[i] * step(0.01, 0.04, hypot(lid.0, lid.1))
            fields[0][i] = 0.6 * blush * cheek.0
            fields[1][i] = 0.6 * blush * cheek.1
            fields[2][i] = 0.6 * shadow * lid.0
            fields[3][i] = 0.6 * shadow * lid.1
            fields[4][i] = lipMap[i] * step(0.015, 0.05, ca[i])
        }
        let (lash, eye, brow) = (
            channel(map.second, 1), channel(map.second, 2), channel(map.second, 3)
        )
        let (kl, kb, ke) = (sliders.lips / 100, sliders.blush / 100, sliders.eyes / 100)
        var out = source
        let back = map.toImage.inverted()
        for y in 0..<height {
            for x in 0..<width {
                let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(back)
                guard p.x >= 0, p.y >= 0, p.x <= Double(w), p.y <= Double(h) else { continue }
                func f(_ v: [Double]) -> Double { at(v, p.x, p.y, w, h) }
                let i = 4 * (y * width + x)
                let o = lab(V(Double(source[i]), Double(source[i + 1]), Double(source[i + 2])))
                let base = max(o.x, 0.02)
                var (a, b) = (o.y / base, o.z / base)
                let lip = f(fields[4])
                a += kl * 0.5 * lip * (a - skin.0) + kb * f(fields[0]) + ke * f(fields[2])
                b += kl * 0.5 * lip * (b - skin.1) + kb * f(fields[1]) + ke * f(fields[3])
                let detail = o.x - f(wl)
                let light =
                    o.x + kl * lip * (0.35 * detail - 0.035 * o.x)
                    + ke
                    * (f(lash) * (0.45 * min(detail, 0) + 0.25 * max(detail, 0) * (1 - f(eye)))
                        + f(brow) * 0.35 * min(detail, 0))
                let L = min(1, max(0, light))
                let c = rgb(V(L, a * L, b * L))
                for k in 0..<3 { out[i + k] = Float(c[k]) }
            }
        }
        return out
    }
}

/// A face with lipstick, blush and eye shadow, at an angle, and one without.
enum MakeupFixture {
    static let width = 420
    static let height = 480

    static func face(width: Double = 230, turned: Double = 0.2) -> FaceRenderInput {
        var points = [CGPoint](repeating: .zero, count: 478)
        func ring(_ ids: [Int], _ x: Double, _ y: Double, _ rx: Double, _ ry: Double, from: Double) {
            for (k, id) in ids.enumerated() {
                let a = from + 2 * Double.pi * Double(k) / Double(ids.count)
                points[id] = CGPoint(x: x + rx * cos(a), y: y + ry * sin(a))
            }
        }
        // Upright, one face width across, the eyes at y = 0.
        ring(
            [
                10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400,
                377, 152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67,
                109,
            ], 0, 0.12, 0.5, 0.68, from: -.pi / 2)
        ring(
            [
                61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40,
                185,
            ], 0, 0.48, 0.18, 0.075, from: .pi)
        ring(
            [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246], -0.21, 0,
            0.09, 0.035, from: .pi)
        ring(
            [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466], 0.21, 0,
            0.09, -0.035, from: 0)
        ring([70, 63, 105, 66, 107, 55, 65, 52, 53, 46], -0.22, -0.13, 0.12, 0.02, from: .pi)
        ring([300, 293, 334, 296, 336, 285, 295, 282, 283, 276], 0.22, -0.13, 0.12, 0.02, from: 0)
        // The lids run from under the brow to the lower lashes, over points of both.
        for (id, x, y) in [(193, -0.08, -0.05), (130, -0.32, 0), (226, -0.34, -0.03), (113, -0.33, -0.07)] {
            points[id] = CGPoint(x: x, y: y)
            points[[193: 417, 130: 359, 226: 446, 113: 342][id]!] = CGPoint(x: -x, y: y)
        }
        for (k, id) in [
            168, 245, 188, 174, 217, 209, 198, 131, 115, 220, 45, 4, 275, 440, 344, 360, 420, 429, 437,
            399, 412, 465, 2, 97, 326, 98, 327,
        ].enumerated() {
            let a = 2 * Double.pi * Double(k) / 27
            points[id] = CGPoint(x: 0.08 * cos(a), y: 0.18 + 0.13 * sin(a))
        }
        let t = CGAffineTransform(rotationAngle: turned)
            .concatenating(CGAffineTransform(scaleX: width, y: width))
            .concatenating(CGAffineTransform(translationX: 210, y: 200))
        return FaceRenderInput(landmarks: points.map { $0.applying(t) }, faceWidth: width)
    }

    static func picture(_ face: FaceRenderInput, madeUp: Bool = true) -> [Float] {
        let (a, b) = (face.landmarks[33], face.landmarks[263])
        let angle = atan2(b.y - a.y, b.x - a.x)
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        var out = [Float](repeating: 1, count: 4 * width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (dx, dy) = (Double(x) + 0.5 - middle.x, Double(y) + 0.5 - middle.y)
                let u = (dx * cos(angle) + dy * sin(angle)) / face.faceWidth
                let v = (-dx * sin(angle) + dy * cos(angle)) / face.faceWidth
                func spot(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Double {
                    exp(-2 * (pow((u - cx) / rx, 2) + pow((v - cy) / ry, 2)))
                }
                // Lit from one side: colour follows the light.
                var c = SIMD3(0.80, 0.62, 0.53) * (0.8 + 0.35 * u)
                if madeUp {
                    let blush = spot(-0.27, 0.22, 0.14, 0.1) + spot(0.27, 0.22, 0.14, 0.1)
                    c *= SIMD3(1, 1, 1) - SIMD3(0.02, 0.14, 0.1) * blush
                    let shadow = spot(-0.21, -0.06, 0.12, 0.05) + spot(0.21, -0.06, 0.12, 0.05)
                    c *= SIMD3(1, 1, 1) - SIMD3(0.12, 0.3, 0.22) * shadow
                }
                if madeUp, pow(u / 0.18, 2) + pow((v - 0.48) / 0.075, 2) < 1 {
                    c = SIMD3(0.62, 0.25, 0.27) * (0.9 + 0.2 * u)
                }
                for k in 0..<3 { out[4 * (y * width + x) + k] = Float(c[k]) }
            }
        }
        return SpikeTextureIO.float16ToFloat32(SpikeTextureIO.float32ToFloat16(out))
    }

    /// The pixel at a place of the upright face.
    static func pixel(_ u: Double, _ v: Double, of face: FaceRenderInput) -> Int {
        let (a, b) = (face.landmarks[33], face.landmarks[263])
        let angle = atan2(b.y - a.y, b.x - a.x)
        let x = (a.x + b.x) / 2 + face.faceWidth * (u * cos(angle) - v * sin(angle))
        let y = (a.y + b.y) / 2 + face.faceWidth * (u * sin(angle) + v * cos(angle))
        return 4 * (Int(y) * width + Int(x))
    }
}

@Suite("Trang điểm", .serialized)
struct MakeupRenderNodeTests {
    private static let all = MakeupSliders(lips: 100, blush: 100, eyes: 100)

    private func render(
        _ picture: [Float], _ sliders: MakeupSliders, faces: [FaceRenderInput],
        showsArea: Bool = false
    ) throws -> [Float]? {
        guard let context = SpikeS3Support.context else { return nil }
        // Only the node's birth reads the flag.
        let graph = try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.makeupSliders = true
            defer { RPEngineFeatureFlags.makeupSliders = false }
            return RenderGraph(context: context, nodes: [try MakeupRenderNode(context: context)])
        }
        var state = EditState()
        sliders.write(into: &state)
        var request = RenderRequest(editState: state, faces: faces)
        request.showsMakeupArea = showsArea
        return try graph.renderPixels(
            picture, width: MakeupFixture.width, height: MakeupFixture.height, request: request
        ).pixels
    }

    @Test("The shader computes the documented formula")
    func matchesReference() throws {
        for face in [MakeupFixture.face(), MakeupFixture.face(width: 340, turned: -0.1)] {
            let picture = MakeupFixture.picture(face)
            guard let output = try render(picture, Self.all, faces: [face]) else { return }
            let reference = try MakeupReference.render(
                picture, width: MakeupFixture.width, height: MakeupFixture.height, face: face,
                sliders: Self.all)
            var sum = 0.0
            var worst = 0.0
            var place = 0
            for i in output.indices where i % 4 != 3 {
                let e = Double(output[i] - reference[i])
                sum += e * e
                if abs(e) > worst { (worst, place) = (abs(e), i / 4) }
            }
            print("worst at", place % MakeupFixture.width, place / MakeupFixture.width)
            let psnr = -10 * log10(sum / Double(output.count / 4 * 3))
            print("Trang điểm: \(psnr) dB against Double, worst \(worst)")
            #expect(psnr >= 45)
        }
    }

    @Test("Each slider works on its own makeup and leaves the bare skin alone")
    func eachSliderKeepsToItsPlace() throws {
        let face = MakeupFixture.face()
        let picture = MakeupFixture.picture(face)
        let places = [(0.05, 0.48), (-0.27, 0.22), (-0.2, -0.07)]
        let bare = [(0.0, -0.3), (0.0, 0.7), (0.0, 0.1)]
        for (index, sliders) in [
            MakeupSliders(lips: 100), MakeupSliders(blush: 100), MakeupSliders(eyes: 100),
        ].enumerated() {
            guard let output = try render(picture, sliders, faces: [face]) else { return }
            for (k, place) in places.enumerated() {
                let i = MakeupFixture.pixel(place.0, place.1, of: face)
                func red(_ v: [Float]) -> Double {
                    let o = MakeupReference.lab(.init(Double(v[i]), Double(v[i + 1]), Double(v[i + 2])))
                    return o.y / o.x
                }
                let more = red(output) - red(picture)
                if k == index { #expect(more > 0.008, "\(k): \(more)") } else { #expect(abs(more) < 0.002) }
            }
            for place in bare {
                let i = MakeupFixture.pixel(place.0, place.1, of: face)
                #expect(output[i..<i + 4] == picture[i..<i + 4])
            }
            #expect(output[0..<4] == picture[0..<4])
        }
    }

    @Test("A face without makeup keeps its cheeks and lids")
    func nothingToBringOut() throws {
        let face = MakeupFixture.face()
        let picture = MakeupFixture.picture(face, madeUp: false)
        guard let output = try render(picture, Self.all, faces: [face]) else { return }
        let worst = zip(picture, output).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 0.01, "\(worst)")
    }

    @Test("Hair over the cheek is left out")
    func masksCutTheMapBack() throws {
        var face = MakeupFixture.face(turned: 0)
        // Skin on the right half of the picture only.
        let (width, height) = (MakeupFixture.width, MakeupFixture.height)
        var values = [UInt8](repeating: 0, count: width * height)
        for i in values.indices where i % width >= 210 { values[i] = 255 }
        face.masks[.skin] = RenderMask(
            width: width, height: height, values: values, maskToImage: .identity)
        let picture = MakeupFixture.picture(face)
        guard let output = try render(picture, Self.all, faces: [face]) else { return }
        func change(_ u: Double, _ v: Double) -> Float {
            let i = MakeupFixture.pixel(u, v, of: face)
            return zip(output[i..<i + 3], picture[i..<i + 3]).map { abs($0 - $1) }.max()!
        }
        #expect(change(-0.27, 0.22) == 0)
        #expect(change(0.27, 0.22) > 0.005)
    }

    @Test("Zero is exact, and so is a picture without a whole face")
    func identity() throws {
        let face = MakeupFixture.face()
        let picture = MakeupFixture.picture(face)
        guard let same = try render(picture, MakeupSliders(), faces: [face]) else { return }
        #expect(same == picture)
        let bare = FaceRenderInput(faceWidth: 200)
        #expect(try render(picture, Self.all, faces: [bare]) == picture)
    }

    @Test("The area shows blue on the makeup and nowhere else")
    func showsWhatWasFound() throws {
        let face = MakeupFixture.face()
        let picture = MakeupFixture.picture(face)
        guard let output = try render(picture, MakeupSliders(), faces: [face], showsArea: true)
        else { return }
        for place in [(0.05, 0.48), (-0.27, 0.22), (0.27, 0.22), (-0.2, -0.07)] {
            let i = MakeupFixture.pixel(place.0, place.1, of: face)
            #expect(output[i + 2] > picture[i + 2] + 0.1, "\(place)")
        }
        let chin = MakeupFixture.pixel(0, 0.7, of: face)
        #expect(output[chin..<chin + 4] == picture[chin..<chin + 4])
    }

    @Test("Works only with a slider set or the area shown, and a face")
    func activity() throws {
        guard let context = SpikeS3Support.context else { return }
        let flags = RPEngineTestFlags.enter { RPEngineFeatureFlags.makeupSliders = true }
        defer { flags.leave { RPEngineFeatureFlags.makeupSliders = false } }
        let node = try MakeupRenderNode(context: context)
        let face = MakeupFixture.face()
        var state = EditState()
        #expect(!node.isActive(for: RenderRequest(editState: state, faces: [face])))
        var request = RenderRequest(editState: state, faces: [face])
        request.showsMakeupArea = true
        #expect(node.isActive(for: request))
        MakeupSliders(blush: 10).write(into: &state)
        #expect(node.isActive(for: RenderRequest(editState: state, faces: [face])))
        #expect(!node.isActive(for: RenderRequest(editState: state, faces: [])))
        #expect(MakeupSliders(state) == MakeupSliders(blush: 10))
    }

    @Test("Structs match the shader")
    func strides() {
        #expect(MemoryLayout<MakeupParams>.stride == 112)
        #expect(MemoryLayout<MakeupBlurParams>.stride == 16)
    }
}
