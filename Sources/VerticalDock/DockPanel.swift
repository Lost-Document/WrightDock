import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// A borderless panel that can take typing without activating the app, so the
/// app you were using stays frontmost (like Spotlight).
final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The dock's content takes the first click even while the dock isn't the
/// key window, so pointing at a row and pressing once is enough. Without this
/// the first click only makes the dock key, and nothing happens.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Reports the mouse entering and leaving the panel, even when the app is inactive.
final class HoverView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Fully clear pixels let the pointer fall through to the window below.
        // A barely-there fill keeps the gap beside the card (and the collapsed
        // strip) part of the dock.
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // macOS sends no hover events during a drag from Finder, so the collapsed
    // strip also listens for drags to open itself. It doesn't take the drop:
    // once open, the dock's rows do.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onEnter?()
        return []
    }
}

/// The part of the desktop picture behind `strip`, drawn the way macOS draws
/// it (fill, fit, stretch, or centered, over its fill colour). The picture is
/// read once at screen size and only the strip's slice is kept.
final class WallpaperStrip: NSView {
    private var slice: NSImage?
    private var key = ""
    private var fill: NSColor = .black

    /// The wallpaper as set in System Settings, read from its own settings
    /// file: newer macOS tells apps the default picture's file even when the
    /// wallpaper is a colour. Nil for kinds it can't show (Aerials, dynamic
    /// ones); then the picture macOS reports is used.
    static func chosen() -> (color: NSColor?, url: URL?)? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: file),
              let index = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let all = index["AllSpacesAndDisplays"] as? [String: Any],
              let linked = (all["Linked"] ?? all["Desktop"]) as? [String: Any],
              let content = linked["Content"] as? [String: Any],
              let choice = (content["Choices"] as? [[String: Any]])?.first,
              let provider = choice["Provider"] as? String else { return nil }
        switch provider {
        case "com.apple.wallpaper.choice.color":
            guard let raw = choice["Configuration"] as? Data,
                  let config = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any]
            else { return nil }
            if let named = (config["systemColor"] as? [String: Any])?.keys.first {
                let colors: [String: NSColor] = ["black": .black, "white": .white]
                return colors[named].map { ($0, nil) }
            }
            if let c = config["customColor"] as? [String: Any] ?? config["color"] as? [String: Any],
               let r = c["red"] as? Double, let g = c["green"] as? Double, let b = c["blue"] as? Double {
                return (NSColor(srgbRed: r, green: g, blue: b, alpha: 1), nil)
            }
            return nil
        case "com.apple.wallpaper.choice.image":
            let first = (choice["Files"] as? [[String: Any]])?.first
            return (first?["relative"] as? String).flatMap(URL.init(string:)).map { (nil, $0) }
        default:
            return nil
        }
    }

    func show(screen: NSScreen, strip: NSRect) {
        let ws = NSWorkspace.shared
        let chosen = Self.chosen()
        let url = chosen.map { $0.url } ?? ws.desktopImageURL(for: screen)
        let options = ws.desktopImageOptions(for: screen) ?? [:]
        let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) }
            ?? .scaleProportionallyUpOrDown
        let clipping = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
        let newFill = chosen?.color ?? (options[.fillColor] as? NSColor) ?? .black
        let newKey = "\(url?.path ?? "")|\(scaling.rawValue)|\(clipping)|\(newFill)|\(screen.frame)|\(strip)|\(screen.backingScaleFactor)"
        guard newKey != key else { return }
        key = newKey
        fill = newFill
        slice = url.flatMap { Self.slice(of: $0, screen: screen, strip: strip, scaling: scaling, clipping: clipping, fill: newFill) }
        needsDisplay = true
    }

    private static func slice(of url: URL, screen: NSScreen, strip: NSRect, scaling: NSImageScaling,
                              clipping: Bool, fill: NSColor) -> NSImage? {
        let scale = screen.backingScaleFactor
        let s = screen.frame.size
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(s.width, s.height) * scale,
              ] as CFDictionary) else { return nil }
        // The full picture's size as shown on screen, in points.
        let natural = NSSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale)
        var size: NSSize
        switch scaling {
        case .scaleAxesIndependently: size = s
        case .scaleNone: size = natural
        default:
            let r = clipping ? max(s.width / natural.width, s.height / natural.height)
                             : min(s.width / natural.width, s.height / natural.height)
            size = NSSize(width: natural.width * r, height: natural.height * r)
        }
        let onScreen = NSRect(x: (s.width - size.width) / 2, y: (s.height - size.height) / 2,
                              width: size.width, height: size.height)
        let offset = NSPoint(x: strip.minX - screen.frame.minX, y: strip.minY - screen.frame.minY)
        let image = NSImage(size: strip.size)
        image.lockFocus()
        fill.setFill()
        NSRect(origin: .zero, size: strip.size).fill()
        NSImage(cgImage: picture, size: natural)
            .draw(in: onScreen.offsetBy(dx: -offset.x, dy: -offset.y), from: .zero, operation: .copy, fraction: 1)
        image.unlockFocus()
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
        slice?.draw(in: bounds)
    }
}

