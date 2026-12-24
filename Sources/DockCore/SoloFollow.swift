/// Solo for an app that came forward without the dock being asked: Spotlight,
/// a launcher, ⌘Tab, a link, `open`. Does it count as a pick?
public enum SoloFollow {
    /// - known: the app as the dock last read it, nil if it wasn't running then.
    /// - cameOut: it was started or unhidden a moment ago.
    /// - dockActing: the dock is bringing things out itself, and its own rules apply.
    /// - inSplitOut: it's part of the split that's on screen.
    public static func counts(solo: Bool, follows: Bool, dockActing: Bool, desktopCleared: Bool,
                              inSplitOut: Bool, known: RunningApp?, cameOut: Bool) -> Bool {
        guard solo, follows, !dockActing, !desktopCleared, !inSplitOut else { return false }
        guard let known, !cameOut else { return true }
        // Already out: going from one window on screen to another is not a pick.
        return known.hidden || known.windows.allSatisfy(\.minimized)
    }

    /// It has really come out: in front, with a window to look at. Until
    /// then nothing is hidden, so a click on the desktop (Finder, no window)
    /// or an app that opens nothing never clears the screen.
    public static func arrived(_ pid: Int32, in state: SystemState) -> Bool {
        guard state.frontPid == pid, let app = state.apps.first(where: { $0.pid == pid }), !app.hidden else { return false }
        return app.windows.contains { !$0.minimized }
    }
}
