import AppKit

// frames save <file>      notes where every app's windows are
// frames restore <file>   puts back the ones that moved, and says which wouldn't go
// frames id <app> [menu]  the number of its window in front, or of its open menu, for a still
@_silgen_name("_AXUIElementGetWindow") func windowID(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
func windows() -> [CGWindowID: (AXUIElement, CGRect, String)] {
    var out: [CGWindowID: (AXUIElement, CGRect, String)] = [:]
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 1)
        var list: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXWindowsAttribute as CFString, &list)
        for w in list as? [AXUIElement] ?? [] {
            var id: CGWindowID = 0, p: CFTypeRef?, s: CFTypeRef?
            guard windowID(w, &id) == .success, AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
                  AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success else { continue }
            var r = CGRect.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &r.origin); AXValueGetValue(s as! AXValue, .cgSize, &r.size)
            out[id] = (w, r, app.localizedName ?? "")
        }
    }
    return out
}
if CommandLine.arguments[1] == "id" {
    let menu = CommandLine.arguments.count > 3
    for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]] where w["kCGWindowOwnerName"] as? String == CommandLine.arguments[2] {
        if (w["kCGWindowLayer"] as? Int == 101) == menu, menu || w["kCGWindowLayer"] as? Int == 0 { print(w["kCGWindowNumber"]!); exit(0) }
    }
    exit(1)
}
let file = URL(fileURLWithPath: CommandLine.arguments[2])
if CommandLine.arguments[1] == "save" {
    let lines = windows().map { "\($0.key) \($0.value.1.minX) \($0.value.1.minY) \($0.value.1.width) \($0.value.1.height)" }
    try! lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
} else {
    var was: [CGWindowID: CGRect] = [:]
    for l in try! String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
        let n = l.split(separator: " ").compactMap { Double($0) }
        if n.count == 5 { was[CGWindowID(n[0])] = CGRect(x: n[1], y: n[2], width: n[3], height: n[4]) }
    }
    for _ in 0..<3 { // Size and place limit each other, so it can take a second go.
        for (id, w) in windows() {
            guard let to = was[id], to != w.1 else { continue }
            var p = to.origin, s = to.size
            for (name, v) in [(kAXPositionAttribute, AXValueCreate(.cgPoint, &p)!), (kAXSizeAttribute, AXValueCreate(.cgSize, &s)!), (kAXPositionAttribute, AXValueCreate(.cgPoint, &p)!)] {
                AXUIElementSetAttributeValue(w.0, name as CFString, v)
            }
        }
        Thread.sleep(forTimeInterval: 0.4)
    }
    let now = windows()
    let off = was.filter { now[$0.key] != nil && now[$0.key]!.1 != $0.value }
    for (id, r) in off { print("Not where it was: \(now[id]!.2) \(now[id]!.1), was \(r)") }
    if off.isEmpty { print("Every window is where it was.") }
}
