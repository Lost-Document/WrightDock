import AppKit
import DockCore

final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The dock's background: a solid sidebar with a hairline on its inner side.
/// Solid, so the macOS Dock holding the strip's space underneath never shows.
final class RootView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The dock is on the screen's right edge, so the hairline is on its left.
    var onRight = false { didSet { if onRight != oldValue { needsDisplay = true } } }

    /// See-through: the desktop shows faintly through, like a Finder sidebar.
    var translucent = false {
        didSet {
            guard translucent != oldValue else { return }
            if translucent, effect.superview == nil {
                effect.material = .sidebar
                effect.blendingMode = .behindWindow
                effect.state = .active
                effect.frame = bounds
                effect.autoresizingMask = [.width, .height]
                addSubview(effect, positioned: .below, relativeTo: nil)
            }
            effect.isHidden = !translucent
            needsDisplay = true
        }
    }
    private let effect = NSVisualEffectView()

    override func draw(_ dirtyRect: NSRect) {
        if !translucent {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
        NSColor.separatorColor.setFill()
        NSRect(x: onRight ? 0 : bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// The search field's row: a magnifying glass in the icon column, the field after it.
final class SearchBar: NSView {
    let field = NSTextField()
    var onClick: (() -> Void)?
    var metrics = Settings.shared.metrics { didSet { layoutField(); needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Search  ⌥Space"
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        addSubview(field)
        layoutField()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    private func layoutField() {
        field.font = .systemFont(ofSize: metrics.font)
        let h = ceil(metrics.font * 1.4)
        field.frame = NSRect(x: metrics.textX - 2, y: (bounds.height - h) / 2 - 1, width: metrics.fullWidth - metrics.textX - 10, height: h)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutField() }

    override func draw(_ dirtyRect: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: metrics.icon * 0.6, weight: .medium)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        if let image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?.withSymbolConfiguration(config) {
            let s = image.size
            image.draw(in: NSRect(x: metrics.pad + metrics.icon / 2 - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
        }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSRect(x: metrics.pad, y: 0, width: metrics.fullWidth - metrics.pad * 2, height: 1).fill()
    }
}

/// Owns the dock's window: where it sits, when it opens and closes, the
/// search field and the keyboard.
///
/// "Open" is one flag, `expanded`. Whether the pointer is on the dock is never
/// taken from enter/exit events (they get lost when a window changes size
/// under the pointer): it's a rectangle test against the pointer's position,
/// made whenever the pointer moves and when a short timer comes due.
final class DockController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = DockController()

    private let panel: DockPanel
    private let root = RootView()
    private let search = SearchBar()
    private let scroll = NSScrollView()
    private let list = DockListView()
    /// A short message, in its own small window beside the dock's foot, so it
    /// shows whether the dock is open or only the strip, and never covers a row.
    private let noticePanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let notice = NSTextField(labelWithString: "")

    /// The name of the icon under the pointer, beside the strip.
    private let tagPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let tag = NSTextField(labelWithString: "")

    private let store = Store.shared
    private let settings = Settings.shared

    private(set) var expanded = false
    /// Opened with ⌥Space: stays open until Escape, a pick, or the pointer has come and gone.
    private var openedByKeyboard = false
    private var pointerVisited = false
    private var menuOpen = false
    /// The switcher is up: the dock stays open whatever the pointer does.
    private var switching = false
    /// The Space in front is a full-screen app's. There the dock behaves as
    /// Hidden whatever the setting: nothing on screen until it's asked for.
    private var inFullScreen = false
    private var alwaysOpen: Bool { settings.mode == .open && !inFullScreen }
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var noticeWork: DispatchWorkItem?
    private var monitors: [Any] = []
    /// While open, the pointer is also looked at a few times a second, so a
    /// missed mouse event can never leave the dock stuck open.
    private var watch: Timer?

    private override init() {
        panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        // Above the macOS Dock, which may be holding the strip's space underneath.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        // Shown beside full-screen apps too, but only when asked for there (see `inFullScreen`).
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        panel.delegate = self
        panel.contentView = root

        search.autoresizingMask = [.minYMargin]
        search.onClick = { [weak self] in self?.beginSearch() }
        search.field.delegate = self
        root.addSubview(search)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.autoresizingMask = [.height]
        scroll.documentView = list
        list.controller = self
        root.addSubview(scroll)

        for (panel, label) in [(noticePanel, notice), (tagPanel, tag)] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingTail
            panel.level = self.panel.level
            panel.collectionBehavior = self.panel.collectionBehavior
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
            let bubble = NSVisualEffectView()
            bubble.material = .hudWindow
            bubble.state = .active
            bubble.wantsLayer = true
            bubble.layer?.cornerRadius = 9
            bubble.addSubview(label)
            panel.contentView = bubble
        }
    }

    func start() {
        store.onChange = { [weak self] in self?.reload() }
        store.onNotice = { [weak self] in self?.say($0) }
        StripShield.shared.onMove = { [weak self] in self?.pointerMoved() }

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in self?.pointerMoved() } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
            self?.pointerMoved()
            return event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.key(event)
        } as Any)

        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.menuOpen = true
            self?.coverStrip()
            self?.showTag()
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.menuOpen = false
            self?.coverStrip()
            self?.pointerMoved()
        }
        for name in [NSApplication.didChangeScreenParametersNotification, Settings.changed, SystemDock.changed] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.settingsChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let now = Spaces.currentIsFullScreen()
            guard now != self.inFullScreen else { return }
            self.inFullScreen = now
            self.settingsChanged()
        }
        inFullScreen = Spaces.currentIsFullScreen()
        settingsChanged()
    }

    private func settingsChanged() {
        if alwaysOpen { expanded = true; Scanner.shared.setInterval(1) } else if !isPointerInside, !panel.isKeyWindow, !switching { expanded = false }
        root.onRight = onRight
        if root.translucent != settings.translucent {
            root.translucent = settings.translucent
            panel.isOpaque = !settings.translucent
            panel.backgroundColor = settings.translucent ? .clear : .windowBackgroundColor
        }
        store.recompose()
        layout(animated: false)
        reload()
        coverStrip()
    }

    /// Over the strip, the macOS Dock underneath isn't to notice the pointer.
    /// A menu of ours can reach over it and needs the moves itself.
    func coverStrip() {
        guard SystemDock.shared.holdsSpace, !menuOpen, let strip = closedFrame, let top = screen?.frame.maxY else {
            StripShield.shared.cover(nil)
            return
        }
        StripShield.shared.cover(CGRect(x: strip.minX, y: top - strip.maxY, width: strip.width, height: strip.height))
    }

    /// The strip alone doesn't say what an icon is: pointing at one does.
    private func showTag() {
        let p = pretendPointer ?? NSEvent.mouseLocation
        guard !expanded, !settings.openOnHover, !menuOpen, !list.isDragging, NSEvent.pressedMouseButtons == 0, let strip = closedFrame, strip.contains(p),
              let (row, y) = list.row(atScreen: p), let name = store.fullName(of: row) else {
            tag.stringValue = ""
            tagPanel.orderOut(nil)
            return
        }
        guard name != tag.stringValue || abs(tagPanel.frame.midY - y) > 1 || !tagPanel.isVisible else { return }
        tag.stringValue = name
        tag.sizeToFit()
        let w = min(tag.frame.width, 360), h = tag.frame.height
        tag.frame = NSRect(x: 10, y: 5, width: w, height: h)
        tagPanel.setFrame(NSRect(x: onRight ? strip.minX - 8 - w - 20 : strip.maxX + 8, y: (y - (h + 10) / 2).rounded(), width: w + 20, height: h + 10), display: true)
        tagPanel.orderFrontRegardless()
    }

    // MARK: Where the dock sits

    private var screen: NSScreen? { NSScreen.screens.first }

    private var openFrame: NSRect {
        guard let s = screen else { return .zero }
        let v = s.visibleFrame
        let width = settings.metrics.fullWidth
        return NSRect(x: onRight ? s.frame.maxX - width : s.frame.minX, y: v.minY, width: width, height: v.height)
    }

    private var onRight: Bool { settings.edge == .right }

    /// The strip's frame, or nil when a closed dock isn't on screen at all.
    private var closedFrame: NSRect? {
        guard settings.mode == .strip, !inFullScreen else { return nil }
        var f = openFrame
        f.size.width = settings.metrics.stripWidth
        if onRight { f.origin.x = openFrame.maxX - f.width }
        return f
    }

    /// Where the pointer counts as "on the dock" right now.
    private var zone: NSRect {
        if expanded { return openFrame.insetBy(dx: -4, dy: 0) }
        if let strip = closedFrame { return strip.insetBy(dx: -4, dy: 0) }
        // Hidden: the screen's very edge.
        let f = openFrame
        return NSRect(x: onRight ? f.maxX - 1 : f.minX - 4, y: f.minY, width: 5, height: f.height)
    }

    /// Set from Terminal (`--ctl pointer:x,y`) to check opening and closing without moving the real pointer.
    private var pretendPointer: NSPoint?
    private var isPointerInside: Bool { zone.contains(pretendPointer ?? NSEvent.mouseLocation) }

    private func layout(animated: Bool) {
        let m = settings.metrics
        let open = openFrame
        search.metrics = m
        search.frame = NSRect(x: 0, y: open.height - m.searchHeight, width: m.fullWidth, height: m.searchHeight)
        scroll.frame = NSRect(x: 0, y: 0, width: m.fullWidth, height: open.height - m.searchHeight)
        sizeList()
        list.expanded = expanded
        panel.hasShadow = expanded && !alwaysOpen

        guard let target = expanded ? open : closedFrame else {
            // Hidden and closed: fade out, then leave the screen.
            guard panel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = animated ? 0.1 : 0
                panel.animator().alphaValue = 0
            }, completionHandler: { [self] in
                if !expanded, closedFrame == nil { panel.orderOut(nil) }
            })
            return
        }
        if !panel.isVisible || panel.alphaValue < 1, closedFrame == nil {
            // Hidden and opening: appears in place.
            panel.setFrame(target, display: true)
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? 0.1 : 0
                panel.animator().alphaValue = 1
            }
            return
        }
        panel.alphaValue = 1
        if !panel.isVisible {
            panel.setFrame(target, display: true)
            panel.orderFrontRegardless()
        } else if panel.frame != target {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? 0.13 : 0
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        }
    }

    private func sizeList() {
        let m = settings.metrics
        list.frame = NSRect(x: 0, y: 0, width: m.fullWidth, height: max(list.contentHeight, scroll.contentSize.height))
    }

    private func reload() {
        list.set(rows: store.shown, hints: store.showHints ? store.hints : [:], selection: store.selection, metrics: settings.metrics)
        sizeList()
        if let s = store.selection, s < store.shown.count { list.scrollTo(row: s) }
        if tagPanel.isVisible { showTag() }
    }

    // MARK: Opening and closing

    private func pointerMoved() {
        store.setPointerOnDock(isPointerInside && panel.isVisible)
        list.refreshHover()
        defer { showTag() }
        if expanded {
            if isPointerInside {
                pointerVisited = true
                closeWork?.cancel()
                closeWork = nil
            } else if closeWork == nil {
                scheduleClose(after: 0.25)
            }
        } else if isPointerInside, NSEvent.pressedMouseButtons == 0, settings.openOnHover || settings.mode != .strip || inFullScreen {
            guard openWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.openWork = nil
                // Still there after a moment: it wasn't just passing by.
                if !self.expanded, self.isPointerInside, NSEvent.pressedMouseButtons == 0 { self.expand(byKeyboard: false) }
            }
            openWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (settings.mode == .hidden ? 0.15 : 0.1), execute: work)
        } else {
            openWork?.cancel()
            openWork = nil
        }
    }

    private func scheduleClose(after delay: TimeInterval) {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.closeWork = nil
            self?.closeIfIdle()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Closes the dock unless something says it's still in use. Each reason to
    /// wait is looked at again a moment later.
    private func closeIfIdle() {
        guard expanded, !alwaysOpen, !switching, !isPointerInside else { return }
        if menuOpen || list.isDragging || NSEvent.pressedMouseButtons != 0 {
            scheduleClose(after: 0.3)
            return
        }
        if panel.isKeyWindow, !store.query.isEmpty || (openedByKeyboard && !pointerVisited) { return }
        collapse()
    }

    private func expand(byKeyboard: Bool) {
        openedByKeyboard = byKeyboard
        pointerVisited = false
        guard !expanded else { return }
        expanded = true
        layout(animated: true)
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.pointerMoved() }
        Scanner.shared.setInterval(1)
        Scanner.shared.request()
        AppIndex.shared.refresh()
    }

    private func collapse() {
        endSearch()
        giveBackKeyboard()
        guard expanded, !alwaysOpen else { return }
        expanded = false
        watch?.invalidate()
        watch = nil
        layout(animated: true)
        Scanner.shared.setInterval(3)
    }

    private func endSearch() {
        openedByKeyboard = false
        store.showHints = false
        store.selection = nil
        if !store.query.isEmpty || !search.field.stringValue.isEmpty {
            search.field.stringValue = ""
            store.setQuery("")
        }
    }

    /// Hands the keyboard back to the app in front. The dock is a panel that
    /// never makes its own app active, so taking it off screen for an instant
    /// is what returns typing to the window that had it.
    private func giveBackKeyboard() {
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if expanded || closedFrame != nil { panel.orderFrontRegardless() }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Typing moved elsewhere (a click in another app): the search is over.
        endSearch()
        if !isPointerInside { scheduleClose(after: 0.05) }
    }

    // MARK: The switcher

    func showSwitcher() {
        guard store.isSwitching else { return }
        // A search in progress gives way, without losing the switcher's own selection.
        let selected = store.selection
        endSearch()
        giveBackKeyboard()
        store.selection = selected
        switching = true
        if !expanded { expand(byKeyboard: false) }
    }

    func hideSwitcher() {
        guard switching else { return }
        switching = false
        if !isPointerInside { collapse() }
    }

    /// A file is being dragged over the strip: open up so it can be dropped at a place.
    func fileDragEntered() {
        if !expanded { expand(byKeyboard: false) }
    }

    // MARK: Search and keys

    /// ⌥Space: opens the dock with the keyboard in the search field; again closes it.
    func toggleSearch() {
        if panel.isKeyWindow, expanded {
            if alwaysOpen || isPointerInside { endSearch(); giveBackKeyboard() } else { collapse() }
            return
        }
        beginSearch()
        store.showHints = NSEvent.modifierFlags.contains(.option)
    }

    private func beginSearch() {
        AppIndex.shared.refresh()
        if !expanded { expand(byKeyboard: true) } else { openedByKeyboard = true; pointerVisited = isPointerInside }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search.field)
    }

    func controlTextDidChange(_ notification: Notification) {
        store.showHints = false
        store.setQuery(search.field.stringValue)
    }

    private func key(_ event: NSEvent) -> NSEvent? {
        guard panel.isKeyWindow, expanded else { return event }
        if event.type == .keyDown { store.noteInput() }
        if event.type == .flagsChanged {
            store.showHints = event.modifierFlags.contains(.option) && store.query.isEmpty
            return event
        }
        switch event.keyCode {
        case 53: // Escape: clear the search first, then close.
            if !store.query.isEmpty {
                search.field.stringValue = ""
                store.setQuery("")
            } else if alwaysOpen || isPointerInside {
                endSearch()
                giveBackKeyboard()
            } else {
                collapse()
            }
            return nil
        case 125: store.moveSelection(1); return nil
        case 126: store.moveSelection(-1); return nil
        case 36, 76:
            if let s = store.selection, s < store.shown.count { keyboardPick(store.shown[s], event) }
            return nil
        default: break
        }
        // ⌥ and a row's letter picks the row.
        if event.modifierFlags.contains(.option), store.query.isEmpty,
           let letter = KeyboardLayout.letter(forKeyCode: event.keyCode),
           let row = store.rows.first(where: { store.hints[$0.id] == letter }) {
            keyboardPick(row, event)
            return nil
        }
        return event
    }

    private func keyboardPick(_ row: Row, _ event: NSEvent) {
        store.pick(row, Store.Modifiers(command: event.modifierFlags.contains(.command), option: false))
        if case .folder = row.kind { return } // opening a folder isn't leaving the dock
        if alwaysOpen || isPointerInside { endSearch(); giveBackKeyboard() } else { collapse() }
    }

    // MARK: Clicks

    func clicked(_ row: Row, part: DockListView.Part, event: NSEvent) {
        store.noteInput()
        // A click while the switcher is up is the pick: letting go of the key
        // afterwards mustn't pick something else.
        let wasSwitching = store.isSwitching
        if wasSwitching { AppSwitcher.shared.cancel() }
        if case .window(let w, _) = row.kind, part != .row {
            if part == .close { store.close(w) } else { store.minimize(w) }
            return
        }
        // The switcher's own key is still held: it isn't ⌘-click or ⌥-click.
        let flags = event.modifierFlags
        store.pick(row, wasSwitching ? Store.Modifiers(showOnly: true)
                                     : Store.Modifiers(command: flags.contains(.command), option: flags.contains(.option)))
        if !store.query.isEmpty { endSearch() }
    }

    private func say(_ text: String) {
        notice.stringValue = text
        notice.sizeToFit()
        let width = min(notice.frame.width, 520)
        notice.frame = NSRect(x: 12, y: 8, width: width, height: notice.frame.height)
        let dockWidth = expanded ? openFrame.width : (closedFrame?.width ?? 0)
        let noticeX = onRight ? openFrame.maxX - dockWidth - 10 - (width + 24) : openFrame.minX + dockWidth + 10
        noticePanel.setFrame(NSRect(x: noticeX, y: openFrame.minY + 12, width: width + 24, height: notice.frame.height + 16),
                             display: true)
        noticePanel.orderFrontRegardless()
        noticeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.noticePanel.orderOut(nil) }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    // MARK: Right-click menus

    /// "Move to Folder": your folders, and a new one with this in it.
    private func toFolder(_ ref: AppRef, entry: UUID?) -> NSMenuItem {
        let item = NSMenuItem(title: entry == nil ? "Keep in Folder" : "Move to Folder", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        let inNow = entry.flatMap { DockList.parent(of: $0, in: store.entries) }
        for folder in store.entries where folder.isFolder {
            let choice = ActionItem(folder.folderName ?? "Folder") { [store] in store.keep(ref, entry: entry, inFolder: folder.id) }
            choice.state = folder.id == inNow ? .on : .off
            choice.isEnabled = folder.id != inNow
            sub.addItem(choice)
        }
        if !sub.items.isEmpty { sub.addItem(.separator()) }
        sub.addItem(ActionItem("New Folder…") { [weak self] in
            if let name = self?.ask("Folder name", "Folder") { self?.store.keep(ref, entry: entry, inFolder: nil, named: name) }
        })
        item.submenu = sub
        return item
    }

    /// What fits the row, short: what you do often at the top level, the rest
    /// one step in. What's for the whole dock is on empty space.
    func menu(for row: Row?) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: @escaping () -> Void) { menu.addItem(ActionItem(title, action)) }
        /// Where New Folder and the rest would go, on a row of your list.
        var anchor: UUID?

        switch row?.kind {
        case .app(let ref, let pid, let found):
            // A search result doesn't say whether the app is in your list: look.
            let entry = found ?? DockList.entry(forPath: ref.path, in: store.entries)
            if pid == nil { anchor = entry }
            if !ref.isApp {
                // A folder or file kept in the dock.
                add("Open") { [store] in if let row { store.pick(row) } }
                add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ref.path)]) }
                if let entry {
                    menu.addItem(.separator())
                    menu.addItem(toFolder(ref, entry: entry))
                    if DockList.parent(of: entry, in: store.entries) != nil {
                        add("Move Out of Folder") { [store] in store.moveOutOfFolder(entry) }
                    }
                    add("Remove from Dock") { [store] in store.remove(entry) }
                }
                break
            }
            add(pid == nil ? "Open" : (row?.pane == nil ? "Show" : "Show by Itself")) { [store] in if let row { store.pick(row, Store.Modifiers(showOnly: true)) } }
            addSplitting(row, to: menu)
            if pid != nil {
                add("New Window") { [store] in if let row { store.pick(row, Store.Modifiers(command: true)) } }
            }
            menu.addItem(.separator())
            if let sole = row?.soleWindow { menu.addItem(arranging(sole)) }
            menu.addItem(options(ref, entry: entry))
            if let pid {
                menu.addItem(.separator())
                add("Hide") { [store] in store.hide(pid: pid) }
                add("Quit") { [store] in store.quit(pid: pid) }
                // Hold ⌥ with the menu open and Quit becomes Force Quit.
                let force = ActionItem("Force Quit") { [store] in store.forceQuit(pid: pid) }
                force.keyEquivalentModifierMask = .option
                force.isAlternate = true
                menu.addItem(force)
            }
        case .window(let w, _):
            add(row?.pane == nil ? "Show" : "Show by Itself") { [store] in if let row { store.pick(row, Store.Modifiers(showOnly: true)) } }
            addSplitting(row, to: menu)
            menu.addItem(.separator())
            menu.addItem(arranging(w))
            menu.addItem(.separator())
            add("Minimize") { [store] in store.minimize(w) }
            add("Close") { [store] in store.close(w) }
        case .layout(let id, let name, _):
            anchor = id
            add("Open") { [store] in if let row { store.pick(row) } }
            add("Update to the Windows Out Now") { [store] in store.updateLayout(id) }
            add("Rename…") { [weak self] in
                if let new = self?.ask("Layout name", name) { self?.store.rename(id, to: new) }
            }
            add("Remove Layout") { [store] in store.remove(id) }
        case .split(let id, _, _):
            add("Bring Out") { [store] in store.bringOut(split: id) }
            add("Even Out") { [store] in store.evenOut(id) }
            add("Rename…") { [weak self] in
                guard let self else { return }
                if let new = self.ask("Split name", self.store.splits[id]?.contents ?? "") { self.store.rename(split: id, to: new) }
            }
            add("Ungroup") { [store] in store.ungroup(id) }
        case .folder(let id, let name, let open, let count):
            anchor = id
            add(open ? "Close" : "Open") { [store] in if let row { store.pick(row) } }
            add("Rename…") { [weak self] in
                if let new = self?.ask("Folder name", name) { self?.store.rename(id, to: new) }
            }
            add(count == 0 ? "Remove Folder" : "Remove Folder, Keep What's in It") { [store] in store.remove(id) }
        case .divider(let id):
            anchor = id
            add("Remove Divider") { [store] in store.remove(id) }
        default:
            // Empty space, Show Desktop, Trash: the dock itself.
            addAdding(after: nil, to: menu)
            menu.addItem(.separator())
            let solo = ActionItem("Solo") { [settings] in settings.solo.toggle() }
            solo.state = settings.solo ? .on : .off
            menu.addItem(solo)
            add("Settings…") { SettingsWindow.show() }
        }
        if let anchor {
            menu.addItem(.separator())
            menu.addItem(submenu("Add") { addAdding(after: anchor, to: $0) })
        }
        return menu
    }

    private func submenu(_ title: String, _ fill: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        fill(sub)
        item.submenu = sub
        return item
    }

    /// New things for your list, after `anchor` or at its end.
    private func addAdding(after anchor: UUID?, to menu: NSMenu) {
        menu.addItem(ActionItem("New Folder…") { [weak self] in
            if let name = self?.ask("Folder name", "Folder") { self?.store.addFolder(named: name, after: anchor) }
        })
        menu.addItem(ActionItem("Add Divider") { [store] in store.addDivider(after: anchor) })
        menu.addItem(ActionItem("Add Folder or File from Finder…") { [store] in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = true
            panel.prompt = "Keep in Dock"
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK else { return }
            store.add(paths: panel.urls.map(\.path), at: anchor.map { .after($0) } ?? .end)
        })
        menu.addItem(ActionItem("Save Windows as Layout…") { [weak self] in self?.saveLayoutByAsking() })
    }

    func saveLayoutByAsking() {
        // Asking for the name brings this app forward: note what was in front first.
        let before = store.state
        if let name = ask("Layout name", "Layout") { store.saveLayout(named: name, from: before) }
    }

    /// What you set for an app once in a while: its place in your list and what
    /// its window buttons do.
    private func options(_ ref: AppRef, entry: UUID?) -> NSMenuItem {
        submenu("Options") { menu in
            if let entry {
                menu.addItem(toFolder(ref, entry: entry))
                if DockList.parent(of: entry, in: store.entries) != nil {
                    menu.addItem(ActionItem("Move Out of Folder") { [store] in store.moveOutOfFolder(entry) })
                }
                menu.addItem(ActionItem("Remove from Dock") { [store] in store.remove(entry) })
            } else {
                menu.addItem(ActionItem("Keep in Dock") { [store] in store.pin(ref) })
                menu.addItem(toFolder(ref, entry: nil))
            }
            menu.addItem(ActionItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ref.path)]) })
            var buttons: [NSMenuItem] = []
            if !ref.path.hasSuffix("/Finder.app") { buttons.append(whenClosed(ref)) }
            if settings.greenFills {
                let keeps = settings.fullScreenApps.contains(ref.path)
                let item = ActionItem("Green Button Goes Full Screen") { [settings] in
                    if keeps { settings.fullScreenApps.removeAll { $0 == ref.path } } else { settings.fullScreenApps.append(ref.path) }
                }
                item.state = keeps ? .on : .off
                buttons.append(item)
            }
            if !buttons.isEmpty { menu.addItem(.separator()) }
            buttons.forEach(menu.addItem)
        }
    }

    /// What the red button on this app's last window does.
    private func whenClosed(_ ref: AppRef) -> NSMenuItem {
        let item = NSMenuItem(title: "When Its Last Window Closes", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        let now = RedButton.shared.rule(for: ref.path)
        for (title, rule) in [("As in Settings (\(settings.redQuits ? "Quit" : "Keep Running"))", nil), ("Quit", LastWindow.Rule.quit), ("Keep Running", .keep)] {
            let choice = ActionItem(title) { RedButton.shared.setRule(rule, for: ref.path) }
            choice.state = now == rule ? .on : .off
            sub.addItem(choice)
        }
        item.submenu = sub
        return item
    }

    /// Into the split that's out (as ⌥-click), or out of its own.
    private func addSplitting(_ row: Row?, to menu: NSMenu) {
        guard let row else { return }
        if let place = row.pane {
            menu.addItem(ActionItem("Bring Out the Split") { [store] in store.bringOut(split: place.split, focus: place.pane) })
            menu.addItem(ActionItem("Take Out of Split") { [store] in store.takeOut(place.pane) })
        } else if settings.solo, row.mark != .front {
            menu.addItem(ActionItem("Add Beside What's Out") { [store] in store.pick(row, Store.Modifiers(option: true)) })
        }
    }

    /// Every place a window can go, and Side by Side with another.
    private func arranging(_ w: WindowInfo) -> NSMenuItem {
        submenu("Move & Resize") { menu in
            for (name, box) in Arrange.named.prefix(3) {
                menu.addItem(ActionItem(name) { [store] in store.tile(w, box) })
            }
            menu.addItem(submenu("More Places") { more in
                for (i, (name, box)) in Arrange.named.enumerated() where i >= 3 {
                    if i == 5 || i == 9 || i == 14 { more.addItem(.separator()) }
                    more.addItem(ActionItem(name) { [store] in store.tile(w, box) })
                }
            })
            if NSScreen.screens.count > 1 {
                menu.addItem(ActionItem("Move to Other Display") { [store] in store.moveToNextDisplay(w) })
            }
            let others = store.otherWindows(than: w)
            guard !others.isEmpty else { return }
            menu.addItem(submenu("Side by Side with") { side in
                for (other, title) in others.prefix(20) {
                    side.addItem(ActionItem(title) { [store] in store.sideBySide(left: other, right: w) })
                }
            })
        }
    }

    private func ask(_ title: String, _ value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    // MARK: For checking the app from Terminal

    private var lastMenu = ""

    func describe() -> String {
        var out = ["mode=\(settings.mode.rawValue) expanded=\(expanded) key=\(panel.isKeyWindow) visible=\(panel.isVisible) switching=\(switching) fullscreen=\(inFullScreen)",
                   "frame=\(panel.frame) open=\(openFrame) screen=\(screen?.frame ?? .zero) visible=\(screen?.visibleFrame ?? .zero)",
                   "access=\(AX.trusted) dockChanged=\(SystemDock.shared.isChanged) holdsSpace=\(SystemDock.shared.holdsSpace)",
                   "query=\"\(store.query)\" selection=\(store.selection.map(String.init) ?? "-") apps=\(store.state.apps.count) front=\(store.state.frontPid ?? 0)/\(store.state.frontWindow ?? 0)"]
        out.append("snap=\(Snapper.shared.describe) gap=\(settings.gap.rawValue) width=\(Int(settings.metrics.fullWidth)) row=\(Int(settings.metrics.row)) translucent=\(settings.translucent) edge=\(settings.edge.rawValue)")
        let tiles = store.splits.all.map { split in
            split.inOrder.map { p in "\(p.app.name.replacingOccurrences(of: " ", with: "_"))@\(Int((p.box.minX * 100).rounded())),\(Int((p.box.minY * 100).rounded())),\(Int((p.box.width * 100).rounded())),\(Int((p.box.height * 100).rounded()))" }.joined(separator: "+")
        }
        out.append("splits=\(tiles.joined(separator: "|")) out=\(store.splitOut?.uuidString ?? "-")")
        out.append("selected=\(store.selection.flatMap { $0 < store.shown.count ? store.shown[$0].id : nil } ?? "-")")
        out.append("tag=\(tagPanel.isVisible ? tag.stringValue.replacingOccurrences(of: " ", with: "_") : "-")")
        out.append("bars=\(Handles.shared.describe) ghosts=\(Snapper.shared.ghosts.map { "\($0.label.replacingOccurrences(of: " ", with: "_"))@\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width)),\(Int($0.frame.height))" }.joined(separator: "+"))")
        out.append("redbutton=\(RedButton.shared.decided) greenbutton=\(GreenButton.shared.did) greenactive=\(settings.greenActive) solofollowed=\(Store.shared.followed)")
        if !lastMenu.isEmpty { out.append("menu=\(lastMenu.replacingOccurrences(of: " ", with: "_"))") }
        for row in store.shown {
            let hint = store.hints[row.id].map { String($0) } ?? " "
            out.append("\(hint) [\(row.mark)] \(row.folder == nil ? "" : "  ")\(row.id)  \"\(row.title)\"\(row.badge.map { " badge=\($0)" } ?? "")\(row.pane.map { " pane=\($0.index)" } ?? "")\(Self.holds(row))")
        }
        return out.joined(separator: "\n")
    }

    /// A menu as one line: `Show|-|Move & Resize>{Left Half|Right Half}`.
    private static func listed(_ menu: NSMenu) -> String {
        menu.items.map { item in
            item.isSeparatorItem ? "-" : item.title + (item.submenu.map { ">{" + listed($0) + "}" } ?? "")
        }.joined(separator: "|")
    }

    private static func holds(_ row: Row) -> String {
        if case .folder(_, _, let open, let count) = row.kind { return " \(open ? "open" : "closed") holds=\(count)" }
        return ""
    }

    func debug(_ command: String) {
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "open": expand(byKeyboard: true)
        case "close": collapse()
        case "search": toggleSearch()
        case "pick": if parts.count > 1, let row = store.shown.first(where: { $0.id == parts[1] }) { store.pick(row) }
        case "add": if parts.count > 1, let row = store.shown.first(where: { $0.id == parts[1] }) { store.pick(row, Store.Modifiers(option: true)) }
        case "minimize", "closewindow":
            if parts.count > 1, let row = store.shown.first(where: { $0.id == parts[1] }), case .window(let w, _) = row.kind {
                if parts[0] == "minimize" { store.minimize(w) } else { store.close(w) }
            }
        case "takeout": if parts.count > 1, let place = store.rows.first(where: { $0.id == parts[1] })?.pane { store.takeOut(place.pane) }
        case "ungroup": if parts.count > 1, let id = UUID(uuidString: String(parts[1].dropFirst(6))) { store.ungroup(id) }
        case "bar":
            // bar:<n>=<percent> — drags the n-th bar there.
            let kv = (parts.count > 1 ? parts[1] : "").split(separator: "=").compactMap { Double($0) }
            if kv.count == 2 { Handles.shared.drag(Int(kv[0]), to: kv[1] / 100) }
        case "evenout": if parts.count > 1, let id = UUID(uuidString: String(parts[1].dropFirst(6))) { store.evenOut(id) }
        case "back": store.goBack()
        case "say": say(parts.count > 1 ? parts[1] : "Hello")
        case "savelayout": store.saveLayout(named: parts.count > 1 ? parts[1] : "Layout")
        case "tile":
            let kv = (parts.count > 1 ? parts[1] : "").split(separator: "=").map(String.init)
            if kv.count == 2, let row = store.rows.first(where: { $0.id == kv[0] }) {
                let box = kv[1] == "left" ? Arrange.left : (kv[1] == "right" ? Arrange.right : Arrange.full)
                if case .window(let w, _) = row.kind { store.tile(w, box) } else if let w = row.soleWindow { store.tile(w, box) }
            }
        case "remove":
            guard parts.count > 1, let row = store.rows.first(where: { $0.id == parts[1] }) else { break }
            if case .layout(let id, _, _) = row.kind { store.remove(id) }
            // Only a kept folder or file: checks never take an app out of your list.
            if case .app(let ref, _, let entry?) = row.kind, !ref.isApp { store.remove(entry) }
            if case .folder(let id, _, _, 0) = row.kind { store.remove(id) }
        case "newfolder":
            store.addFolder(named: parts.count > 1 ? parts[1] : "Folder")
        case "addpath":
            if parts.count > 1 { store.add(paths: [parts[1]], at: .end) }
        case "switch":
            if store.isSwitching { store.stepApp(1) } else if store.beginSwitch(backward: false) { showSwitcher() }
        case "switchend":
            store.endSwitch(confirm: parts.count > 1 && parts[1] == "pick")
            hideSwitcher()
        case "pointer":
            let xy = (parts.count > 1 ? parts[1] : "").split(separator: ",").compactMap { Double($0) }
            pretendPointer = xy.count == 2 ? NSPoint(x: xy[0], y: xy[1]) : nil
            pointerMoved()
        case "click":
            // A real mouse-down and mouse-up through the window, at the row's place.
            guard parts.count > 1, let p = list.center(ofRow: parts[1]) else { break }
            let at = list.convert(p, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    panel.sendEvent(e)
                }
            }
        case "settings": SettingsWindow.show()
        case "closesettings": NSApp.windows.first { $0.title == "Vertical Dock" }?.close()
        case "tilefront":
            // tilefront:left|right go through the keys' cycling; any other name is a place.
            let name = parts.count > 1 ? parts[1] : "left"
            if name == "left" || name == "right" {
                store.tileFront(name == "left" ? Arrange.Side.left : .right)
            } else if let box = Arrange.named.first(where: { $0.0.replacingOccurrences(of: " ", with: "_") == name })?.1 {
                store.tileFront(box)
            }
        case "snap":
            // snap:down=x,y  snap:drag=x,y  snap:up — a window drag as the snapper sees it, top left origin.
            let kv = (parts.count > 1 ? parts[1] : "").components(separatedBy: "=")
            let xy = (kv.count > 1 ? kv[1] : "").split(separator: ",").compactMap { Double($0) }
            let p = xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : .zero
            if xy.count == 2 { Snapper.pointerForChecks = p }
            switch kv[0] {
            case "down": Snapper.shared.down(at: p)
            case "drag": Snapper.shared.dragged(to: p)
            default:
                Snapper.shared.up()
                Snapper.pointerForChecks = nil
            }
        case "drag":
            // drag:<row>><row>=before|after|into — a real press, drag and let-go through the window.
            let kv = (parts.count > 1 ? parts[1] : "").components(separatedBy: "=")
            let ids = (kv.first ?? "").components(separatedBy: ">")
            guard kv.count == 2, ids.count == 2, let target = list.frame(ofRow: ids[1]),
                  let source = list.frame(ofRow: ids[0]) else { break }
            let x = settings.metrics.pad + settings.metrics.icon / 2
            let from = NSPoint(x: x, y: source.midY)
            let to = NSPoint(x: x, y: kv[1] == "before" ? target.minY + 2 : (kv[1] == "after" ? target.maxY - 2 : target.midY + 2))
            let steps: [(NSEvent.EventType, NSPoint)] = [(.leftMouseDown, from), (.leftMouseDragged, NSPoint(x: x, y: (from.y + to.y) / 2)),
                                                         (.leftMouseDragged, to), (.leftMouseUp, to)]
            for (type, p) in steps {
                if let e = NSEvent.mouseEvent(with: type, location: list.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    panel.sendEvent(e)
                }
            }
        case "order":
            store.setOrder(parts.count > 1 ? parts[1].components(separatedBy: "|").filter { !$0.isEmpty } : [])
        case "menu":
            // menu:<row> — what the right-click menu would offer, written into the next dump.
            let row = parts.count > 1 ? store.shown.first(where: { $0.id == parts[1] }) : nil
            lastMenu = menu(for: row).map(Self.listed) ?? ""
        case "set":
            let kv = (parts.count > 1 ? parts[1] : "").split(separator: "=").map(String.init)
            guard kv.count == 2 else { break }
            switch kv[0] {
            case "solo": settings.solo = kv[1] == "true"
            case "soloFollows": settings.soloFollows = kv[1] == "true"
            case "clickAgain": settings.clickAgainPutsAway = kv[1] == "true"
            case "mode": settings.mode = DockMode(rawValue: kv[1]) ?? settings.mode
            case "textSize": settings.textSize = TextSize(rawValue: kv[1]) ?? settings.textSize
            case "back": settings.back = kv[1] == "true"
            case "switcher": settings.switcher = SwitcherKey(rawValue: kv[1]) ?? .off
            case "arrangeKeys": settings.arrangeKeys = kv[1] == "true"
            case "snap": settings.snap = kv[1] == "true"
            case "redQuits": settings.redQuits = kv[1] == "true"
            case "greenFills": settings.greenFills = kv[1] == "true"
            case "fullScreenApps": settings.fullScreenApps = kv[1] == "-" ? [] : kv[1].components(separatedBy: "|")
            case "hover": settings.openOnHover = kv[1] == "true"
            case "makeRoom": settings.makeRoom = kv[1] == "true"
            case "tileAdded": settings.tileAdded = kv[1] == "true"
            case "handles": settings.handles = kv[1] == "true"
            case "edge": settings.edge = DockEdge(rawValue: kv[1]) ?? .left
            case "gap": settings.gap = Gap(rawValue: kv[1]) ?? .none
            case "density": settings.density = Density(rawValue: kv[1]) ?? .regular
            case "width": settings.width = DockWidth(rawValue: kv[1]) ?? .regular
            case "translucent": settings.translucent = kv[1] == "true"
            case "keepSpace": settings.keepSpace = kv[1] == "true"
            default: break
            }
        case "query":
            search.field.stringValue = parts.count > 1 ? parts[1] : ""
            store.setQuery(search.field.stringValue)
        default: break
        }
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
