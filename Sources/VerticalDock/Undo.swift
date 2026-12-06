import AppKit
import ApplicationServices

/// Rule 8: what the dock just did, said on a line at the bottom, and how to
/// put it back.
struct Answer: Equatable {
    let id: Int
    let text: String
    /// The button's label: "Undo", or an offer's own ("Bring back").
    var action: String? = nil
    /// An offer stays until it's used or dismissed (16b).
    var stays = false

    var canUndo: Bool { action == "Undo" }
}

/// A window as it was before the dock moved it.
struct WindowBefore {
    let pid: pid_t
    let id: CGWindowID
    let element: AXUIElement
    let frame: CGRect?
    let minimized: Bool

    /// Reads it now. Blocks: off the main thread.
    static func read(pid: pid_t, id: CGWindowID, element: AXUIElement? = nil) -> WindowBefore? {
        guard let w = element ?? Windows.element(pid: pid, windowID: id) else { return nil }
        return WindowBefore(pid: pid, id: id, element: w, frame: Windows.frame(of: w),
                            minimized: Windows.isMinimized(w))
    }
}

/// Windows as they were before one action, filled in as it goes (a layout
/// finds its windows over several looks). Safe to fill from any thread.
final class UndoBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [WindowBefore] = []
    /// The app in front before.
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier

    func add(_ b: WindowBefore?) {
        guard let b else { return }
        lock.lock(); defer { lock.unlock() }
        if !list.contains(where: { $0.id == b.id }) { list.append(b) }
    }

    func has(_ id: CGWindowID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return list.contains { $0.id == id }
    }

    var windows: [WindowBefore] {
        lock.lock(); defer { lock.unlock() }
        return list
    }

    /// Puts every window back as it was: out or minimized, and where it was,
    /// then the app that was in front back in front.
    func restore() {
        let all = windows
        let front = self.front
        DispatchQueue.global(qos: .userInteractive).async {
            let up = all.filter { !$0.minimized }
            let out = up.filter { Windows.isMinimized($0.element) }
            out.forEach { Windows.setMinimized($0.element, false) }
            if !out.isEmpty { Thread.sleep(forTimeInterval: 0.45) }
            Windows.place(up.compactMap { b in b.frame.map { (pid: b.pid, window: b.element, frame: $0) } })
            // The app that was in front, first: bringing an app forward can
            // take its windows out of the Dock, so minimizing comes after.
            let frontWasAway = all.contains { $0.pid == front } && !up.contains { $0.pid == front }
            if let front, !frontWasAway {
                DispatchQueue.main.sync { Windows.bringForward(pid: front) }
                Thread.sleep(forTimeInterval: 0.3)
            }
            for b in all where b.minimized { Windows.setMinimized(b.element, true) }
        }
    }
}
