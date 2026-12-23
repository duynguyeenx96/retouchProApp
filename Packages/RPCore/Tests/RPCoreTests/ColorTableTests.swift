import Foundation
import Testing

@testable import RPCore

/// `.cube` files and where they are kept (docs/ADR-0048).
@Suite("Colour tables")
struct ColorTableTests {

    /// Swaps red and blue; red runs fastest in a `.cube`.
    static func swapped(size: Int, header: String = "", ending: String = "\n") -> Data {
        var lines = ["# made for a test", "TITLE \"Swap 1 2 3\"", "", "LUT_3D_SIZE\t\(size)", header]
        let last = Double(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    lines.append("\(Double(b) / last) \(Double(g) / last)\t\(Double(r) / last) ")
                }
            }
        }
        return Data(lines.joined(separator: ending).utf8)
    }

    private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        (0..<3).allSatisfy { abs(a[$0] - b[$0]) < 1e-5 }
    }

    @Test("Reads a cube with comments, titles, tabs and either line ending",
        arguments: ["\n", "\r\n"], [2, 5])
    func reading(ending: String, size: Int) throws {
        for data in [
            Self.swapped(size: size, ending: ending),
            Data([0xEF, 0xBB, 0xBF]) + Self.swapped(size: size, ending: ending),
        ] {
            let table = try ColorTable(cube: data)
            #expect(table.size == size)
            for c in [SIMD3<Float>(0.1, 0.5, 0.9), SIMD3(1, 0, 0), SIMD3(0.33, 0.33, 0.33)] {
                #expect(near(table.color(for: c), SIMD3(c.z, c.y, c.x)))
            }
            #expect(near(table.color(for: SIMD3(-1, 2, 0.5)), SIMD3(0.5, 1, 0)))
        }
    }

    @Test("The domain says which colours the grid spans")
    func domain() throws {
        let table = try ColorTable(
            cube: Self.swapped(size: 3, header: "DOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2"))
        #expect(near(table.color(for: SIMD3(1, 0, 0.5)), SIMD3(0.25, 0, 0.5)))
    }

    @Test("What is not a whole 3D table is refused")
    func refused() throws {
        let whole = String(decoding: Self.swapped(size: 2), as: UTF8.self)
        for bad in [
            "", "hello", "LUT_3D_SIZE 2", "LUT_3D_SIZE 1\n0 0 0", "LUT_3D_SIZE 4000\n0 0 0",
            "LUT_3D_SIZE nan", "0 0 0", whole + "\n1 1 1", whole.replacingOccurrences(of: "0.0", with: "x"),
            whole + "\n1 1", whole.replacingOccurrences(of: "1.0", with: "1e99"),
        ] {
            #expect(throws: ColorTable.Failure.notACube, "\(bad.prefix(30))") {
                try ColorTable(cube: Data(bad.utf8))
            }
        }
        #expect(throws: ColorTable.Failure.oneDimensional) {
            try ColorTable(cube: Data("LUT_1D_SIZE 2\n0 0 0\n1 1 1".utf8))
        }
        let encoded = try ColorTable(cube: Self.swapped(size: 2)).encoded
        #expect(throws: ColorTable.Failure.notACube) { try ColorTable(encoded: encoded.dropLast(4)) }
        #expect(throws: ColorTable.Failure.notACube) { try ColorTable(encoded: Data()) }
    }

    @Test("Saved once, found by name, copied to where it is needed, removed there only")
    func storing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("luts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (one, two) = (root.appendingPathComponent("a"), root.appendingPathComponent("b"))
        // Its own values, so that no other test has the same table in memory.
        let table = try ColorTable(size: 2, values: (0..<24).map { _ in Float.random(in: 0...1) })
        #expect(try ColorTable(encoded: table.encoded) == table)
        let id = try ColorTables.save(table, in: one)
        #expect(ColorTables.url(of: id) == nil)
        ColorTables.register(one)
        #expect(ColorTables.table(id) == table)
        try ColorTables.copy(id, to: two)
        ColorTables.remove(id, from: one)
        #expect(ColorTables.url(of: id) == nil)
        ColorTables.register(two)
        #expect(ColorTables.url(of: id) != nil)
        try ColorTables.copy("../../a", to: two)
        #expect(ColorTables.table("../../a") == nil)
    }

    @Test("A preset saved from a photo keeps the table at the strength it was seen with")
    func flattening() {
        var state = EditState()
        state.setSlider("contrast", in: EditState.SectionKey.color, to: 10)
        #expect(state.lookTable == nil)
        let id = String(repeating: "a", count: 32)
        state.setLook(
            Preset(name: "LUT", sections: ["color": EditSection(colorTable: id)]), amount: 60)
        #expect(state.lookTable?.id == id && state.lookTable?.strength == 0.6)
        let flat = state.flattenedForPreset[section: EditState.SectionKey.color]
        #expect(flat.slider("contrast") == 10 && flat.colorTableID == id)
        var again = EditState()
        again.setLook(Preset(name: "2", sections: ["color": flat]), amount: 50)
        #expect(abs((again.lookTable?.strength ?? 0) - 0.3) < 1e-9)
        again.lookAmount = 0
        #expect(again.lookTable == nil)
    }
}
