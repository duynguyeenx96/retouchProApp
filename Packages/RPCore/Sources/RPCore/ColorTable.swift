import CryptoKit
import Darwin
import Foundation

/// A 3D LUT: the colour that comes out for a grid of colours that go in
/// (docs/ADR-0048). Read from a `.cube` file, kept as a compact file of its own.
public struct ColorTable: Hashable, Sendable {
    /// Grid points a side.
    public let size: Int
    /// The colours the first and the last grid point stand for.
    public let low: SIMD3<Float>
    public let high: SIMD3<Float>
    /// Red, green, blue for each point; red runs fastest.
    public let values: [Float]

    public static let sizes = 2...129

    public enum Failure: Error, Equatable {
        case notACube
        /// A `LUT_1D_SIZE` file: curves, not a table.
        case oneDimensional
    }

    public init(
        size: Int, low: SIMD3<Float> = SIMD3(repeating: 0),
        high: SIMD3<Float> = SIMD3(repeating: 1), values: [Float]
    ) throws {
        guard Self.sizes.contains(size), values.count == size * size * size * 3,
            values.allSatisfy(\.isFinite), (0..<3).allSatisfy({ high[$0] > low[$0] })
        else { throw Failure.notACube }
        self.size = size
        self.low = low
        self.high = high
        self.values = values
    }

    // MARK: - .cube

    public init(cube data: Data) throws {
        var size = 0
        var low = SIMD3<Float>(repeating: 0)
        var high = SIMD3<Float>(repeating: 1)
        var values: [Float] = []
        var bytes = [UInt8](data)
        bytes.append(0)
        try bytes.withUnsafeBufferPointer { buffer in
            let text = UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: CChar.self)
            let end = buffer.count - 1
            var at = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
            func isBreak(_ i: Int) -> Bool { buffer[i] == 10 || buffer[i] == 13 }
            /// The numbers from `start` to the end of the line.
            func numbers(from start: Int) -> [Float] {
                var found: [Float] = []
                var i = start
                while i < end, !isBreak(i), found.count < 4 {
                    if buffer[i] == 32 || buffer[i] == 9 {
                        i += 1
                        continue
                    }
                    var stop: UnsafeMutablePointer<CChar>?
                    let value = strtof(text + i, &stop)
                    let next = stop.map { UnsafePointer($0) - text } ?? i
                    guard next > i else { return [] }
                    found.append(value)
                    i = next
                }
                return found
            }
            while at < end {
                while at < end, isBreak(at) || buffer[at] == 32 || buffer[at] == 9 { at += 1 }
                guard at < end else { break }
                let first = buffer[at]
                if (48...57).contains(first) || first == 45 || first == 43 || first == 46 {
                    let line = numbers(from: at)
                    guard line.count == 3, size > 0 else { throw Failure.notACube }
                    values += line
                } else if first != 35 {
                    var stop = at
                    while stop < end, !isBreak(stop), buffer[stop] != 32, buffer[stop] != 9 { stop += 1 }
                    let word = String(decoding: buffer[at..<stop], as: UTF8.self)
                    let line = numbers(from: stop)
                    switch word {
                    case "LUT_1D_SIZE": throw Failure.oneDimensional
                    case "LUT_3D_SIZE":
                        guard let n = line.first, n == n.rounded(), Self.sizes.contains(Int(n)) else {
                            throw Failure.notACube
                        }
                        size = Int(n)
                        values.reserveCapacity(size * size * size * 3)
                    case "DOMAIN_MIN" where line.count == 3: low = SIMD3(line[0], line[1], line[2])
                    case "DOMAIN_MAX" where line.count == 3: high = SIMD3(line[0], line[1], line[2])
                    case "LUT_3D_INPUT_RANGE" where line.count == 2:
                        low = SIMD3(repeating: line[0])
                        high = SIMD3(repeating: line[1])
                    default: break
                    }
                }
                while at < end, !isBreak(at) { at += 1 }
            }
        }
        try self.init(size: size, low: low, high: high, values: values)
    }

    // MARK: - Its own file

    private static let mark = Data("RPLT1\n".utf8)

    public var encoded: Data {
        var data = Self.mark
        let header: [Float] = [Float(size), low.x, low.y, low.z, high.x, high.y, high.z]
        for number in header + values {
            withUnsafeBytes(of: number.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    public init(encoded data: Data) throws {
        guard data.starts(with: Self.mark), (data.count - Self.mark.count) % 4 == 0 else {
            throw Failure.notACube
        }
        let bytes = [UInt8](data.dropFirst(Self.mark.count))
        let numbers = bytes.withUnsafeBytes { raw in
            (0..<bytes.count / 4).map {
                Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)))
            }
        }
        guard numbers.count > 7, numbers[0] >= 2, numbers[0] <= 129 else { throw Failure.notACube }
        try self.init(
            size: Int(numbers[0]), low: SIMD3(numbers[1], numbers[2], numbers[3]),
            high: SIMD3(numbers[4], numbers[5], numbers[6]), values: Array(numbers.dropFirst(7)))
    }

    /// The same table has the same name everywhere.
    public var id: String {
        SHA256.hash(data: encoded).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The colour that comes out, by the tetrahedron the colour lies in. The twin
    /// of `rp_table` in TableShaders.metal.
    public func color(for input: SIMD3<Float>) -> SIMD3<Float> {
        let last = Float(size - 1)
        let at = ((input - low) / (high - low)).clamped(
            lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1)) * last
        let base = SIMD3<Float>(at.x.rounded(.down), at.y.rounded(.down), at.z.rounded(.down))
            .clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: last - 1))
        let f = at - base
        func corner(_ offset: SIMD3<Float>) -> SIMD3<Float> {
            let p = base + offset
            let i = (Int(p.x) + size * (Int(p.y) + size * Int(p.z))) * 3
            return SIMD3(values[i], values[i + 1], values[i + 2])
        }
        // From the darkest corner to the brightest, along the largest part first.
        let order = [0, 1, 2].sorted { f[$0] == f[$1] ? $0 < $1 : f[$0] > f[$1] }
        var offset = SIMD3<Float>(repeating: 0)
        var before = corner(offset)
        var result = before
        for axis in order {
            offset[axis] = 1
            let next = corner(offset)
            result += (next - before) * f[axis]
            before = next
        }
        return result
    }
}

