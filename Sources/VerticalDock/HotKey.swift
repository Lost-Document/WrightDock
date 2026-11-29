import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts through Carbon's hot key API. Needs no Accessibility
/// or Input Monitoring permission, and a registered shortcut reaches us before
/// any app sees the key, so it can't type "Ω" or "ƒ" somewhere else.
@MainActor
final class HotKeys {
    static let shared = HotKeys()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard status == noErr else { return status }
            let id = hotKeyID.id
            // Do the work on the next pass of the main queue, not inside this
            // callback. macOS calls it in a special event mode in which SwiftUI
            // holds back drawing until some later event, which is why the
            // switcher used to appear only on the second Tab.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeys.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Returns an id for `unregister`, or nil if the shortcut is taken
    /// (for example by another app).
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, _ handler: @escaping () -> Void) -> UInt32? {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode, modifiers, EventHotKeyID(signature: OSType(0x5644_4B31), id: id), // "VDK1"
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    private func fire(_ id: UInt32) { handlers[id]?() }
}

/// Which physical key types which Latin letter or digit, on the current
/// keyboard layout (or the Latin layout used for shortcuts, when a non-Latin
/// one like Arabic is active). Read without the ⌥ key, so ⌥Z still means Z.
enum KeyboardLayout {
    static func latinKeyCodes() -> [Character: UInt32] {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return usFallback
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var map: [Character: UInt32] = [:]
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            for code in 0..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars
                )
                guard status == noErr, length == 1,
                      let ch = String(utf16CodeUnits: chars, count: 1).lowercased().first,
                      ch.isASCII, ch.isLetter || ch.isNumber,
                      map[ch] == nil // the main row wins over the number pad
                else { continue }
                map[ch] = UInt32(code)
            }
        }
        return map.isEmpty ? usFallback : map
    }

    static func letter(forKeyCode code: UInt16) -> Character? {
        latinKeyCodes().first { $0.value == UInt32(code) }?.key
    }

    private static let usFallback: [Character: UInt32] = {
        let codes: [(Character, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
            ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
        ]
        return Dictionary(uniqueKeysWithValues: codes.map { ($0.0, UInt32($0.1)) })
    }()
}
