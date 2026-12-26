import CoreGraphics
import Foundation

/// One thing a mask covers: a part of a person, everyone, the background, or an object
/// picked in the photo (docs/ADR-0065). It says *what*, never which pixels: those are found
/// again in every photo, so the same mask works on the next one.
public struct MaskPart: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case person, faceSkin, bodySkin, hair, brows, eyes, lips, teeth, clothes
        case background
        case object
        /// Nothing by itself: only what is painted.
        case brush

        /// What can be picked of a person, in the order it is offered.
        public static let ofPerson: [Kind] = [
            .person, .faceSkin, .bodySkin, .hair, .eyes, .brows, .lips, .teeth, .clothes,
        ]
        public var belongsToPerson: Bool { Self.ofPerson.contains(self) }
    }

    public var kind: Kind
    /// Counted from the left of the photo, from 0. `nil` is everyone.
    public var person: Int?
    /// Where that person's face was, 0–1 across and down. It finds them again when the
    /// count changes, and is left behind when the mask goes to another photo.
    public var place: CGPoint?
    /// The edge of an ``Kind/object``, as closed lines, 0–1 across and down.
    public var outline: [[CGPoint]]
    /// Taken away from what the parts before it cover.
    public var removes: Bool

    public init(
        _ kind: Kind, person: Int? = nil, place: CGPoint? = nil, outline: [[CGPoint]] = [],
        removes: Bool = false
    ) {
        self.kind = kind
        self.person = person
        self.place = place
        self.outline = outline
        self.removes = removes
    }
}

/// A region of the photo with light and colour of its own (docs/ADR-0065).
public struct LocalMask: Hashable, Sendable, Identifiable {
    public var id: String
    /// What the user called it; the parts name it otherwise.
    public var name: String?
    public var parts: [MaskPart]
    public var isInverted: Bool
    public var isOn: Bool
    /// 0…100 of what the sliders say.
    public var amount: Double
    /// The sliders, by their names in ``EditState/SectionKey/color``.
    public var values: EditSection

    public init(
        id: String = UUID().uuidString, name: String? = nil, parts: [MaskPart],
        isInverted: Bool = false, isOn: Bool = true, amount: Double = 100,
        values: EditSection = EditSection()
    ) {
        self.id = id
        self.name = name
        self.parts = parts
        self.isInverted = isInverted
        self.isOn = isOn
        self.amount = amount
        self.values = values
    }

    /// Changes nothing in the picture.
    public var isNeutral: Bool { !isOn || amount <= 0 || values.isEmpty }

    /// The one person every part belongs to, if there is one.
    public var onlyPerson: Int? {
        guard let first = parts.first, first.kind.belongsToPerson, let person = first.person,
            parts.allSatisfy({ $0.kind.belongsToPerson && $0.person == person })
        else { return nil }
        return person
    }

    /// The same mask for another photo. An object or a stroke of the brush is only in the
    /// photo it was made in.
    public var forAnotherPhoto: LocalMask? {
        var copy = self
        copy.parts = parts.filter { $0.kind != .object && $0.kind != .brush }.map {
            var part = $0
            part.place = nil
            return part
        }
        return copy.parts.contains { !$0.removes } ? copy : nil
    }
}

extension EditState.SectionKey {
    /// ``EditState/localMasks``. Not in ``all``: it is not a panel of plain sliders.
    public static let localMasks = "localMasks"
}

extension EditState {
    public static let mostLocalMasks = 32
    private static let listKey = "list"

    /// Oldest first; each works on what the ones before it made.
    public var localMasks: [LocalMask] {
        get {
            guard case .array(let items)? = self[section: SectionKey.localMasks][Self.listKey]
            else { return [] }
            return items.prefix(Self.mostLocalMasks).compactMap(LocalMask.init)
        }
        set {
            self[section: SectionKey.localMasks][Self.listKey] =
                newValue.isEmpty
                ? nil : .array(newValue.prefix(Self.mostLocalMasks).map(\.json))
        }
    }

    /// Ready to be pasted on another photo.
    public var withMasksForAnotherPhoto: EditState {
        guard sections[SectionKey.localMasks] != nil else { return self }
        var state = self
        state.localMasks = localMasks.compactMap(\.forAnotherPhoto)
        return state
    }
}

extension LocalMask {
    init?(_ json: JSONValue) {
        guard case .object(let object) = json, let id = object["id"]?.stringValue,
            case .array(let parts)? = object["parts"]
        else { return nil }
        self.init(
            id: id, name: object["name"]?.stringValue, parts: parts.compactMap(MaskPart.init),
            isInverted: object["inverted"]?.boolValue ?? false,
            isOn: object["on"]?.boolValue ?? true,
            amount: Slider.clamp(object["amount"]?.numberValue ?? 100))
        // A part from a newer build is unknown here, and the rest would cover the wrong place.
        guard self.parts.count == parts.count, !parts.isEmpty else { return nil }
        if case .object(let values)? = object["values"] {
            self.values = EditSection(
                sliders: values.compactMapValues(\.numberValue), in: EditState.SectionKey.color)
        }
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id), "parts": .array(parts.map(\.json)),
        ]
        if let name { object["name"] = .string(name) }
        if isInverted { object["inverted"] = .bool(true) }
        if !isOn { object["on"] = .bool(false) }
        if amount != 100 { object["amount"] = .number(amount) }
        if !values.isEmpty { object["values"] = .object(values.values) }
        return .object(object)
    }
}

/// Points as they are kept in the document: x and y in turn, 0–1 across and down.
enum OutlineJSON {
    static func points(_ value: JSONValue?) -> [CGPoint] {
        guard case .array(let items)? = value else { return [] }
        let numbers = items.compactMap(\.numberValue).filter(\.isFinite)
        return stride(from: 0, to: numbers.count - 1, by: 2).map {
            CGPoint(x: numbers[$0], y: numbers[$0 + 1])
        }
    }

    static func lines(_ value: JSONValue?) -> [[CGPoint]] {
        guard case .array(let lines)? = value else { return [] }
        return lines.map { points($0) }.filter { $0.count > 2 }
    }

    static func json(_ points: [CGPoint]) -> JSONValue {
        // A hundred-thousandth of the photo is far below a pixel.
        func short(_ value: CGFloat) -> JSONValue {
            .number((Double(value) * 100_000).rounded() / 100_000)
        }
        return .array(points.flatMap { [short($0.x), short($0.y)] })
    }

    static func json(_ lines: [[CGPoint]]) -> JSONValue { .array(lines.map { json($0) }) }
}

extension MaskPart {
    init?(_ json: JSONValue) {
        guard case .object(let object) = json,
            let kind = object["kind"]?.stringValue.flatMap(Kind.init(rawValue:))
        else { return nil }
        let outline = OutlineJSON.lines(object["outline"])
        if kind == .object, outline.isEmpty { return nil }
        self.init(
            kind, person: object["person"]?.numberValue.map { max(0, Int(min($0, 1000))) },
            place: OutlineJSON.points(object["place"]).first, outline: outline,
            removes: object["removes"]?.boolValue ?? false)
    }

    var json: JSONValue {
        var object: [String: JSONValue] = ["kind": .string(kind.rawValue)]
        if let person { object["person"] = .number(Double(person)) }
        if let place { object["place"] = OutlineJSON.json([place]) }
        if !outline.isEmpty { object["outline"] = OutlineJSON.json(outline) }
        if removes { object["removes"] = .bool(true) }
        return .object(object)
    }
}
