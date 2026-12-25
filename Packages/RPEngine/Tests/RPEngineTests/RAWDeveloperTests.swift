import CoreGraphics
import Foundation
import Metal
import Testing

import RPCore
@testable import RPEngine

/// Exposure and white balance made in the RAW (docs/ADR-0033). The photo is not
/// in the repository, so on a fresh clone the real-file tests are skipped.
@Suite("RAW development", .serialized)
struct RAWDeveloperTests {
    static let photo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Research/data/DSC05123.ARW")
    static var hasPhoto: Bool { FileManager.default.fileExists(atPath: photo.path) }

    private let color = EditState.SectionKey.color

    private func edited(exposure: Double = 0, temperature: Double = 0, inRAW: Bool = true) -> EditState {
        var state = EditState()
        state.setSlider("exposure", in: color, to: exposure)
        state.setSlider("wbTemperature", in: color, to: temperature)
        state.correctsInRAW = inRAW
        return state
    }

    private func withFlags<T>(_ body: () throws -> T) rethrows -> T {
        try RPEngineTestFlags.exclusive {
            RPEngineFeatureFlags.enableColorRenderGraph()
            RPEngineFeatureFlags.rawDevelopment = true
            defer {
                RPEngineFeatureFlags.rawDevelopment = false
                RPEngineFeatureFlags.disableColorRenderGraph()
            }
            return try body()
        }
    }

    private func difference(_ a: [Float], _ b: [Float]) -> Double {
        var sum = 0.0
        for i in a.indices where i % 4 != 3 { sum += Double(abs(a[i] - b[i])) }
        return sum / Double(a.count * 3 / 4) * 255
    }

    @Test("Only a marked, corrected RAW photo is developed")
    func whichPhotos() {
        let raw = URL(fileURLWithPath: "/x/a.ARW")
        let jpeg = URL(fileURLWithPath: "/x/a.jpg")
        withFlags {
            #expect(RAWDevelopment(edited(exposure: 20), url: raw)?.exposure == 0.2)
            #expect(RAWDevelopment(edited(exposure: 20), url: jpeg) == nil)
            #expect(RAWDevelopment(edited(exposure: 20, inRAW: false), url: raw) == nil)
            #expect(RAWDevelopment(edited(), url: raw) == nil)
        }
        var state = edited(exposure: 20)
        state.setSlider("contrast", in: color, to: 15)
        let rest = RAWDevelopment.remainder(of: state)
        #expect(!rest.hasCorrection && rest.slider("contrast", in: color) == 15)
        // One that is developed for its lens only keeps what is multiplied on.
        let old = edited(exposure: 20, inRAW: false)
        #expect(RAWDevelopment.remainder(of: old) == old)
    }

    @Test("A lens profile is a reason to develop, by itself or with a correction",
        .enabled(if: hasPhoto))
    func forTheLens() {
        withFlags {
            var state = edited(exposure: 20, inRAW: false)
            state[section: EditState.SectionKey.lens]["profile"] = .bool(true)
            let old = RAWDevelopment(state, url: Self.photo)
            #expect(old?.exposure == 0 && old?.falloff.isEmpty == false)
            state.correctsInRAW = true
            #expect(RAWDevelopment(state, url: Self.photo)?.exposure == 0.2)
            #expect(RAWDevelopment(state, url: URL(fileURLWithPath: "/x/a.dng"))?.falloff == [])
        }
    }

    @Test("Untouched, the development is the picture ImageIO decodes", .enabled(if: hasPhoto))
    func sameAtZero() throws {
        let context = try #require(MetalContext.shared)
        let image = try ImageDecoder.decode(contentsOf: Self.photo, maxPixelSize: 2048)
        let theirs = try SpikeTextureIO.floatPixels(of: image.cgImage, space: .sRGBEncoded).pixels
        let ours = try RAWDeveloper(url: Self.photo, size: image.pixelSize, context: context)
            .developed(RAWDevelopment())
        #expect(ours.width == image.cgImage.width && ours.height == image.cgImage.height)
        let pixels = try SpikeTextureIO.floatPixels(of: ours, queue: context.commandQueue)
        #expect(difference(theirs, pixels) < 1.2)
    }

