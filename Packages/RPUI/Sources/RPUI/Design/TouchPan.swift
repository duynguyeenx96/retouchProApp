#if os(iOS)
    import SwiftUI
    import UIKit

    /// A drag on a control inside a scrolling sheet that decides once, as the finger starts
    /// to move, whether it is the control's. When it is not, the list scrolls.
    ///
    /// SwiftUI's `DragGesture` cannot say no: it has the touch by the time its first
    /// `onChanged` runs, and a flick that began on a slider then moved nothing.
    struct TouchPan: UIGestureRecognizerRepresentable {
        /// Where the finger came down and which way it is going.
        let isMine: (_ start: CGPoint, _ direction: CGSize) -> Bool
        /// Start, and how far the finger has gone since the pan began.
        let onChanged: (_ start: CGPoint, _ travelled: CGSize) -> Void
        let onEnded: () -> Void

        /// Sideways, for a slider in a list that scrolls up and down.
        static func isSideways(_ direction: CGSize) -> Bool {
            abs(direction.width) > abs(direction.height)
        }

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
            Coordinator(converter: converter)
        }

        func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
            let pan = UIPanGestureRecognizer()
            pan.maximumNumberOfTouches = 1
            pan.delegate = context.coordinator
            context.coordinator.isMine = isMine
            return pan
        }

        func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
            context.coordinator.isMine = isMine
        }

        func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
            switch pan.state {
            case .began:
                // What it took to tell the direction does not move the control.
                pan.setTranslation(.zero, in: pan.view)
            case .changed:
                let travelled = pan.translation(in: pan.view)
                onChanged(
                    context.coordinator.start,
                    CGSize(width: travelled.x, height: travelled.y))
            case .ended, .cancelled, .failed:
                onEnded()
            default:
                break
            }
        }

        @MainActor
        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            let converter: CoordinateSpaceConverter
            var isMine: (CGPoint, CGSize) -> Bool = { _, _ in false }
            private(set) var start = CGPoint.zero
            private var down = CGPoint.zero

            init(converter: CoordinateSpaceConverter) { self.converter = converter }

            func gestureRecognizer(
                _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
            ) -> Bool {
                down = touch.location(in: nil)
                return true
            }

            /// Measured from where the finger came down: the pan's own translation leaves
            /// out the first points.
            func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                let at = recognizer.location(in: nil)
                let direction = CGSize(width: at.x - down.x, height: at.y - down.y)
                let now = converter.localLocation
                start = CGPoint(x: now.x - direction.width, y: now.y - direction.height)
                return isMine(start, direction)
            }

            /// The list waits for the answer, which comes within the first few points.
            func gestureRecognizer(
                _ recognizer: UIGestureRecognizer,
                shouldBeRequiredToFailBy other: UIGestureRecognizer
            ) -> Bool {
                other is UIPanGestureRecognizer && other.view is UIScrollView
            }
        }
    }
#endif
