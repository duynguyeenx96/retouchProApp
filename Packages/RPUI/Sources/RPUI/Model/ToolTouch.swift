import CoreGraphics

/// What the fingers on the canvas mean while a tool is on (docs/ADR-0054): one is
/// the tool's, two move and zoom the photo. Knows nothing of UIKit, so the rules
/// can be tested anywhere.
struct ToolTouch {
    enum Event: Equatable {
        case press(CGPoint)
        case drag(CGPoint)
        /// `start` is where the finger came down; `moved` is `false` for a tap.
        case lift(start: CGPoint, moved: Bool)
        /// A second finger came down: what the first one began was not meant.
        case cancel
        case pan(CGSize)
        case zoom(CGFloat, at: CGPoint)
    }

    /// A finger that stays within this is tapping. Nothing is passed on before,
    /// so the first finger of a pinch leaves no mark.
    static let slop: CGFloat = 6
    /// A stroke this long was meant: another finger, or the side of the hand, no
    /// longer takes it back.
    static let meant: CGFloat = 40

    private enum Phase: Equatable {
        case idle
        case waiting(id: Int, start: CGPoint)
        case tool(id: Int, start: CGPoint, last: CGPoint, travelled: CGFloat)
        case moving(centre: CGPoint, spread: CGFloat)
        /// Until every finger is up.
        case spent
    }
    private var phase = Phase.idle
    private var down: [(id: Int, at: CGPoint)] = []

    mutating func began(_ id: Int, at point: CGPoint) -> [Event] {
        down.append((id, point))
        switch phase {
        case .idle:
            phase = .waiting(id: id, start: point)
            return []
        case .tool(_, _, _, let travelled):
            guard travelled < Self.meant else { return [] }
            startMoving()
            return [.cancel]
        case .waiting, .moving, .spent:
            startMoving()
            return []
        }
    }

    mutating func moved(_ points: [(id: Int, at: CGPoint)]) -> [Event] {
        for (id, point) in points {
            if let index = down.firstIndex(where: { $0.id == id }) { down[index].at = point }
        }
        switch phase {
        case .waiting(let id, let start):
            guard let now = points.last(where: { $0.id == id })?.at,
                Self.distance(start, now) > Self.slop
            else { return [] }
            phase = .tool(id: id, start: start, last: now, travelled: Self.distance(start, now))
            return [.press(start), .drag(now)]
        case .tool(let id, let start, var last, var travelled):
            let mine = points.filter { $0.id == id }.map(\.at)
            for point in mine {
                travelled += Self.distance(last, point)
                last = point
            }
            phase = .tool(id: id, start: start, last: last, travelled: travelled)
            return mine.map(Event.drag)
        case .moving(let centre, let spread):
            startMoving()
            guard case .moving(let newCentre, let newSpread) = phase else { return [] }
            var events = [Event.pan(CGSize(width: newCentre.x - centre.x, height: newCentre.y - centre.y))]
            if spread > 1, newSpread > 1 { events.append(.zoom(newSpread / spread, at: newCentre)) }
            return events
        case .idle, .spent:
            return []
        }
    }

    mutating func ended(_ id: Int) -> [Event] {
        down.removeAll { $0.id == id }
        var events: [Event] = []
        switch phase {
        case .waiting(id, let start):
            events = [.press(start), .lift(start: start, moved: false)]
            phase = .spent
        case .tool(id, let start, _, _):
            events = [.lift(start: start, moved: true)]
            phase = .spent
        case .moving:
            startMoving()
        default:
            break
        }
        if down.isEmpty { phase = .idle }
        return events
    }

    mutating func cancelled() -> [Event] {
        defer {
            phase = .idle
            down = []
        }
        if case .tool = phase { return [.cancel] }
        return []
    }

    private mutating func startMoving() {
        guard down.count >= 2 else {
            phase = .spent
            return
        }
        let (a, b) = (down[0].at, down[1].at)
        phase = .moving(
            centre: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), spread: Self.distance(a, b))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
