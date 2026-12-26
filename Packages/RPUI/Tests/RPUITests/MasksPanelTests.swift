import CoreGraphics
import Foundation
import RPCore
import RPEngine
import Testing

@testable import RPUI

/// "Mask" (docs/ADR-0065): what the panel does to the document, the canvas and the history.
@Suite("Masks (panel)", .serialized)
@MainActor
struct MasksPanelTests {
    static let size = CGSize(width: 256, height: 256)

    static func card(_ id: Int, _ kinds: [MaskPart.Kind]) -> PersonCard {
        PersonCard(id: id, place: CGPoint(x: 0.3 * Double(id + 1), y: 0.5), portrait: nil, kinds: kinds)
    }

    static func open() async throws -> (EditorModel, TempProject) {
        let temp = try TempProject(shots: 1)
        return (try await EditorModel.open(bundleURL: temp.store.bundleURL), temp)
    }

    // MARK: - Making

    @Test("People times parts: one mask for all, or one for each, never one for nothing")
    func making() {
        let people = [Self.card(0, [.person, .hair, .lips]), Self.card(1, [.person, .hair])]
        let one = LocalMask.new([.hair, .lips], of: people, separately: false)
        #expect(one.count == 1 && one[0].parts.count == 3)
        #expect(one[0].parts[0].place == people[0].place)
        let each = LocalMask.new([.hair, .lips], of: people, separately: true)
        #expect(each.map(\.onlyPerson) == [0, 0, 1])
        let all = LocalMask.new([.hair], of: nil, separately: false)
        #expect(all.first?.parts == [MaskPart(.hair)])
        #expect(LocalMask.new([.teeth], of: people, separately: true).isEmpty)
    }

    @Test("The list is grouped by person, from the left, then everyone, joins and the scene")
    func groups() {
        let masks = [
            LocalMask(parts: [MaskPart(.background)]), LocalMask(parts: [MaskPart(.hair)]),
            LocalMask(parts: [MaskPart(.hair, person: 1)]),
            LocalMask(parts: [MaskPart(.hair, person: 0), MaskPart(.lips, person: 1)]),
            LocalMask(parts: [MaskPart(.faceSkin, person: 0)]),
            LocalMask(parts: [MaskPart(.lips, person: 0), MaskPart(.teeth, person: 0, removes: true)]),
        ]
        let groups = MaskGroup.groups(of: masks)
        #expect(groups.map(\.group) == [.person(0), .person(1), .everyone, .several, .scene])
        #expect(groups[0].masks.map(\.title) == ["Da mặt", "Môi − Răng"])
        #expect(groups[3].masks.map(\.title) == ["Tóc 1 + Môi 2"])
        var outside = masks[0]
        outside.isInverted = true
        #expect(outside.title == "Ngoài Nền")
    }

    // MARK: - The document

    @Test("Adding, changing and removing are one undo step each, and are on disk")
    func document() async throws {
        let (model, temp) = try await Self.open()
        defer { temp.cleanUp() }
        #expect(model.addMasks([LocalMask(id: "a", parts: [MaskPart(.hair)])]))
        await model.commitEditState()
        model.changeMask("a") { $0.values.setSlider("exposure", to: 20) }
        model.changeMask("a") { $0.values.setSlider("exposure", to: 30) }
        await model.commitEditState()
        await model.undo()
        #expect(model.mask("a")?.values.isEmpty == true)
        await model.redo()
        #expect(model.mask("a")?.values.slider("exposure") == 30)
        await model.flushPendingWrites()
        let reopened = try await EditorModel.open(bundleURL: temp.store.bundleURL)
        #expect(reopened.masks == model.masks)
        await model.undo()
        await model.undo()
        #expect(model.masks.isEmpty)
    }

    @Test("There is a limit, and it is not half kept")
    func limit() async throws {
        let (model, temp) = try await Self.open()
        defer { temp.cleanUp() }
        let many = (0..<EditState.mostLocalMasks).map { _ in LocalMask(parts: [MaskPart(.hair)]) }
        #expect(model.addMasks(Array(many.dropLast())))
        #expect(model.canAddMask && !model.addMasks([many[0], many[1]]))
        #expect(model.masks.count == EditState.mostLocalMasks - 1)
        #expect(model.addMasks([many.last!]) && !model.canAddMask)
    }

    @Test("A removed mask takes its strokes with it, and undo brings both back")
    func removing() async throws {
        let (model, temp) = try await Self.open()
        defer { temp.cleanUp() }
        model.addMasks([
            LocalMask(id: "a", parts: [MaskPart(.brush)]), LocalMask(id: "b", parts: [MaskPart(.hair)]),
        ])
        await model.commitEditState()
        for id in ["a", "b"] {
            model.recordBrushStroke(
                SkinRegionWiringTests.dab, maskSize: Self.size, target: .region, maskID: id)
        }
        model.recordBrushStroke(SkinRegionWiringTests.dab, maskSize: Self.size, target: .skin)
        model.removeMask("a")
        #expect(model.masks.map(\.id) == ["b"])
        #expect(model.activeStrokes.map(\.maskID) == ["b", nil])
        await model.undo()
        #expect(model.masks.map(\.id) == ["a", "b"] && model.hasStrokes(on: "a"))
        model.removeAllMasks()
        #expect(model.masks.isEmpty && model.activeStrokes.map(\.target) == [.skin])
    }

