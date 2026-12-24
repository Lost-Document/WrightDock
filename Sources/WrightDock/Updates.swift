import AppKit
import Sparkle

/// New versions, by Sparkle: it reads the feed on GitHub, checks the
/// signature, swaps the app and opens it again.
///
/// The dock is never in front, so a new version found by itself doesn't throw
/// a window at you: the menu bar icon changes and its menu offers it.
final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updates()

    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    /// A version that was found and not looked at yet.
    @Published private var found: String?
    /// One that's downloaded, and how to put it in place now.
    @Published private var ready: (version: String, install: () -> Void)?
    var onChange: (() -> Void)?

    var waiting: Bool { found != nil || ready != nil }
    var buttonTitle: String { ready != nil ? "Restart to Update" : (found != nil ? "Show Update…" : "Check for Updates…") }
    var menuTitle: String {
        if let ready { return "Restart to Update to \(ready.version)" }
        if let found { return "Update to \(found)…" }
        return "Check for Updates…"
    }

    var checks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyChecksForUpdates = newValue }
    }
    var installs: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { objectWillChange.send(); controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func start() {
        onChange?()
        controller.startUpdater()
    }

    /// The menu item and the button in Settings: installs what's ready, else looks.
    func act() {
        if let ready { ready.install(); return }
        controller.checkForUpdates(nil)
    }

    #if DEMO
    /// As the daily look does, now.
    func lookQuietly() { controller.updater.checkForUpdatesInBackground() }
    #endif

    private func changed() { DispatchQueue.main.async { self.onChange?() } }

    // MARK: Sparkle asks

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        found = update.displayVersionString
        changed()
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { found = nil; changed() }
    func standardUserDriverWillFinishUpdateSession() { found = nil; changed() }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        ready = (item.displayVersionString, install)
        changed()
        return true
    }
}
