#if os(iOS)
    import SwiftUI
    import UIKit

    /// Lies over the canvas while a tool is on and reads the fingers itself: SwiftUI
    /// has no drag that knows whether a second finger is down.
    struct ToolTouchSurface: UIViewRepresentable {
        let handle: (ToolTouch.Event) -> Void

        func makeUIView(context: Context) -> TouchView {
            let view = TouchView()
            view.isMultipleTouchEnabled = true
            view.isExclusiveTouch = true
            view.backgroundColor = .clear
            view.handle = handle
            return view
        }

        func updateUIView(_ view: TouchView, context: Context) { view.handle = handle }

        final class TouchView: UIView {
            var handle: ((ToolTouch.Event) -> Void)?
            private var fingers = ToolTouch()

            private func id(_ touch: UITouch) -> Int { ObjectIdentifier(touch).hashValue }
            private func send(_ events: [ToolTouch.Event]) { events.forEach { handle?($0) } }

            override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
                for touch in touches { send(fingers.began(id(touch), at: touch.location(in: self))) }
            }

            override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
                // Every place the finger was, so a fast stroke keeps its curve.
                var points: [(id: Int, at: CGPoint)] = []
                for touch in touches {
                    let all = event?.coalescedTouches(for: touch) ?? [touch]
                    points += all.map { (id(touch), $0.location(in: self)) }
                }
                send(fingers.moved(points))
            }

            override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
                for touch in touches { send(fingers.ended(id(touch))) }
            }

            override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
                send(fingers.cancelled())
            }

            override func willMove(toWindow newWindow: UIWindow?) {
                super.willMove(toWindow: newWindow)
                if newWindow == nil { send(fingers.cancelled()) }
            }
        }
    }
#endif