    @Test("Joining keeps the sliders of the one, and the regions and strokes of both")
    func merging() async throws {
        let (model, temp) = try await Self.open()
        defer { temp.cleanUp() }
        var inverted = LocalMask(id: "c", parts: [MaskPart(.background)])
        inverted.isInverted = true
        model.addMasks([
            LocalMask(
                id: "a", parts: [MaskPart(.hair, person: 0)],
                values: EditSection(sliders: ["exposure": 25], in: "color")),
            LocalMask(
                id: "b", parts: [MaskPart(.person, person: 1), MaskPart(.lips, person: 1, removes: true)]),
            inverted,
        ])
        await model.commitEditState()
        model.recordBrushStroke(
            SkinRegionWiringTests.dab, maskSize: Self.size, target: .region, maskID: "b")
        #expect(model.masksToMerge(with: "a").map(\.id) == ["b"])
        #expect(model.masksToMerge(with: "c").isEmpty)
        model.mergeMasks(["b", "c"], into: "a")
        #expect(model.masks.map(\.id) == ["a", "c"])
        let joined = try #require(model.mask("a"))
        #expect(joined.values.slider("exposure") == 25)
        // The lips go from the person they belong to, before the hair is added.
        #expect(joined.parts.map(\.kind) == [.person, .lips, .hair])
        #expect(model.activeStrokes.map(\.maskID) == ["a"])
        await model.undo()
        #expect(model.masks.map(\.id) == ["a", "b", "c"])
        #expect(model.activeStrokes.map(\.maskID) == ["b"])
    }

    // MARK: - The tool

    @Test("The panel, its brush and its red are gone with the tool")
    func tool() throws {
        let chrome = EditorChrome()
        chrome.tab = .edit
        let item = try #require(RailLayout.items.first { $0.id == "masks" })
        chrome.selectRailItem(item)
        #expect(chrome.macTool == .mask && chrome.isRailItemActive(item))
        #expect(!chrome.isRailItemActive(RailLayout.colorItem) && chrome.tintedMask == nil)
        chrome.pickedMask = "a"
        #expect(chrome.tintedMask == "a")
        chrome.showsMaskArea = false
        #expect(chrome.tintedMask == nil)
        chrome.hoveredMask = "b"
        #expect(chrome.tintedMask == "b")
        chrome.hoveredMask = nil
        chrome.maskBrush = .subtract
        #expect(chrome.isPainting && chrome.tintedMask == "a")
        chrome.pickedMask = "b"
        #expect(chrome.maskBrush == nil)
        chrome.maskBrush = .add
        chrome.selectRailItem(item)
        #expect(chrome.macTool == .pan && chrome.maskBrush == nil && chrome.tintedMask == nil)
        chrome.selectRailItem(item)
        chrome.selectRailItem(RailLayout.colorItem)
        #expect(chrome.macTool == .pan && chrome.isRailItemActive(RailLayout.colorItem))
    }

    // MARK: - The canvas

    @Test("A painted mask reaches the render and the red; a deleted one leaves it")
    func canvas() async throws {
        guard let context = MetalContext.shared else { return }
        try await ExportMaskWiringTests.withFlags(manualMask: true) {
            let (image, url) = try ManualMaskBrushWiringTests.decodedFixture()
            defer { try? FileManager.default.removeItem(at: url) }
            let live = LivePreviewController(renderer: try LivePreviewRenderer(context: context))
            var state = EditState()
            state.localMasks = [
                LocalMask(
                    id: "a", parts: [MaskPart(.brush)],
                    values: EditSection(sliders: ["exposure": 20], in: "color"))
            ]
            await live.open(image, contentHash: "a", editState: state)
            #expect(live.renderRequest.localMasks.allSatisfy { $0.brush == nil })

            var settings = ManualMaskBrushSettings()
            settings.mode = .add
            live.beginMaskCorrection(at: CGPoint(x: 100, y: 100), of: "a", settings: settings)
            live.extendMaskCorrection(to: CGPoint(x: 140, y: 100))
            let (finished, id) = try #require(live.endMaskCorrection())
            #expect(id == "a" && live.renderRequest.localMasks.first?.brush != nil)
            // Neither the skin nor the old gate takes the stroke for its own.
            #expect(live.renderRequest.gateMasks.isEmpty && live.renderRequest.skinRegion == nil)

            var stored = finished.normalized(imageSize: image.pixelSize, target: .region)
            stored.maskID = "a"
            live.setManualMaskStrokes([])
            #expect(live.renderRequest.localMasks.allSatisfy { $0.brush == nil })
            live.setManualMaskStrokes([stored])
            #expect(live.renderRequest.localMasks.first?.brush != nil)

            live.tintedMask = "a"
            #expect(live.renderRequest.localMasks.last?.isTint == true)
            live.tintedMask = nil
            live.update(editState: EditState())
            #expect(live.renderRequest.localMasks.isEmpty)
            // Undone: the mask is there before its strokes are asked for again.
            live.update(editState: state)
            #expect(live.renderRequest.localMasks.first?.brush != nil)

            await live.open(
                image, contentHash: "b", editState: state, manualMaskStrokes: [stored])
            #expect(live.renderRequest.localMasks.first?.brush != nil)
        }
    }
}
