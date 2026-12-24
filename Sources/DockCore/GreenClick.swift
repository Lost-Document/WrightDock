/// A click on a window's green button: what comes of it?
public enum GreenClick {
    public enum Verdict: Equatable, Sendable {
        /// macOS does what it always does.
        case leave
        /// The window takes the whole usable screen, or goes back from there. No new desktop.
        case fill
        /// Real full screen, on a desktop of its own.
        case fullScreen
    }

    /// `keeps`: you've said this app's green button stays macOS's own.
    /// `isFullScreen`: the window already is, so the button is its way out.
    public static func verdict(setting: Bool, keeps: Bool, option: Bool, isFullScreen: Bool) -> Verdict {
        guard setting, !keeps, !isFullScreen else { return .leave }
        // ⌥ swaps the two, as it does without the dock.
        return option ? .fullScreen : .fill
    }
}
