import CoreGraphics
import RPEngine
import Testing

@testable import RPUI

/// The phone's fingers on a tool, and the buttons that stand in for ⌥ and ⌘
/// (docs/ADR-0054).
@MainActor
@Suite("Tools on the phone")
struct ToolTouchTests {
    private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    @Test("A tap is a press where it landed, though the finger shook")
    func tap() {
        var touch = ToolTouch()
        #expect(touch.began(1, at: p(50, 50)).isEmpty)
        #expect(touch.moved([(1, p(53, 52))]).isEmpty)
        #expect(touch.ended(1) == [.press(p(50, 50)), .lift(start: p(50, 50), moved: false)])
        // And the next one starts afresh.
        #expect(touch.began(2, at: p(9, 9)).isEmpty)
        #expect(touch.ended(2) == [.press(p(9, 9)), .lift(start: p(9, 9), moved: false)])
    }

    @Test("A stroke starts where the finger came down and keeps every point")
    func stroke() {
        var touch = ToolTouch()
        _ = touch.began(1, at: p(0, 0))
        #expect(touch.moved([(1, p(10, 0))]) == [.press(p(0, 0)), .drag(p(10, 0))])
        #expect(touch.moved([(1, p(12, 1)), (1, p(14, 3))]) == [.drag(p(12, 1)), .drag(p(14, 3))])
        #expect(touch.ended(1) == [.lift(start: p(0, 0), moved: true)])
    }

    @Test("Two fingers move and zoom the photo and leave no mark")
    func pinch() {
        var touch = ToolTouch()
        #expect(touch.began(1, at: p(100, 100)).isEmpty)
        #expect(touch.began(2, at: p(200, 100)).isEmpty)
        #expect(
            touch.moved([(1, p(50, 100)), (2, p(250, 100))])
                == [.pan(.zero), .zoom(2, at: p(150, 100))])
        #expect(
            touch.moved([(1, p(60, 120)), (2, p(260, 120))])
                == [.pan(CGSize(width: 10, height: 20)), .zoom(1, at: p(160, 120))])
        // The finger left on the glass does not start painting.
        #expect(touch.ended(2).isEmpty)
        #expect(touch.moved([(1, p(0, 0))]).isEmpty)
        // Putting the other one back goes on from there, without a jump.
        #expect(touch.began(3, at: p(100, 0)).isEmpty)
        #expect(
            touch.moved([(3, p(100, 0))]) == [.pan(.zero), .zoom(1, at: p(50, 0))])
        #expect(touch.ended(1).isEmpty && touch.ended(3).isEmpty)
        #expect(touch.began(4, at: p(5, 5)).isEmpty)
        #expect(touch.ended(4).count == 2)
    }

    @Test("A late second finger takes back a short stroke, not a long one")
    func lateFinger() {
        var short = ToolTouch()
        _ = short.began(1, at: p(0, 0))
        _ = short.moved([(1, p(12, 0))])
        #expect(short.began(2, at: p(80, 0)) == [.cancel])
        #expect(short.ended(1).isEmpty && short.ended(2).isEmpty)

        var long = ToolTouch()
        _ = long.began(1, at: p(0, 0))
        _ = long.moved([(1, p(30, 0))])
        _ = long.moved([(1, p(60, 0))])
        #expect(long.began(2, at: p(200, 300)).isEmpty)
        #expect(long.moved([(1, p(70, 0)), (2, p(201, 300))]) == [.drag(p(70, 0))])
        #expect(long.ended(2).isEmpty)
        #expect(long.moved([(1, p(75, 0))]) == [.drag(p(75, 0))])
        #expect(long.ended(1) == [.lift(start: p(0, 0), moved: true)])
        #expect(long.began(3, at: p(1, 1)).isEmpty)
        #expect(long.ended(3).count == 2)
    }

    @Test("A phone call takes back what was being painted")
    func interrupted() {
        var touch = ToolTouch()
        _ = touch.began(1, at: p(0, 0))
        #expect(touch.cancelled().isEmpty)
        _ = touch.began(1, at: p(0, 0))
        _ = touch.moved([(1, p(90, 0))])
        #expect(touch.cancelled() == [.cancel])
        #expect(touch.began(2, at: p(3, 3)).isEmpty)
        #expect(touch.ended(2).count == 2)
    }

    @Test("What a button armed goes away with the kind, the photo and the tool")
    func armed() {
        let chrome = EditorChrome()
        chrome.macTool = .heal
        chrome.retouchMode = .clone
        chrome.retouchTap = .option
        chrome.retouchMode = .heal
        #expect(chrome.retouchTap == .none)
        chrome.retouchTap = .command
        chrome.forgetRetouching()
        #expect(chrome.retouchTap == .none)
        chrome.retouchTap = .command
        chrome.macTool = .pan
        #expect(chrome.retouchTap == .none)
    }

    @Test("The phone is never told about keys it does not have")
    func words() {
        for mode in RetouchMode.allCases {
            for hasSource in [false, true] {
                for tap in [RetouchPress.Key.none, .option, .command] {
                    let hint = RetouchWords.hint(
                        mode: mode, hasSource: hasSource, tap: tap, touch: true)
                    for key in ["⌥", "⌘", "⌫", "[", "Phím"] { #expect(!hint.contains(key)) }
                }
            }
            let long = RetouchWords.help(mode, touch: true) + RetouchWords.keys(mode, touch: true)
            for key in ["⌥", "⌘", "⌫", "[", "Phím"] { #expect(!long.contains(key)) }
            #expect(RetouchWords.keys(mode, touch: false).contains("⌘"))
        }
        #expect(!RetouchWords.needsSource(touch: true).contains("⌥"))
    }
}