/// Where the tables are: each project keeps the ones its photos use, the preset
/// library the ones of its presets. A table's name is its content, so it does not
/// matter which copy is read.
public enum ColorTables {
    public static let directoryName = "luts"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var directories: [URL] = []
    nonisolated(unsafe) private static var recent: [(id: String, table: ColorTable)] = []

    public static func register(_ directory: URL) {
        lock.withLock {
            if !directories.contains(directory) { directories.append(directory) }
        }
    }

    public static func url(of id: String) -> URL? {
        lock.withLock { directories }
            .map { fileURL(of: id, in: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func fileURL(of id: String, in directory: URL) -> URL {
        directory.appendingPathComponent("\(id).lut")
    }

    public static func table(_ id: String) -> ColorTable? {
        if let known = lock.withLock({ recent.first { $0.id == id }?.table }) { return known }
        guard isName(id), let url = url(of: id), let data = try? Data(contentsOf: url),
            let table = try? ColorTable(encoded: data)
        else { return nil }
        lock.withLock {
            recent.insert((id, table), at: 0)
            if recent.count > 4 { recent.removeLast() }
        }
        return table
    }

    /// Writes `table` into `directory` unless it is there. Returns its name.
    @discardableResult
    public static func save(_ table: ColorTable, in directory: URL) throws -> String {
        let id = table.id
        try write(table.encoded, id, in: directory)
        return id
    }

    /// Brings a table that is somewhere else into `directory`.
    public static func copy(_ id: String, to directory: URL) throws {
        guard isName(id), !FileManager.default.fileExists(atPath: fileURL(of: id, in: directory).path),
            let source = url(of: id)
        else { return }
        try write(try Data(contentsOf: source), id, in: directory)
    }

    public static func remove(_ id: String, from directory: URL) {
        guard isName(id) else { return }
        try? FileManager.default.removeItem(at: fileURL(of: id, in: directory))
    }

    private static func write(_ data: Data, _ id: String, in directory: URL) throws {
        let url = fileURL(of: id, in: directory)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// A document may have come from anywhere; a name is never a path.
    private static func isName(_ id: String) -> Bool {
        id.count == 32 && id.allSatisfy(\.isHexDigit)
    }
}

extension ProjectStore {
    public var colorTablesURL: URL {
        bundleURL.appendingPathComponent(ColorTables.directoryName, isDirectory: true)
    }
}

extension PresetLibraryStore {
    public var colorTablesURL: URL {
        rootURL.appendingPathComponent(ColorTables.directoryName, isDirectory: true)
    }
}

extension EditSection {
    enum TableKey {
        static let id = "lut"
        static let amount = "lutAmount"
    }

    /// The name of the table a preset's colour ends with.
    public var colorTableID: String? { self[TableKey.id]?.stringValue }

    public init(colorTable id: String) {
        self.init(values: [TableKey.id: .string(id)])
    }
}

extension EditState {
    /// The preset layer's table and how much of it, 0…1.
    public var lookTable: (id: String, strength: Double)? {
        let look = self[section: SectionKey.look]
        guard let id = look.colorTableID else { return nil }
        let own = look[EditSection.TableKey.amount]?.numberValue ?? 100
        let strength = Slider.clamp(own) * lookAmount / 10_000
        return strength > 0 ? (id, strength) : nil
    }
}