@MainActor
final class DockPanelController {
    static let width: CGFloat = DockView.edgeGap + DockView.cardWidth + DockView.outerTrailing
    static let peekWidth: CGFloat = 8
    /// The icon column's card, in icons mode: an icon with room either side.
    /// How much of the card shows when docked as icons. The card itself is
    /// laid out exactly as when open and only cut shorter: every icon sits
    /// 18pt in (folders don't indent), so 18pt after it centers the column.
    static var iconCardWidth: CGFloat { 18 + Preferences.shared.textSize.icon + 18 }
    static var iconWidth: CGFloat { DockView.edgeGap + iconCardWidth + DockView.outerTrailing }
    /// Width when collapsed: the icon column, or the thin edge strip.
    static var collapsedWidth: CGFloat { Preferences.shared.docked == .icons ? iconWidth : peekWidth }
    /// The screen strip kept free of windows, or 0 when the dock floats.
    static var reservedWidth: CGFloat {
        switch Preferences.shared.docked {
        case .off: 0
        case .full: width
        case .icons: iconWidth
        }
    }

    let store: DockStore
    let panel: DockPanel
    private var host: NSView!
    private var bag = Set<AnyCancellable>()
    private var collapseWork: DispatchWorkItem?
    private var mouseInside = false
    private var answers: AnswerPanel?
    private var menuOpen = false
    private var keyMonitor: Any?
    private var flagsMonitor: Any?

    init(store: DockStore) {
        self.store = store
        panel = DockPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true

        let hover = HoverView()
        let host = FirstClickHostingView(rootView: DockView().environmentObject(store))
        self.host = host
        host.autoresizingMask = [.width, .height]
        // The card is always full width, even while collapsed. Don't let its
        // size set the window's minimum, or the window couldn't collapse.
        host.sizingOptions = []
        host.wantsLayer = true
        hover.addSubview(host)
        panel.contentView = hover
        host.frame = hover.bounds

        hover.onEnter = { [weak self] in self?.mouseEntered() }
        hover.onExit = { [weak self] in self?.mouseExited() }
        store.requestKey = { [weak self] in self?.panel.makeKeyAndOrderFront(nil) }
        answers = AnswerPanel(store: store) { [weak self] in
            guard let self else { return .zero }
            // The card's visible edge, not the window's invisible margin.
            let f = self.panel.frame
            let visible = self.store.cardShown ? DockView.edgeGap + DockView.cardWidth
                : (Preferences.shared.docked == .icons ? DockView.edgeGap + Self.iconCardWidth : 0)
            return NSRect(x: f.minX, y: f.minY, width: visible, height: f.height)
        }
        // Rule 7c: a click or key in the dock lets its answer show at once.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
            if e.window === self?.panel || e.type == .keyDown { self?.store.noteInput() }
            return e
        }
        store.pointerIsInside = { [weak self] in self?.panel.frame.contains(NSEvent.mouseLocation) ?? false }

