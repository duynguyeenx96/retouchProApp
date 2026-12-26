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
    /// ⌘A every photo on screen, ⌘D back to the open one.
    case selectAll, selectOne
    /// ⌘U, "Tự động".
    case auto
    /// R, the crop tool on and off. Only the edit tab has it.
    case crop
    /// M, "Mask" on and off. Only the edit tab has it.
    case masks
    /// E, "Xoá vật thể" on and off. Only the edit tab has it.
    case erase
    /// Q, "Tẩy vết" on and off, and ⌫ for its picked stroke. Only the edit tab
    /// has them.
    case retouch, delete
    /// Tab, the side panels away and back. Only the edit tab has it.
    case panels
    /// \, held down: the original while it is down. Only the edit tab has it.
    case original(isHeld: Bool)

    #if os(macOS)
        /// `characters` ignores modifiers, as `charactersIgnoringModifiers` gives it.
        init?(characters: String, modifiers: NSEvent.ModifierFlags) {
            let held = modifiers.intersection([.command, .option, .control, .shift])
            let key = characters.lowercased()
            switch (key, held) {
            case ("z", .command): self = .undo
            case ("z", [.command, .shift]): self = .redo
            case ("z", [.command, .option]): self = .undoBatch
            case ("a", .command): self = .selectAll
            case ("d", .command): self = .selectOne
            case ("u", .command): self = .auto
            default:
                guard held.isEmpty, let scalar = key.unicodeScalars.first else { return nil }
                switch Int(scalar.value) {
                case NSLeftArrowFunctionKey: self = .move(-1)
                case NSRightArrowFunctionKey: self = .move(1)
                case NSUpArrowFunctionKey: self = .moveRow(-1)
                case NSDownArrowFunctionKey: self = .moveRow(1)
                case NSDeleteCharacter, NSBackspaceCharacter, NSDeleteFunctionKey: self = .delete
                default:
                    if let stars = Int(key), 0...5 ~= stars {
                        self = .rate(stars)
                    } else if let flag = ["p": ShotFlag.pick, "x": .reject, "u": .unflagged][key] {
                        self = .flag(flag)
                    } else if key == "r" {
                        self = .crop
                    } else if key == "m" {
                        self = .masks
                    } else if key == "e" {
                        self = .erase
                    } else if key == "q" {
                        self = .retouch
                    } else if key == "\\" {
                        self = .original(isHeld: true)
                    } else if key == "\t" {
                        self = .panels
                    } else {
                        return nil
                    }
                }
            }
        }
    #endif

    static let summary = "0–5 chấm sao, P pick, X loại, U bỏ cờ, phím mũi tên để chuyển ảnh, ⌘A chọn hết, ⌘D bỏ chọn, ⌘U tự động"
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
    struct EditorKeyMonitor: NSViewRepresentable {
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
            private var resignObserver: (any NSObjectProtocol)?
            private var isHoldingOriginal = false

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
                resignObserver = nil
                releaseOriginal()
                guard let window else { return }
                // ⌘Tab with the key down: its release goes to the other app.
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.releaseOriginal() } }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                    let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                    return handled ? nil : event
                }
            }

            private func releaseOriginal() {
                guard isHoldingOriginal else { return }
                isHoldingOriginal = false
                _ = perform(.original(isHeld: false))
            }

            func handle(_ event: NSEvent) -> Bool {
                if event.type == .keyUp {
                    guard isHoldingOriginal, event.charactersIgnoringModifiers == "\\" else {
                        return false
                    }
                    releaseOriginal()
                    return true
                }
                guard isEnabled, let window, event.window === window,
                    window.attachedSheet == nil, !(window.firstResponder is NSText),
                    let key = EditorKey(
                        characters: event.charactersIgnoringModifiers ?? "",
                        modifiers: event.modifierFlags)
                else { return false }
                if key == .original(isHeld: true) {
                    // The key repeats while it is down.
                    if !isHoldingOriginal { isHoldingOriginal = perform(key) }
                    return isHoldingOriginal
                }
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
        switch key {
        case .crop, .masks, .erase, .retouch, .delete, .panels, .original: return false
        case .auto:
            // Not in the queue of keys: a long run would hold the arrows up.
            Task { await autoAdjust() }
            return true
        default: break
        }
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
            case .selectAll: await selectAllShots(visible: visible())
            case .selectOne: await collapseSelection()
            case .crop, .masks, .erase, .retouch, .delete, .panels, .original, .auto: break
            }
        }
        return true
    }
}

/// "Tự động" with its magic wand (docs/ADR-0051); while it runs, how far it is and
/// a way to stop.
struct AutoButton: View {
    let model: EditorModel
    var hasWords = true

    var body: some View {
        if let progress = model.autoProgress {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                if progress.total > 1 {
                    Text("\(progress.done)/\(progress.total)")
                        .font(RPTheme.mono(11)).foregroundStyle(RPTheme.textSecondary)
                    RPSecondaryButton(
                        title: "Dừng", horizontalPadding: 9, verticalPadding: 5, fontSize: 12,
                        isEnabled: !progress.isStopping
                    ) { model.stopAuto() }
                } else if hasWords {
                    Text("Đang chỉnh").font(RPTheme.text(12)).foregroundStyle(RPTheme.textSecondary)
                }
            }
            .fixedSize()
        } else {
            let count = model.autoTargetIDs.count
            let isEnabled = count > 0 && !model.isPastingSettings
            Button {
                Task { await model.autoAdjust() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wand.and.rays").font(.system(size: 14))
                    if hasWords || count > 1 {
                        Text(!hasWords ? "\(count)" : count > 1 ? "Tự động · \(count)" : "Tự động")
                            .font(RPTheme.text(12)).fixedSize()
                    }
                }
                .foregroundStyle(RPTheme.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RPTheme.fillNeutral, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.4)
            .help(
                "Đo từng ảnh rồi tự chỉnh cân bằng trắng, độ sáng, ống kính, mụn và da. "
                    + "Không đụng tới khuôn mặt và preset. Phím ⌘U")
            .accessibilityLabel(count > 1 ? "Tự động chỉnh \(count) ảnh" : "Tự động chỉnh ảnh")
        }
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
