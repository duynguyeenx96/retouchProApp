import RPCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// The single-key shortcuts for culling, on both Mac tabs. Lightroom's keys.
enum EditorKey: Hashable {
    case rate(Int)
    case flag(ShotFlag)
    /// ← / → by photo; ↑ / ↓ by row, in the grid only.
    case move(Int)
    case moveRow(Int)
    case undo, redo, undoBatch
    /// R, the crop tool on and off. Only the edit tab has it.
    case crop
    /// Tab, the side panels away and back. Only the edit tab has it.
    case panels

    #if os(macOS)
        /// `characters` ignores modifiers, as `charactersIgnoringModifiers` gives it.
        init?(characters: String, modifiers: NSEvent.ModifierFlags) {
            let held = modifiers.intersection([.command, .option, .control, .shift])
            let key = characters.lowercased()
            switch (key, held) {
            case ("z", .command): self = .undo
            case ("z", [.command, .shift]): self = .redo
            case ("z", [.command, .option]): self = .undoBatch
            default:
                guard held.isEmpty, let scalar = key.unicodeScalars.first else { return nil }
                switch Int(scalar.value) {
                case NSLeftArrowFunctionKey: self = .move(-1)
                case NSRightArrowFunctionKey: self = .move(1)
                case NSUpArrowFunctionKey: self = .moveRow(-1)
                case NSDownArrowFunctionKey: self = .moveRow(1)
                default:
                    if let stars = Int(key), 0...5 ~= stars {
                        self = .rate(stars)
                    } else if let flag = ["p": ShotFlag.pick, "x": .reject, "u": .unflagged][key] {
                        self = .flag(flag)
                    } else if key == "r" {
                        self = .crop
                    } else if key == "\t" {
                        self = .panels
                    } else {
                        return nil
                    }
                }
            }
        }
    #endif

    static let summary = "0–5 chấm sao, P pick, X loại, U bỏ cờ, phím mũi tên để chuyển ảnh"
}

extension View {
    /// Calls `perform` for an ``EditorKey`` pressed in this window; `perform`
    /// returns `false` for a key it has no use for. Never while text is being
    /// typed. Does nothing on iOS.
    @ViewBuilder
    func onEditorKey(isEnabled: Bool = true, _ perform: @escaping (EditorKey) -> Bool) -> some View {
        #if os(macOS)
            background(EditorKeyMonitor(isEnabled: isEnabled, perform: perform))
        #else
            self
        #endif
    }
}

#if os(macOS)
    /// An event monitor rather than `.keyboardShortcut`: a plain-key shortcut
    /// needs an invisible button per key, and ⌘Z on such a button would take
    /// undo away from the text field being typed in.
    private struct EditorKeyMonitor: NSViewRepresentable {
        var isEnabled: Bool
        var perform: (EditorKey) -> Bool

        func makeNSView(context: Context) -> MonitorView { MonitorView() }

        func updateNSView(_ view: MonitorView, context: Context) {
            view.isEnabled = isEnabled
            view.perform = perform
        }

        final class MonitorView: NSView {
            var isEnabled = true
            var perform: (EditorKey) -> Bool = { _ in false }
            private var monitor: Any?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                guard window != nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                    return handled ? nil : event
                }
            }

            private func handle(_ event: NSEvent) -> Bool {
                guard isEnabled, let window, event.window === window,
                    window.attachedSheet == nil, !(window.firstResponder is NSText),
                    let key = EditorKey(
                        characters: event.charactersIgnoringModifiers ?? "",
                        modifiers: event.modifierFlags)
                else { return false }
                return perform(key)
            }
        }
    }
#endif

extension EditorModel {
    /// The keys that mean the same on both tabs. `targets` is what a rating or
    /// a flag lands on; `visible` is what ← / → walk through.
    ///
    /// Keys run strictly one after another, and `targets` is read when a key's
    /// turn comes: "→ P" typed fast must flag the photo the arrow opens, not the
    /// one that was still open when P went down.
    func handle(
        _ key: EditorKey, columns: Int? = nil,
        targets: @escaping @MainActor () -> [ShotID], visible: @escaping @MainActor () -> [Shot]
    ) -> Bool {
        if case .moveRow = key, columns == nil { return false }
        if key == .crop || key == .panels { return false }
        let previous = keyTask
        keyTask = Task {
            await previous?.value
            switch key {
            case .rate(let stars): await setRating(stars, for: targets())
            case .flag(let flag): await setFlag(flag, for: targets())
            case .move(let delta): await selectShot(offsetBy: delta, in: visible())
            case .moveRow(let rows):
                await selectShot(offsetBy: rows * (columns ?? 1), in: visible())
            case .undo: await undo()
            case .redo: await redo()
            case .undoBatch: await undoLastBatch()
            case .crop, .panels: break
            }
        }
        return true
    }
}

/// "Hoàn tác cả lượt · 12": there only after a batch action, on both tabs.
struct BatchUndoButtons: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 4) {
            if let record = model.lastBatchEdit {
                button("Hoàn tác cả lượt", record, "⌥⌘Z") { await model.undoLastBatch() }
            }
            if let record = model.nextBatchRedo {
                button("Làm lại cả lượt", record, nil) { await model.redoLastBatch() }
            }
        }
        .fixedSize()
    }

    private func button(
        _ title: String, _ record: BatchEditRecord, _ shortcut: String?,
        _ action: @escaping @MainActor () async -> Void
    ) -> some View {
        let help = "\(title): \(record.label) trên \(record.changes.count) ảnh"
        return RPSecondaryButton(
            title: "\(title) · \(record.changes.count)", horizontalPadding: 9, verticalPadding: 5,
            fontSize: 12, isEnabled: !model.isPastingSettings
        ) { Task { await action() } }
        .help(help + (shortcut.map { " (\($0))" } ?? ""))
    }
}
