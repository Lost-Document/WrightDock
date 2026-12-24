import AppKit
import Carbon.HIToolbox

// The hand in the film: reads steps from standard input, one a line, and does
// them with the real pointer and keys.
//   move x y [seconds]     click          down / up          hold / letgo (⌥)
//   drag x y [seconds]     key name       type text          wait seconds
//   say text  (a caption on the stage; nothing after it takes it away)
let source = CGEventSource(stateID: .hidSystemState)
var held: CGEventFlags = []
var pressed = false
func at() -> CGPoint { CGEvent(source: nil)!.location }
func post(_ e: CGEvent?) { e?.flags = held; e?.post(tap: .cghidEventTap) }
func mouse(_ t: CGEventType, _ p: CGPoint) {
    let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventClickState, value: 1)
    post(e)
}
func sleep(_ s: Double) { Thread.sleep(forTimeInterval: s) }
func go(_ to: CGPoint, _ seconds: Double) {
    let from = at(), n = max(1, Int(seconds * 120))
    for i in 1...n {
        let t = Double(i) / Double(n), e = t * t * t * (t * (t * 6 - 15) + 10) // slow, quick, slow
        mouse(pressed ? .leftMouseDragged : .mouseMoved, CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e))
        sleep(seconds / Double(n))
    }
}
func key(_ code: Int) {
    for down in [true, false] { post(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)); sleep(0.03) }
}
let keys = ["return": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab, "space": kVK_Space, "down": kVK_DownArrow, "up": kVK_UpArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "delete": kVK_Delete, "grave": kVK_ANSI_Grave, "s": kVK_ANSI_S, "p": kVK_ANSI_P]
func option(_ down: Bool) {
    held = down ? .maskAlternate : []
    let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Option), keyDown: down)
    e?.type = .flagsChanged
    post(e)
}
while let line = readLine() {
    let w = line.split(separator: " ").map(String.init)
    guard let what = w.first else { continue }
    let n = w.dropFirst().compactMap(Double.init)
    switch what {
    case "move", "drag": go(CGPoint(x: n[0], y: n[1]), n.count > 2 ? n[2] : 0.6)
    case "down": pressed = true; mouse(.leftMouseDown, at())
    case "up": mouse(.leftMouseUp, at()); pressed = false
    case "click": mouse(.leftMouseDown, at()); sleep(0.06); mouse(.leftMouseUp, at())
    case "rightclick":
        for t in [CGEventType.rightMouseDown, .rightMouseUp] { post(CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: at(), mouseButton: .right)); sleep(0.06) }
    case "hold": option(true)
    case "letgo": option(false)
    case "key": key(keys[w[1]] ?? 0)
    case "type":
        for c in line.dropFirst(5) {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array(String(c).utf16))
                post(e)
            }
            sleep(0.14)
        }
    case "say": DistributedNotificationCenter.default().postNotificationName(.init("wrightdock.stage.say"), object: String(line.dropFirst(4)), userInfo: nil, deliverImmediately: true)
    case "wait": sleep(n[0])
    default: FileHandle.standardError.write(Data("? \(line)\n".utf8))
    }
}
if held != [] { option(false) }
if pressed { mouse(.leftMouseUp, at()) }
