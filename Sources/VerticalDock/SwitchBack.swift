import CoreGraphics

/// Rule 19: which arrangement, if any, the switcher brings back.
enum SwitchBack {
    enum Pick: Equatable { case group(String, CGWindowID), layout(String, CGWindowID) }

    /// - windows: the chosen window, or the app's windows, the one in front
    ///   first (19b).
    /// - groups / layouts: each arrangement's id and where its windows go.
    /// - frames: where each window is now.
    static func choose(windows: [CGWindowID],
                       groups: [(id: String, frames: [CGWindowID: CGRect])],
                       layouts: [(id: String, frames: [CGWindowID: CGRect])],
                       frames: [CGWindowID: CGRect]) -> Pick? {
        for w in windows {
            let group = groups.first { $0.frames[w] != nil }
            let layout = layouts.first { $0.frames[w] != nil }
            // 19c: both, the one it's in place for right now; neither, the group.
            if let layout, let at = frames[w], let spot = layout.frames[w], Ownership.near(at, spot) {
                return .layout(layout.id, w)
            }
            if let group { return .group(group.id, w) }
            if let layout { return .layout(layout.id, w) }
        }
        return nil
    }
}
