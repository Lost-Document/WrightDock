/// An app's last window was closed with its red button: does the app quit?
public enum LastWindow {
    /// What you've said about one app; nil follows the setting.
    public enum Rule: String, Sendable { case quit, keep }

    public struct Facts: Equatable, Sendable {
        /// Windows it still has: here, minimized, or on another desktop.
        public var windowsLeft: Int
        public var isFinder: Bool
        /// It has an icon in the menu bar, so it works without a window.
        public var inMenuBar: Bool
        /// It's playing or recording.
        public var usingAudio: Bool

        public init(windowsLeft: Int = 0, isFinder: Bool = false, inMenuBar: Bool = false, usingAudio: Bool = false) {
            self.windowsLeft = windowsLeft
            self.isFinder = isFinder
            self.inMenuBar = inMenuBar
            self.usingAudio = usingAudio
        }
    }

    public enum Verdict: Equatable, Sendable {
        case quit
        /// `because` is worth telling you; nil when it's what you'd expect.
        case keep(because: String?)
    }

    public static func verdict(_ facts: Facts, setting: Bool, rule: Rule?) -> Verdict {
        if facts.windowsLeft > 0 || facts.isFinder { return .keep(because: nil) }
        switch rule {
        case .quit: return .quit
        case .keep: return .keep(because: nil)
        case nil: break
        }
        guard setting else { return .keep(because: nil) }
        if facts.usingAudio { return .keep(because: "it's using sound") }
        if facts.inMenuBar { return .keep(because: nil) }
        return .quit
    }
}