        store.$expanded.removeDuplicates().dropFirst()
            .sink { [weak self] e in
                guard let self else { return }
                self.layout(expanded: e, animated: !self.instantLayout)
                if !e { self.openedByKeyboard = false }
            }
            .store(in: &bag)
        // Settings and content changes. `receive(on:)` runs these after the new
        // value is stored (@Published publishes before it sets).
        let prefs = Preferences.shared
        prefs.$visibility.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] v in
                guard let self else { return }
                self.store.expanded = v == .full
                self.relayout(animated: true)
            }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: SystemDock.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateBackdrop() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateBackdrop() }
        }
        prefs.$docked.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateBackdrop()
                self.instantLayout = true
                self.store.expanded = self.store.mode == .full
                self.instantLayout = false
                self.relayout(animated: false)
            }
            .store(in: &bag)
        prefs.$textSize.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateBackdrop()
                self?.relayout(animated: false)
            }
            .store(in: &bag)
        prefs.$height.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: true) }
            .store(in: &bag)
        store.$contentHeight.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: false) }
            .store(in: &bag)
        store.$query.map(\.isEmpty).removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: false) }
            .store(in: &bag)

        let nc = NotificationCenter.default
        nc.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.layout(expanded: self.store.expanded, animated: false)
            }
            .store(in: &bag)
        nc.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in self?.panelResignedKey() }
            .store(in: &bag)
        nc.publisher(for: NSWindow.didBecomeKeyNotification, object: panel)
            .sink { [weak self] _ in self?.store.panelIsKey = true }
            .store(in: &bag)
        nc.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in self?.menuOpen = true }
            .store(in: &bag)
        nc.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in
                self?.menuOpen = false
                self?.scheduleCollapse()
            }
            .store(in: &bag)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.handleKey(e) ?? e
        }
        // Pressing ⌥ again while the dock has the keyboard brings the letters back.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            guard let self else { return e }
            if self.panel.isKeyWindow, e.modifierFlags.contains(.option) { self.beginHintMode() }
            return e
        }

        layout(expanded: store.expanded, animated: false)
        panel.orderFrontRegardless()
        startWatchingPointer()
    }

    // MARK: App switcher

    /// Pops the dock out for the switcher, without taking the keyboard: the
    /// switcher's keys are system shortcuts, and the app you switch to should
    /// get the keyboard straight back.
    func showForSwitcher() {
        cancelCollapse()
        // No slide for a keyboard switcher: open at full size right away.
        instantLayout = true
        if !store.expanded { withoutAnimation { store.expanded = true } }
        instantLayout = false
        layout(expanded: true, animated: false)
        panel.orderFrontRegardless()
        // Backup: one more update right away, in case drawing still waits
        // for one. No delay, so it can't hold the popup back.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.store.isSwitching else { return }
                self.store.objectWillChange.send()
            }
        }
    }

    /// Set while the switcher opens the dock, so the expand isn't animated.
    private var instantLayout = false
    /// Closes the switcher (`end` switches apps or cancels) and puts the dock
    /// back at its usual size in one step. The switcher list isn't as tall as
    /// the dock list, so a slide back would carry the collapsed dock's handle
    /// up or down with it.
    ///
    /// The dock stays open afterwards only if you moved the pointer onto it
    /// while switching (you mean to use it). A pointer that just happened to
    /// be where the dock popped up doesn't count.
    func closeSwitcher(pointerMovedIn: Bool, _ end: () -> Void) {
        instantLayout = true
        withoutAnimation {
            end() // Switching to an app can also collapse the dock.
            let keep = pointerMovedIn && panel.frame.contains(NSEvent.mouseLocation)
            if store.mode == .peek && !keep { store.expanded = false }
        }
        instantLayout = false
        layout(expanded: store.expanded, animated: false)
        mouseInside = store.expanded && panel.frame.contains(NSEvent.mouseLocation)
    }

    /// Changes made here skip the dock's slide and fade.
    private func withoutAnimation(_ change: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, change)
    }

    // MARK: Search hotkey

    func toggleSearch() {
        if panel.isKeyWindow && store.expanded {
            endSearch()
            return
        }
        cancelCollapse()
        store.scanInstalled()
        openedByKeyboard = true
        store.expanded = true
        panel.makeKeyAndOrderFront(nil)
        store.searchFocusRequest += 1
        // ⌥ is still down from ⌥Space: claim the letters right now, before the
        // next key can reach the app you were in.
        if NSEvent.modifierFlags.contains(.option) { beginHintMode() }
    }

    private func endSearch() {
        endHintMode()
        store.query = ""
        returnFocus()
        if store.mode == .peek && !mouseInside { store.expanded = false }
    }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        guard panel.isKeyWindow else { return e }

        // Backup for ⌥ + letter if a shortcut couldn't be claimed (another app
        // owns it): read the physical key, never the typed symbol, and never let
        // "Ω" or "ƒ" into the search field.
        let mods = e.modifierFlags.intersection([.option, .command, .control])
        if mods == .option, store.renamingID == nil, let ch = KeyboardLayout.letter(forKeyCode: e.keyCode) {
            hintPressed(ch)
            return nil
        }

        // 8b: ⌘Z puts back the last thing the dock did to your windows.
        if mods == .command, e.keyCode == 6, store.renamingID == nil, store.answer?.canUndo == true {
            store.undo()
            return nil
        }

        switch e.keyCode {
        case 53: // Escape
            if store.renamingID != nil {
                store.renamingID = nil
                return nil
            }
            endSearch()
            return nil
        case 125 where !store.query.isEmpty: // Down
            store.moveSelection(1)
            return nil
        case 126 where !store.query.isEmpty: // Up
            store.moveSelection(-1)
            return nil
        default:
            return e
        }
    }

    /// Hands the keyboard back to the app you were using.
    private func returnFocus() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        // Just picked something: that app is on its way to the front.
        if Date().timeIntervalSince(store.pickedAt) < 1.5 { return }
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            front.activate()
        }
    }

    // MARK: Letter keys

    private var hintHotKeys: [UInt32] = []
    private var hintPoll: Timer?

    /// While ⌥ is held: show letters and claim ⌥ + every letter and digit as
    /// shortcuts. Only for as long as ⌥ stays down, so ⌥ + letter goes back to
    /// typing symbols in other apps the moment you let go.
    private func beginHintMode() {
        guard hintHotKeys.isEmpty, store.renamingID == nil else { return }
        store.freezeHints() // what's drawn is exactly what the keys open
        store.showHints = true
        for (ch, code) in KeyboardLayout.latinKeyCodes() {
            if let id = HotKeys.shared.register(keyCode: code, modifiers: UInt32(optionKey), { [weak self] in
                self?.hintPressed(ch)
            }) {
                hintHotKeys.append(id)
            }
        }
        // ⌥ being released doesn't reach us when another app has the keyboard,
        // so check the real key state instead of waiting for an event.
        hintPoll = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if !NSEvent.modifierFlags.contains(.option) { self?.endHintMode() }
            }
        }
    }

    private func endHintMode() {
        hintHotKeys.forEach { HotKeys.shared.unregister($0) }
        hintHotKeys = []
        hintPoll?.invalidate()
        hintPoll = nil
        store.showHints = false
        store.unfreezeHints()
    }

    private func hintPressed(_ ch: Character) {
        _ = store.activateHint(ch)
        // An app opened and the dock closed: nothing left to pick.
        if !store.expanded { endHintMode() }
    }

    private func panelResignedKey() {
        store.panelIsKey = false
        endHintMode()
        if !store.query.isEmpty { store.query = "" }
        if !mouseInside { scheduleCollapse() }
    }

    // MARK: Hover expand and collapse
    //
    // Neither opening nor closing trusts macOS's "pointer entered/left"
    // events, which get lost when the window changes size under the pointer.
    // Every pointer movement anywhere is checked against the dock's frame (a
    // rectangle test, nothing more), and a slow timer catches anything that
    // still slips through. The tracking area stays as one more way in.

    private var pointerMonitors: [Any] = []
    /// Opened by ⌥Space rather than by the pointer.
    private var openedByKeyboard = false
    private var pointerCheck: Timer?
    /// When the pending collapse fires, so a sharper exit can bring it forward.
    private var collapseAt: Date?

    private func mouseEntered() {
        mouseInside = true
        cancelCollapse()
        if store.mode == .peek && !store.expanded { store.expanded = true }
    }

    private func mouseExited() {
        store.landWaiting()
        store.leftDock()
        pointerMoved()
    }

    private func startWatchingPointer() {
        guard pointerMonitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) { pointerMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return e
        }) { pointerMonitors.append(m) }
        pointerCheck = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
    }

    /// Where the pointer is now decides: on the dock, stay; just off it, close
    /// after a short grace period (a slip of the hand); well away, close now.
    private func pointerMoved() {
        guard store.mode == .peek, !store.isSwitching else { return }
        let p = NSEvent.mouseLocation
        let f = panel.frame
        guard store.expanded else {
            // Collapsed: touching the edge strip opens it. Not while a mouse
            // button is down (dragging a window across the edge), except for
            // a file drag, which the strip's drag handling takes care of.
            if f.contains(p), NSEvent.pressedMouseButtons == 0 { mouseEntered() }
            return
        }
        if f.contains(p) {
            mouseInside = true
            // Once the pointer has been on it, it's a hovered dock like any other.
            openedByKeyboard = false
            cancelCollapse()
            return
        }
        mouseInside = false
        // Opened with ⌥Space and the pointer never came over: it's yours to
        // type in until Esc, a pick, or a click elsewhere.
        if openedByKeyboard && panel.isKeyWindow { return }
        let wellAway = p.x > f.maxX + 40 || p.y > f.maxY + 40 || p.y < f.minY - 40
        scheduleCollapse(after: wellAway ? 0.05 : 0.22)
    }

    private func cancelCollapse() {
        collapseWork?.cancel()
        collapseWork = nil
        collapseAt = nil
    }

    private func scheduleCollapse(after delay: TimeInterval = 0.22) {
        guard store.mode == .peek, store.expanded else { return }
        let due = Date().addingTimeInterval(delay)
        // Already due sooner: leave it.
        if let at = collapseAt, at <= due, collapseWork != nil { return }
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.collapseWork = nil
                self?.collapseAt = nil
                self?.collapseIfIdle()
            }
        }
        collapseWork = work
        collapseAt = due
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func collapseIfIdle() {
        // Ask where the pointer really is: hover events don't arrive during drags.
        mouseInside = panel.frame.contains(NSEvent.mouseLocation)
        if mouseInside || menuOpen || store.isSwitching { return }
        // A drag in progress (mouse still down): check again shortly.
        if NSEvent.pressedMouseButtons != 0 {
            scheduleCollapse()
            return
        }
        store.cancelDrag()
        // Stay open while you're typing a search or a folder name.
        if store.renamingID != nil || (panel.isKeyWindow && !store.query.isEmpty) { return }
        returnFocus()
        store.query = ""
        store.expanded = false
    }

    private func relayout(animated: Bool) {
        layout(expanded: store.expanded, animated: animated)
    }

    private func layout(expanded: Bool, animated: Bool) {
        guard let screen = NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        let w = (expanded || store.mode == .full) ? Self.width : Self.collapsedWidth
        // Icons mode: the icon column is always on screen, so the window
        // never fades; the card is uncovered and covered by `reveal` instead.
        let icons = Preferences.shared.docked == .icons

        // Fit: as tall as the rows, centered. The collapsed strip gets the same
        // height, so the dock always opens under the pointer that opened it.
        var y = v.minY
        var h = v.height
        var fits: Bool
        if Preferences.shared.height == .fit {
            let margin: CGFloat = 8
            let room = v.height - margin * 2
            var want = store.fitHeight
            if !store.query.isEmpty { want = max(want, 320) } // room for search results
            fits = store.fitHeight <= room
            h = min(max(want.rounded(.up), 120), room)
            y = v.minY + ((v.height - h) / 2).rounded()
        } else {
            // Full height: the card sits 6pt in from the top and bottom.
            fits = store.fitHeight <= v.height - 12
        }
        if store.contentFits != fits { store.contentFits = fits }

        // x from the full frame: a hidden left-edge system Dock insets visibleFrame by
        // a few points, and the hover strip must still touch the screen edge.
        let f = NSRect(x: screen.frame.minX, y: y, width: w, height: h)
        shrinkWork?.cancel()
        shrinkWork = nil
        let showCard = expanded || store.mode == .full

        // Opening: full size at once, card drawn, and the whole window fades in
        // (macOS animates a window's fade itself, so nothing can stall it).
        if showCard {
            let opening = !store.cardShown
            if !store.cardShown { store.cardShown = true }
            if f != panel.frame {
                panel.setFrame(f, display: true)
                panel.invalidateShadow()
            }
            reveal(to: Self.width, duration: animated ? Self.openDuration : 0, timing: Self.openCurve)
            if icons {
                panel.alphaValue = 1
            } else if opening && animated {
                panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Self.openDuration
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                }
            } else {
                // Also undoes a fade-out still running (back before it closed).
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = animated ? 0.08 : 0
                    panel.animator().alphaValue = 1
                }
            }
            if opening { redrawSoon() }
            return
        }

        // Closing: fade the card out with the window, then narrow the window
        // and bring the edge handle back.
        // `fromDelay`: run after the fade, when the dock may have been opened
        // again meanwhile. Run straight away, it mustn't read `store.expanded`:
        // this is called while that value is still changing (Combine reports
        // it before it's stored), so it would still say open.
        let finish = { [weak self] (fromDelay: Bool) in
            guard let self else { return }
            if fromDelay && self.store.expanded { return }
            self.store.cardShown = false
            if f != self.panel.frame {
                self.panel.setFrame(f, display: true)
                self.panel.invalidateShadow()
            }
            self.panel.alphaValue = 1
            self.reveal(to: self.coveredWidth, duration: 0, timing: nil)
            self.redrawSoon()
        }
        guard animated, store.cardShown else {
            panel.animator().alphaValue = 1
            finish(false)
            return
        }
        let work = DispatchWorkItem { MainActor.assumeIsolated { finish(true) } }
        shrinkWork = work
        reveal(to: coveredWidth, duration: Self.closeDuration, timing: Self.closeCurve)
        if !icons {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Self.closeDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration, execute: work)
    }

    /// SwiftUI in a background panel may not draw a change until something
    /// else makes it (a click): draw now and again on the next two turns.
    private func redrawSoon() {
        host.needsDisplay = true
        for delay in [0.0, 0.016, 0.05] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.host.needsLayout = true
                    self.host.layoutSubtreeIfNeeded()
                    self.host.display()
                }
            }
        }
    }

    private var shrinkWork: DispatchWorkItem?

    /// The wallpaper changes with the Space, and when you pick another one;
    /// macOS doesn't announce the latter, so it's also checked now and then.
    private func watchWallpaper() {
        if wallpaperWatch.isEmpty {
            wallpaperWatch.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshWallpaper() }
            })
        }
        if wallpaperTimer == nil {
            wallpaperTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshWallpaper() }
            }
        }
    }

    private func refreshWallpaper() {
        guard backdrop.isVisible, let screen = NSScreen.screens.first else { return }
        wallpaper.show(screen: screen, strip: backdrop.frame)
    }

    // MARK: Over the macOS Dock

    /// While the macOS Dock holds the space (see `SystemDock.Style`), it sits
    /// under Vertical Dock: this strip covers it, from the bottom of the screen
    /// to the menu bar, by drawing that part of your wallpaper. The strip is
    /// kept free of windows, so wallpaper is all that would show there anyway:
    /// the dock looks as it does floating over the desktop. The Dock's own
    /// window is on a higher level than ordinary floating ones, so the strip
    /// and Vertical Dock both go just above it.
    private lazy var backdrop: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = true
        p.backgroundColor = .black
        p.hasShadow = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = wallpaper
        return p
    }()
    private let wallpaper = WallpaperStrip()
    private var wallpaperWatch: [NSObjectProtocol] = []
    private var wallpaperTimer: Timer?

    func updateBackdrop() {
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        guard SystemDock.shared.isPlaceholder, let screen = NSScreen.screens.first else {
            panel.level = .floating
            if backdrop.isVisible { backdrop.orderOut(nil) }
            wallpaperTimer?.invalidate()
            wallpaperTimer = nil
            return
        }
        let width = Self.iconWidth
        let top = screen.visibleFrame.maxY
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: width, height: top - screen.frame.minY)
        backdrop.setFrame(frame, display: false)
        wallpaper.show(screen: screen, strip: frame)
        watchWallpaper()
        backdrop.level = NSWindow.Level(rawValue: dockLevel + 1)
        panel.level = NSWindow.Level(rawValue: dockLevel + 2)
        if !backdrop.isVisible { backdrop.orderFrontRegardless() }
    }

    // MARK: Reveal

    static let openDuration: TimeInterval = 0.22
    static let closeDuration: TimeInterval = 0.17
    /// Quick start, long soft landing.
    static let openCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
    static let closeCurve = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.9, 0.6)

    /// Covers the card from the right. Core Animation runs it outside the app,
    /// so it can't stall the way SwiftUI animations do in this background
    /// panel. Its right corners match the card's, so at any width it looks
    /// like the card itself.
    private lazy var revealMask: CALayer = {
        let l = CALayer()
        l.backgroundColor = NSColor.black.cgColor
        l.cornerRadius = DockView.cornerRadius
        l.cornerCurve = .continuous
        l.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        l.anchorPoint = .zero
        return l
    }()

    /// How much of the card shows when closed: the icon column in icons mode;
    /// otherwise the card slides about half away as the window fades.
    private var coveredWidth: CGFloat {
        Preferences.shared.docked == .icons
            ? DockView.edgeGap + Self.iconCardWidth
            : DockView.edgeGap + DockView.cardWidth * 0.55
    }

    private func reveal(to width: CGFloat, duration: TimeInterval, timing: CAMediaTimingFunction?) {
        guard let layer = host.layer else { return }
        if store.mode == .full {
            layer.mask = nil
            return
        }
        if layer.mask !== revealMask { layer.mask = revealMask }
        let inset: CGFloat = Preferences.shared.height == .full ? 6 : 0
        let height = max(host.bounds.height - inset * 2, 0)
        let from = (revealMask.presentation() ?? revealMask).bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        revealMask.removeAnimation(forKey: "reveal")
        revealMask.position = CGPoint(x: 0, y: inset)
        revealMask.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        CATransaction.commit()
        guard duration > 0, abs(from - width) > 0.5 else {
            panel.hasShadow = true
            panel.invalidateShadow()
            return
        }
        // The window's shadow can't follow the cover, so it waits for the end.
        panel.hasShadow = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.revealMask.animation(forKey: "reveal") == nil else { return }
                self.panel.hasShadow = true
                self.panel.invalidateShadow()
            }
        }
        let a = CABasicAnimation(keyPath: "bounds.size.width")
        a.fromValue = from
        a.toValue = width
        a.duration = duration
        a.timingFunction = timing
        a.isRemovedOnCompletion = true
        revealMask.add(a, forKey: "reveal")
        CATransaction.commit()
    }
}