    @Test("The size without decoding is the size of the decoded picture")
    func decodedSize() throws {
        let sony = Self.photo.deletingLastPathComponent().appendingPathComponent("acne")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: sony, includingPropertiesForKeys: nil)) ?? []
        let arw = files.filter { $0.pathExtension.lowercased() == "arw" }.sorted { $0.path < $1.path }
        for url in [Self.photo] + arw.prefix(1) + arw.suffix(1) + Self.lightroomDNGs.prefix(1)
        where FileManager.default.fileExists(atPath: url.path) && !UnreadableDNG.contains(url) {
            let header = try #require(ImageDecoder.pixelSize(ofImageAt: url))
            let edge = Int(max(header.width, header.height))
            let size = try #require(ImageDecoder.decodedSize(ofRAWAt: url, maxPixelSize: edge))
            let decoded = try ImageDecoder.decode(contentsOf: url, maxPixelSize: edge)
            #expect(size == decoded.pixelSize)
        }
        #expect(
            ImageDecoder.decodedSize(
                ofRAWAt: URL(fileURLWithPath: "/x/a.jpg"), maxPixelSize: 100) == nil)
    }

    private static let lightroomDNGs: [URL] = {
        let folder = photo.deletingLastPathComponent().appendingPathComponent("acne")
        let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)
        return (files ?? []).filter { $0.pathExtension.lowercased() == "dng" }
    }()

    /// ImageIO may hand back the finished JPEG inside such a file, with
    /// Lightroom's colours and grain (docs/ADR-0038).
    @Test("The smallest step of a slider does not swap the photo", .enabled(if: hasPhoto))
    func smallStep() throws {
        let context = try #require(MetalContext.shared)
        for url in [Self.photo] + Self.lightroomDNGs {
            for longEdge in [256, 2048] {
                let image = try ImageDecoder.decode(contentsOf: url, maxPixelSize: longEdge)
                #expect(Int(max(image.pixelSize.width, image.pixelSize.height)) == longEdge)
                try withFlags {
                    let renderer = try LivePreviewRenderer(context: context)
                    try renderer.setSource(image.cgImage)
                    _ = try renderer.render(RenderRequest(editState: EditState()))
                    let untouched = try renderer.readOutputPixels()
                    let state = edited(temperature: 0.5)
                    if RAWDevelopment(state, url: url) != nil {
                        renderer.setRAW(
                            try RAWDeveloper(url: url, size: image.pixelSize, context: context))
                    }
                    _ = try renderer.render(RenderRequest(editState: state))
                    let change = difference(untouched, try renderer.readOutputPixels())
                    #expect(change < 3, "\(url.lastPathComponent) at \(longEdge): \(change)")
                }
            }
        }
    }

    @Test("Canvas, thumbnail and export agree; an old photo keeps the old colours",
        .enabled(if: hasPhoto))
    func samePath() throws {
        let context = try #require(MetalContext.shared)
        try withFlags {
            let image = try ImageDecoder.decode(contentsOf: Self.photo, maxPixelSize: 512)
            let renderer = try LivePreviewRenderer(context: context)
            try renderer.setSource(image.cgImage)
            func canvas(_ state: EditState) throws -> [Float] {
                try renderer.render(RenderRequest(editState: state, faces: [], quality: .preview))
                return try renderer.readOutputPixels()
            }
            let new = edited(exposure: 20, temperature: 30)
            let old = edited(exposure: 20, temperature: 30, inRAW: false)
            let multiplied = try canvas(old)
            renderer.setRAW(
                try RAWDeveloper(url: Self.photo, size: image.pixelSize, context: context))
            #expect(try canvas(old) == multiplied)
            let developed = try canvas(new)
            #expect(difference(developed, multiplied) > 1)
            // Back and forth: the kept texture follows the sliders.
            _ = try canvas(edited(exposure: -40))
            #expect(difference(try canvas(new), developed) < 0.01)

            let thumbnail = EditedThumbnailRenderer().coloured(
                image,
                for: PreviewRequest(originalURL: Self.photo, editState: new, maxPixelSize: 512))
            let small = try SpikeTextureIO.floatPixels(of: thumbnail.cgImage, space: .sRGBEncoded)
            #expect(difference(small.pixels, developed) < 1)

            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("raw-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            var settings = ExportSettings()
            settings.format = .tiff
            let result = try ExportRenderer(context: context).export(
                ExportJob(
                    sourceURL: Self.photo, editState: new, settings: settings,
                    destinationDirectory: folder))
            let written = try ImageDecoder.decode(contentsOf: result.url, maxPixelSize: 512)
            let file = try SpikeTextureIO.floatPixels(of: written.cgImage, space: .sRGBEncoded)
            #expect(file.pixels.count == developed.count)
            #expect(difference(file.pixels, developed) < 2.5)
        }
    }

    /// Where the app develops the file itself, an export with nothing to correct does so
    /// straight into a texture (docs/ADR-0055).
    @Test("An untouched photo is exported as it is decoded")
    func untouchedExport() throws {
        let context = try #require(MetalContext.shared)
        for url in Self.lightroomDNGs.filter({ !UnreadableDNG.contains($0) }).prefix(1) {
            try withFlags {
                #expect(ImageDecoder.develops(url))
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("raw-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: folder) }
                var settings = ExportSettings()
                settings.format = .tiff
                let result = try ExportRenderer(context: context).export(
                    ExportJob(
                        sourceURL: url, editState: EditState(), settings: settings,
                        destinationDirectory: folder))
                let written = try ImageDecoder.decode(contentsOf: result.url, maxPixelSize: 20_000)
                let decoded = try ImageDecoder.decode(contentsOf: url, maxPixelSize: 20_000)
                #expect(written.pixelSize == decoded.pixelSize)
                let a = try SpikeTextureIO.floatPixels(of: written.cgImage, space: .sRGBEncoded)
                let b = try SpikeTextureIO.floatPixels(of: decoded.cgImage, space: .sRGBEncoded)
                let change = difference(a.pixels, b.pixels)
                #expect(change < 0.5, "\(url.lastPathComponent): \(change)")
            }
        }
    }

    @Test("A match solved for a JPEG is corrected on the development", .enabled(if: hasPhoto))
    func refined() throws {
        let context = try #require(MetalContext.shared)
        let image = try ImageDecoder.decode(contentsOf: Self.photo, maxPixelSize: 512)
        let source = try #require(ColorMeasurement.measure(image.cgImage, faces: []).neutral)
        let target = SIMD3(1.15, 1, 0.8)
        let guess = try #require(
            ColorMatch.correction(from: source, to: target, matchesBrightness: false))
        let response = try RAWColorResponse(
            url: Self.photo, imageSize: image.pixelSize, context: context)
        func cast(_ c: LightCorrection) throws -> Double {
            let reached = try #require(
                try response.color(
                    source,
                    under: RAWDevelopment(temperature: c.temperature / 100, tint: c.tint / 100),
                    anyBrightness: true))
            return abs(log(reached.x / reached.z) - log(target.x / target.z))
        }
        let answer = try response.refined(guess, from: source, to: target, matchesBrightness: false)
        #expect(try cast(guess) > 0.03)
        #expect(try cast(answer) < 0.01)
    }
}
