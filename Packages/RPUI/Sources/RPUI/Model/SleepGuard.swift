import Foundation

#if os(iOS)
    import UIKit
#endif

/// Keeps the device from going to sleep while a batch runs. Injectable so tests
/// can check it is held and let go without touching the real power settings.
@MainActor
public protocol SleepPreventing: AnyObject {
    func begin(reason: String)
    func end()
}

/// The real one.
///
/// * macOS: a `ProcessInfo` activity, which stops idle sleep and App Nap. The
///   screen may still turn off, and closing the lid still sleeps the Mac.
/// * iOS: the idle timer, because a locked iPhone suspends the app and iOS
///   allows no GPU work in the background. Switching to another app still
///   pauses the batch.
@MainActor
public final class SystemSleepGuard: SleepPreventing {
    private var activity: (any NSObjectProtocol)?
    #if os(iOS)
        private var previousIdleTimerDisabled = false
    #endif

    public nonisolated init() {}

    public func begin(reason: String) {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        #if os(iOS)
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        #endif
    }

    public func end() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
        #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        #endif
    }
}
