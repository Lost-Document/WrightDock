import AppKit
import ApplicationServices
import DockCore

/// Reads what's running and which windows are on this desktop, off the main
/// thread, and hands the result over as one `SystemState`.
///
/// It reads when something happened (an app started, quit, came forward; a
/// window opened, closed, was minimized or renamed; you changed desktop), and
/// on a slow timer as a safety net. Requests made while a read is running are
/// folded into one more read after it.
final class Scanner {
    static let shared = Scanner()

    /// Called on the main thread with each new state.
    var onState: ((SystemState) -> Void)?
    /// Every window that exists anywhere (any desktop, minimized or not), as
    /// of the last read; nil when windows can't be read. Main thread.
    private(set) var existingWindows: Set<CGWindowID>?
    /// Called on the main thread when an app comes forward.
    var onActivate: ((NSRunningApplication) -> Void)?
    /// An app started or was unhidden.
    var onCameOut: ((NSRunningApplication) -> Void)?

    private let queue = DispatchQueue(label: "dev.osama.verticaldock.scan", qos: .userInitiated)
    private var scheduled = false
    private var reading = false
    private var again = false
    private var timer: Timer?
    private var lastBadges = Date.distantPast
    private var lastRead = Date.distantPast
    /// The least time between two reads. Some apps report a change many times
    /// a second (a terminal retitling its window as a command runs); the dock
    /// doesn't need to keep up with that.
    private let gap: TimeInterval = 0.35
    private var badges: [String: String] = [:]

    private init() {}

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
        ]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.request() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.onCameOut?(app) }
            }
        }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.onActivate?(app) }
            self?.request()
        }
        setInterval(3)
        request()
    }

    /// How often to read when nothing has been heard. Quicker while the dock
    /// is open, since that's when a stale row would be seen.
    func setInterval(_ seconds: TimeInterval) {
        guard timer?.timeInterval != seconds else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in self?.request() }
        timer?.tolerance = seconds / 5
    }

    /// Asks for a fresh read soon. Safe to call as often as you like, from the main thread.
    func request() {
        if reading { again = true; return }
        guard !scheduled else { return }
        scheduled = true
        // At once if it has been quiet, so a click's result shows without delay.
        let wait = max(0.04, gap - Date().timeIntervalSince(lastRead))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.read() }
    }

    private struct AppSeed {
        let pid: pid_t
        let path: String
        let name: String
        let hidden: Bool
    }

    private func read() {
        scheduled = false
        reading = true
        lastRead = Date()
        let me = ProcessInfo.processInfo.processIdentifier
        let seeds: [AppSeed] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != me, !app.isTerminated,
                  let url = app.bundleURL else { return nil }
            return AppSeed(pid: app.processIdentifier, path: Paths.canonical(url),
                           name: app.localizedName ?? AppRef(path: url.path).name, hidden: app.isHidden)
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let trusted = AX.trusted
        let wantBadges = trusted && Date().timeIntervalSince(lastBadges) > 4
        if wantBadges { lastBadges = Date() }

        queue.async { [self] in
            var apps = seeds.map { RunningApp(pid: $0.pid, path: $0.path, name: $0.name, hidden: $0.hidden) }
            var frontWindow: CGWindowID?
            var newBadges: [String: String]?
            var existing: Set<CGWindowID>?
            if trusted {
                let onSpace = Set(Spaces.windowsOnThisSpace().map(\.id))
                let everyWindow = Spaces.screenWindows(onScreenOnly: false)
                let withWindows = Set(everyWindow.map(\.pid))
                existing = Set(everyWindow.map(\.id))
                let here = Spaces.frontSpaces()
                let seen = Spaces.lastSeenSpace
                var found = [[(WindowInfo, AXUIElement)]](repeating: [], count: seeds.count)
                let lock = NSLock()
                // Each app answers on its own, so a slow one doesn't hold up the rest.
                DispatchQueue.concurrentPerform(iterations: seeds.count) { i in
                    guard withWindows.contains(seeds[i].pid) else { return }
                    let w = AX.windows(pid: seeds[i].pid, appName: seeds[i].name, onSpace: onSpace, here: here, seen: seen)
                    lock.lock(); found[i] = w; lock.unlock()
                }
                var elements: [CGWindowID: AXUIElement] = [:]
                for i in seeds.indices {
                    apps[i].windows = found[i].map(\.0)
                    for (info, element) in found[i] { elements[info.id] = element }
                }
                AX.remember(elements)
                if let front { frontWindow = AX.focusedWindow(pid: front) }
                if wantBadges { newBadges = AX.badges() }
                Watcher.shared.watch(seeds.map(\.pid))
            }
            // Two copies of one app running share a row: their windows are
            // listed together (each window knows its own process), and the row
            // is in front if either is.
            var merged: [RunningApp] = []
            var at: [String: Int] = [:]
            for app in apps {
                guard let i = at[app.path] else {
                    at[app.path] = merged.count
                    merged.append(app)
                    continue
                }
                merged[i].windows += app.windows
                merged[i].hidden = merged[i].hidden && app.hidden
                if app.pid == front { merged[i].pid = app.pid }
            }
            let result = merged
            DispatchQueue.main.async { [self] in
                if let newBadges { badges = newBadges }
                reading = false
                existingWindows = existing
                onState?(SystemState(apps: result, frontPid: front, frontWindow: frontWindow, badges: badges))
                if again { again = false; request() }
            }
        }
    }
}

/// Listens to each app for window changes, so the dock hears about a new,
/// closed or minimized window at once instead of at the next timer. Titles
/// aren't listened for (some apps change theirs constantly); the timer picks
/// them up, every second while the dock is open.
/// If an app can't be listened to, the timer still covers it.
final class Watcher {
    static let shared = Watcher()

    private var observers: [pid_t: AXObserver] = [:]
    private var attempts: [pid_t: Int] = [:]
    private let lock = NSLock()

    private static let notifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification, kAXUIElementDestroyedNotification,
    ]

    /// Starts listening to apps that are new, and lets go of ones that quit.
    /// Called from the scanner's queue.
    func watch(_ pids: [pid_t]) {
        lock.lock()
        defer { lock.unlock() }
        let alive = Set(pids)
        for (pid, observer) in observers where !alive.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = nil
            attempts[pid] = nil
        }
        for pid in pids where observers[pid] == nil && attempts[pid, default: 0] < 4 {
            attempts[pid, default: 0] += 1
            var made: AXObserver?
            let callback: AXObserverCallback = { _, _, _, _ in
                DispatchQueue.main.async { Scanner.shared.request() }
            }
            guard AXObserverCreate(pid, callback, &made) == .success, let observer = made else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var added = false
            for name in Self.notifications where AXObserverAddNotification(observer, app, name as CFString, nil) == .success {
                added = true
            }
            // An app that's still starting refuses; it's tried again on later reads.
            guard added else { continue }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = observer
        }
    }
}
