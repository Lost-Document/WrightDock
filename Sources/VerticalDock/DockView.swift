import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Visual language: a floating card, cool neutral surfaces, the system accent
/// color only for drops and selection, 28pt rows with soft rounded highlights,
/// and one thin bar at the left edge for running apps.
struct DockView: View {
    static let space = "dockList"
    /// Search field area. Fixed, so fit mode can add it to the measured list height.
    static let headerHeight: CGFloat = 42
    /// The key hint line under the switcher's list.
    static let switcherLegendHeight: CGFloat = 22
    /// The Show desktop strip at the bottom of the card.
    static let footerHeight: CGFloat = 30
    static let cardWidth: CGFloat = 184
    /// Gap between the screen edge and the card. The window still reaches the
    /// edge, so the pointer at x = 0 counts as inside.
    static let edgeGap: CGFloat = 6
    static let outerTrailing: CGFloat = 2
    static let cornerRadius: CGFloat = 12

    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @FocusState private var searchFocused: Bool
    /// Icons mode, narrowed to its icons (see `compactDock`).
    private var compact: Bool { prefs.docked == .icons && !store.cardShown }

    /// Empty space under the list: a drop target and right-click area. Small when
    /// the dock is sized to fit, generous when it fills the screen anyway.
    private var trailingSpace: CGFloat { prefs.height == .fit ? 8 : 120 }

    var body: some View {
        ZStack(alignment: .leading) {
            // The card is always built, and only hidden while collapsed. Built
            // fresh on every open, its scrolling list could wait for a later
            // update to draw, so a keyboard-opened dock (the switcher) showed
            // nothing until the next Tab. It keeps its full width even while
            // the window is only a sliver wide, so nothing reflows on open.
            // Icons mode: the card is always there. Collapsed, it's the same
            // card cut to its icon edge with the names hidden, so every icon,
            // folder, divider and running bar stays exactly where it is when
            // the names appear.
            let icons = prefs.docked == .icons
            let compact = icons && !store.cardShown
            let visible = compact ? DockPanelController.iconCardWidth : Self.cardWidth
            card(visibleWidth: visible)
                .environment(\.compactDock, compact)
                .environment(\.dockVisibleWidth, visible)
                .padding(.leading, Self.edgeGap)
                .padding(.vertical, prefs.height == .full ? 6 : 0)
                .opacity(store.cardShown || icons ? 1 : 0)
                // Icons mode: the column is always on screen, so it always
                // takes clicks, even before the dock has finished opening or
                // while it closes. Otherwise a quick click was lost.
                .allowsHitTesting(store.expanded || icons)
            // The fade is the whole window's (macOS animates that itself), not
            // SwiftUI's: a SwiftUI animation in this background panel can stall
            // until the next click, leaving the dock open but invisible.
            if !icons {
                Capsule()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 3, height: 36)
                    .padding(.leading, 2.5)
                    .frame(maxHeight: .infinity)
                    .opacity(store.cardShown ? 0 : 1)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .onChange(of: store.searchFocusRequest) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                searchFocused = true
            }
        }
    }

    /// The card, always laid out at full width. Docked as icons, only
    /// `visibleWidth` of it shows: same layout, cut shorter, so nothing moves
    /// when it opens.
    private func card(visibleWidth: CGFloat) -> some View {
        let results = store.results
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return VStack(spacing: 0) {
            if store.isSwitching { switcherHeader } else { searchField }
            ZStack(alignment: .top) {
                dockScroll(results)
                    .opacity(store.isSwitching ? 0 : 1)
                    .allowsHitTesting(!store.isSwitching)
                // The switcher is a plain list drawn over the dock, not inside
                // its scrolling list: a list that scrolls can hold back its
                // first drawing, and the switcher must show the moment ⌘Tab is
                // pressed. The dock list stays underneath, so nothing is
                // rebuilt when the switcher closes. You move through the
                // switcher with keys, so it doesn't need to scroll.
                if let apps = store.switcherApps {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 1) { switcherList(apps) }
                            .padding(.bottom, 6)
                        Text("` windows · Q quit · H hide")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .frame(height: Self.switcherLegendHeight, alignment: .top)
                    }
                }
            }
            if !store.isSwitching { DesktopFooter() }
        }
        .frame(width: Self.cardWidth)
        .frame(width: visibleWidth, alignment: .leading)
        .background(VisualEffectBackground(cornerRadius: Self.cornerRadius))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .clipShape(shape)
    }

    private func dockScroll(_ results: [AppRef]) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    if store.query.isEmpty {
                        dockList
                    } else {
                        resultList(results)
                    }
                }
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    MainActor.assumeIsolated { store.contentHeight = h }
                }
                .coordinateSpace(.named(Self.space))
                .onPreferenceChange(RowFramesKey.self) { frames in
                    MainActor.assumeIsolated { store.rowFrames = frames }
                }
                .overlay(alignment: .topLeading) { dragGhost }
            }
            // Scroll only when there are more rows than the screen can show.
            .scrollDisabled(store.contentFits)
            .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: App switcher

    /// Same size as the search field, so the dock doesn't jump when it switches.
    private var switcherHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                // Centered over the app icons below, open or docked.
                .frame(width: prefs.iconsShown ? prefs.textSize.icon : nil)
            Text("Switch to")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Keycap(text: prefs.switcherShortcut.label)
        }
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(height: 28)
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    /// Open apps, most recent first. Letters always show here, since the
    /// switcher's key is held the whole time.
    @ViewBuilder private func switcherList(_ apps: [AppRef]) -> some View {
        let hints = store.switcherHints
        ForEach(Array(apps.enumerated()), id: \.element.key) { i, r in
            RowLabel(
                name: r.name,
                running: true,
                front: store.isFront(r),
                icon: prefs.iconsShown ? store.icon(for: r) : nil,
                showsIcon: prefs.iconsShown,
                trailing: store.folderName(of: r),
                highlighted: i == store.switcherIndex && store.switcherWindow == nil,
                hoverable: false,
                hint: hints[.app(r.key)]
            )
            .onTapGesture { store.pickSwitcherRow?(i, nil) }
            ForEach(Array((store.switcherWindows[r.key] ?? []).enumerated()), id: \.element.id) { w, window in
                SwitcherWindowRow(window: window,
                                  selected: i == store.switcherIndex && store.switcherWindow == w)
                    .onTapGesture { store.pickSwitcherRow?(i, w) }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                // Centered over the app icons below, open or docked.
                .frame(width: prefs.iconsShown ? prefs.textSize.icon : nil)
            TextField(store.panelIsKey ? "Search, or hold ⌥" : "Search", text: $store.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .onSubmit { store.openSelection() }
                .opacity(compact ? 0 : 1)
            if compact {
                EmptyView()
            } else if store.query.isEmpty {
                // Once search has the keyboard the shortcut is moot, and the
                // narrow card needs the room for "Search, or hold ⌥".
                if !store.panelIsKey { Keycap(text: "⌥Space") }
            } else {
                Button { store.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(height: 28)
        .cardFill(Color.primary.opacity(0.06), radius: 8, inset: 8, compact: compact,
                  visible: DockPanelController.iconCardWidth)
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: Dock list

    /// "Desktop 1 2 3" with the one you're on highlighted, when there's more
    /// than one. It labels whose pinned apps are listed below.
    @ViewBuilder private var spacesRow: some View {
        if store.desktops.count > 1 {
            HStack(spacing: 4) {
                Text("Desktop")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 2)
                ForEach(Array(store.desktops.enumerated()), id: \.element) { i, key in
                    let current = key == store.currentDesktop
                    Text("\(i + 1)")
                        .font(.system(size: 11, weight: current ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(current ? HierarchicalShapeStyle.primary : .tertiary)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Circle().fill(current ? Color.primary.opacity(0.1) : .clear))
                        .help(current ? "Desktop \(i + 1), the one you're on" : "Go to Desktop \(i + 1)")
                        .contentShape(Circle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { _ in
                            if !current { store.goToDesktop(key) }
                        })
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .frame(height: 24)
            .padding(.bottom, 2)
            .opacity(compact ? 0 : 1)
        }
    }

    @ViewBuilder private var dockList: some View {
        spacesRow
        if prefs.showBack { BackRow() }
        let active = store.layoutCards
        let visible = Dictionary(store.visibleEntries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let groups = Dictionary(store.looseGroups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Pinned entries and groups in one list: each where it was put.
        ForEach(store.dockItems, id: \.self) { item in
            switch item {
            case .group(let key):
                if let g = groups[key] {
                    SnapGroupCard(group: g)
                        .modifier(ReportFrame(key: .row(GroupPlacement.id(key))))
                        .padding(.vertical, 1)
                }
            case .entry(let id):
                if let entry = visible[id] {
                    if entry.isFolder {
                        FolderSection(folder: entry)
                    } else if let g = active[entry.id], store.renamingID != entry.id {
                        // Open: the layout's row becomes its live group, in its place.
                        SnapGroupCard(group: g, layoutEntry: entry)
                            .modifier(ReportFrame(key: .row(entry.id)))
                            .padding(.vertical, 1)
                    } else if entry.layout != nil {
                        LayoutRow(entry: entry)
                    } else if entry.isDivider {
                        DividerRow(divider: entry)
                    } else if let app = entry.app {
                        AppRow(ref: app, entryID: entry.id, parentID: nil, isLastChild: false)
                        WindowRows(ref: app, indented: false)
                    }
                }
            }
        }
        endZone(height: 8, showsLine: true)
        openSection
    }

    private func placeholder(_ text: String, indent: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .padding(.leading, indent)
            .frame(maxWidth: .infinity, minHeight: prefs.textSize.row, alignment: .leading)
    }

    /// Empty space at the end of the list: drop here to append, right-click for a new folder.
    private func endZone(height: CGFloat, showsLine: Bool) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: height)
            .contentShape(Rectangle())
            .overlay(alignment: .top) { if showsLine && store.dropSpot == .end { DropLine().offset(y: -3) } }
            .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: .end))
            .contextMenu {
                Button("New folder") { store.newFolder() }
                Button("New divider") { store.addDivider(after: nil) }
            }
    }

    /// Running apps that aren't pinned. Drag one up to pin it; drag a pinned app
    /// down here to unpin it. Shown during that drag even when nothing else is open.
    @ViewBuilder private var openSection: some View {
        let open = store.openNotInDock
        let unpinning = store.dropSpot == .unpin
        if !open.isEmpty || store.isDraggingPinnedApp {
            VStack(alignment: .leading, spacing: 1) {
                Text(unpinning ? "Release to remove from dock" : "Open")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(unpinning ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .opacity(compact ? 0 : 1)
                    .padding(.leading, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 3)
                    .overlay(alignment: .leading) {
                        // Docked, the heading's place shows where Open starts.
                        if compact {
                            Capsule()
                                .fill(Color.primary.opacity(0.18))
                                .frame(width: prefs.textSize.icon, height: 1.5)
                                .padding(.leading, 18)
                        }
                    }
                ForEach(open, id: \.key) { r in
                    AppRow(ref: r, entryID: nil, parentID: nil, isLastChild: false)
                    WindowRows(ref: r, indented: false)
                }
                if open.isEmpty { placeholder("Drop here to unpin", indent: 18) }
                LayoutShelf()
                LaterShelf()
                endZone(height: trailingSpace, showsLine: false)
            }
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(unpinning ? Color.accentColor.opacity(0.1) : .clear)
                    .padding(.horizontal, 4)
            )
            .modifier(ReportFrame(key: .openSection))
        } else {
            LayoutShelf()
            LaterShelf()
            endZone(height: trailingSpace, showsLine: false)
        }
    }

    /// The name you're dragging, following the pointer.
    @ViewBuilder private var dragGhost: some View {
        if store.isDragging {
            HStack(spacing: 6) {
                if prefs.iconsShown, case .app(let ref)? = ghostApp {
                    Image(nsImage: store.icon(for: ref)).resizable().frame(width: 14, height: 14)
                }
                Text(store.dragTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .fixedSize()
            .position(x: min(max(store.dragPoint.x + 28, 70), Self.cardWidth - 24),
                      y: store.dragPoint.y - 2)
            .opacity(store.dropSpot == nil && store.addTarget == nil ? 0.5 : 1)
            .allowsHitTesting(false)
        }
    }

    /// The app being dragged, for the ghost's icon.
    private var ghostApp: DragPayload? {
        switch store.dragPayload {
        case .app(let ref)?: return .app(ref)
        case .entry(let id)?:
            let all = store.entries.flatMap { [$0] + $0.children }
            return all.first { $0.id == id }?.app.map { .app($0) }
        case nil: return nil
        }
    }

    @ViewBuilder private func resultList(_ results: [AppRef]) -> some View {
        let layouts = store.layoutResults
        let windows = store.windowResults
        if results.isEmpty && layouts.isEmpty && windows.isEmpty {
            placeholder("Nothing called “\(store.query)”", indent: 18)
        }
        ForEach(Array(layouts.enumerated()), id: \.element.id) { i, e in
            LayoutRow(entry: e, selected: i == store.selection, inResults: true)
        }
        ForEach(Array(results.enumerated()), id: \.element.key) { i, r in
            ResultRow(ref: r, selected: i + layouts.count == store.selection)
        }
        if !windows.isEmpty {
            Text("Windows")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.leading, 18)
                .padding(.top, 6)
            ForEach(Array(windows.enumerated()), id: \.element.id) { i, w in
                WindowResultRow(window: w, selected: i + layouts.count + results.count == store.selection)
            }
        }
    }
}

/// A quiet strip at the bottom of the card: one click minimizes every window
/// on this desktop, the next brings them back. Always in the same place, and
/// the whole strip is the target.
struct DesktopFooter: View {
    @EnvironmentObject var store: DockStore
    @Environment(\.compactDock) private var compact
    @ObservedObject private var prefs = Preferences.shared
    @State private var hovering = false

    var body: some View {
        let cleared = store.desktopCleared
        HStack(spacing: 6) {
            Image(systemName: cleared ? "macwindow.on.rectangle" : "menubar.dock.rectangle")
                .font(.system(size: 10, weight: .medium))
                // Centered under the app icons.
                .frame(width: prefs.iconsShown ? prefs.textSize.icon : nil)
            Text(cleared ? "Bring windows back" : "Show desktop")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .opacity(compact ? 0 : 1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(hovering || cleared ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
        .padding(.leading, 10)
        .frame(height: 24)
        .frame(maxWidth: .infinity)
        .cardFill(Color.primary.opacity(hovering ? 0.07 : 0), radius: 7, inset: 8,
                  compact: compact, visible: DockPanelController.iconCardWidth)
        .contentShape(Rectangle())
        .padding(.horizontal, 8)
        .frame(height: DockView.footerHeight - 4, alignment: .center)
        .padding(.bottom, 4)
        .overlay(alignment: .top) {
            // Even margins on both sides, also when the card is cut short.
            Rectangle().fill(Color.primary.opacity(0.06))
                .frame(width: compact ? max(DockPanelController.iconCardWidth - 24, 0) : nil, height: 0.5)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onHover { hovering = $0 }
        // A press-and-release gesture, like the app rows: in this panel a tap
        // gesture can miss the first click.
        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
            if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { store.toggleDesktop() }
        })
        .help(cleared ? "Un-minimize the windows Show desktop put away" : "Minimize every window on this desktop")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Rule 15: windows put away to come back to, by title, newest last.
/// Saved layouts that aren't out: one quiet row that opens to list them, so
/// they don't take room in the dock while they aren't in use. Opening one
/// (click) puts it in the list, in its place; drag one up to place it.
struct LayoutShelf: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact

    var body: some View {
        let shelf = store.inactiveLayouts
        // Docked as icons it takes the same room, so the card opens over the strip exactly.
        if !shelf.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                RowLabel(
                    name: "Layouts",
                    symbol: "chevron.right",
                    showsIcon: prefs.iconsShown,
                    trailing: "\(shelf.count)",
                    hoverable: !store.isDragging,
                    header: true,
                    symbolTurned: store.layoutShelfOpen
                )
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    if hypot(v.translation.width, v.translation.height) < 12 {
                        withAnimation(.easeInOut(duration: 0.18)) { store.layoutShelfOpen.toggle() }
                    }
                })
                .help(store.layoutShelfOpen ? "Hide saved layouts" : "Show saved layouts that aren't out")
                if store.layoutShelfOpen {
                    ForEach(shelf) { LayoutRow(entry: $0, inShelf: true) }
                }
            }
            .padding(.top, 6)
        }
    }
}

struct LaterShelf: View {
    @EnvironmentObject var store: DockStore
    @Environment(\.compactDock) private var compact

    var body: some View {
        let shelf = store.laterShelf
        if !shelf.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text("Later")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .opacity(compact ? 0 : 1)
                    .padding(.leading, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 3)
                ForEach(shelf) { LaterRow(window: $0) }
            }
        }
    }
}

struct LaterRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let window: WindowItem

    var body: some View {
        let app = NSRunningApplication(processIdentifier: window.pid)
        RowLabel(
            name: window.title.isEmpty ? (app?.localizedName ?? "Window") : window.title,
            dimmed: true,
            icon: prefs.iconsShown ? app?.icon : nil,
            showsIcon: prefs.iconsShown,
            trailing: window.title.isEmpty ? nil : app?.localizedName,
            hoverButtons: AnyView(WindowButton(symbol: "xmark", label: "Bring it back") { store.bringFromLater(window) })
        )
        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
            if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { store.bringFromLater(window) }
        })
        .help("Bring it back where it was")
        .contextMenu {
            Button("Bring back") { store.bringFromLater(window) }
            Button("Close") { store.forgetLater(window); store.close(window) }
        }
    }
}

/// Rule 12a: "Pair with…", listing the other windows here.
/// The ⌥-click line of a row's menu: Focus (rule 11), or with Solo on,
/// where a plain click already does that, adding to what's out (22c).
struct FocusOrAdd: View {
    @ObservedObject private var prefs = Preferences.shared
    let focus: () -> Void
    let add: () -> Void

    var body: some View {
        if prefs.solo {
            Button("Add to what's out (⌥-click)", action: add)
        } else {
            Button("Focus (⌥-click)", action: focus)
        }
    }
}

struct PairMenu: View {
    @EnvironmentObject var store: DockStore
    let window: WindowItem

    var body: some View {
        let others = store.partners(for: window)
        if !others.isEmpty {
            Menu("Pair with") {
                ForEach(others, id: \.window.id) { o in
                    Button(o.label) { store.pair(window, with: o.window) }
                }
            }
        }
        // Rule 24: the windows there make space for it.
        let into = store.arrangements(for: window)
        if !into.isEmpty {
            Menu("Add to") {
                ForEach(into, id: \.label) { a in
                    Button(a.label) { store.makeSpace(for: window, in: a.target) }
                }
            }
        }
    }
}

/// Rule 10b: the window you were in before this one. Always in the same
/// place at the top; only its name changes.
struct BackRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared

    var body: some View {
        // Always there, so nothing below it moves when there's nowhere to go back to.
        let b = store.backTarget
        RowLabel(
                name: b.map { $0.title.isEmpty || $0.title == $0.app ? "Back to \($0.app)" : "Back to \($0.app) — \($0.title)" } ?? "Back",
                dimmed: true,
                symbol: "arrow.uturn.backward",
                showsIcon: prefs.iconsShown,
                hoverable: b != nil,
                hint: store.showHints ? "`" : nil
            )
            .opacity(b == nil ? 0.5 : 1)
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { store.goBack() }
            })
            .help("Back to the window you were in before (⌥`)")
            .accessibilityAddTraits(.isButton)
            .padding(.bottom, 4)
    }
}

/// Rule 8: a short line saying what the dock just did, with Undo. Shown in
/// its own window beside the dock (`AnswerPanel`).
struct AnswerLine: View {
    @EnvironmentObject var store: DockStore
    @State private var hovering = false
    /// The last answer, kept while the window fades out.
    @State private var last: Answer?

    var body: some View {
        let answer = store.answer ?? last ?? Answer(id: 0, text: "")
        HStack(spacing: 10) {
            Text(answer.text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let action = answer.action {
                Text(action)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(Color.accentColor.opacity(hovering ? 0.2 : 0.12)))
                    .contentShape(Capsule())
                    .onHover { hovering = $0 }
                    .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                        if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { store.undo() }
                    })
                    .help(answer.canUndo ? "Put the windows back as they were (⌘Z)" : action)
                    .accessibilityAddTraits(.isButton)
            }
            if answer.stays {
                WindowButton(symbol: "xmark", label: "Dismiss") { store.dismissAnswer() }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, answer.action != nil ? 6 : 14)
        .frame(height: 32)
        .background(VisualEffectBackground(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .fixedSize()
        .onChange(of: store.answer) { _, new in if let new { last = new } }
        .onAppear { last = store.answer }
    }
}

/// True while icons mode shows the dock cut short to its icons: everything
/// keeps its place and size, and text is hidden.
private struct CompactDockKey: EnvironmentKey { static let defaultValue = false }
/// How much of the card is showing: its full width, or the icon edge when
/// docked as icons. Highlights and pills use it so they end inside the card
/// instead of being cut off at its edge.
private struct VisibleWidthKey: EnvironmentKey { static let defaultValue = DockView.cardWidth }
extension EnvironmentValues {
    var compactDock: Bool {
        get { self[CompactDockKey.self] }
        set { self[CompactDockKey.self] = newValue }
    }
    var dockVisibleWidth: CGFloat {
        get { self[VisibleWidthKey.self] }
        set { self[VisibleWidthKey.self] = newValue }
    }
}

extension View {
    /// A rounded fill behind a row that's `inset` in from each side of the
    /// card: full width normally, ending inside the card when it's cut short.
    func cardFill(_ color: Color, radius: CGFloat, inset: CGFloat, compact: Bool, visible: CGFloat) -> some View {
        background(alignment: .leading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(color)
                .frame(width: compact ? max(visible - inset * 2, 0) : nil)
        }
    }
}

struct Keycap: View {
    let text: String
    /// Letter keys are meant to be read at a glance, so they're darker.
    var prominent = false

    var body: some View {
        Text(text)
            .font(.system(size: prominent ? 11 : 10, weight: prominent ? .semibold : .medium, design: prominent ? .monospaced : .default))
            .foregroundStyle(prominent ? HierarchicalShapeStyle.primary : .tertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .frame(minWidth: prominent ? 18 : 0)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(prominent ? Color.primary.opacity(0.08) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color.primary.opacity(prominent ? 0.2 : 0.15), lineWidth: 0.5))
    }
}

// MARK: Frames and gestures

struct RowFramesKey: PreferenceKey {
    static let defaultValue: [RowKey: CGRect] = [:]
    static func reduce(value: inout [RowKey: CGRect], nextValue: () -> [RowKey: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ReportFrame: ViewModifier {
    let key: RowKey
    func body(content: Content) -> some View {
        content.background(GeometryReader { g in
            Color.clear.preference(key: RowFramesKey.self, value: [key: g.frame(in: .named(DockView.space))])
        })
    }
}

/// Only dock rows report frames. "Open" rows aren't drop targets.
struct OptionalFrame: ViewModifier {
    let key: RowKey?
    func body(content: Content) -> some View {
        if let key { content.modifier(ReportFrame(key: key)) } else { content }
    }
}

/// One gesture for both click and drag, so a short drag never launches an app
/// and a click never starts a drag. Movement under 4 points counts as a click.
struct ClickOrDrag: ViewModifier {
    @EnvironmentObject var store: DockStore
    let payload: DragPayload
    let title: String
    let onClick: () -> Void

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(DockView.space))
                .onChanged { v in
                    // A click on a trackpad, or with pointer smoothing, often
                    // moves a few points: only a clear move starts a drag.
                    let moved = hypot(v.translation.width, v.translation.height) > 8
                    if store.isDragging || moved {
                        store.dragChanged(payload, title: title, at: v.location)
                    }
                }
                .onEnded { v in
                    // Let go about where it started: that was a click after all.
                    let distance = hypot(v.translation.width, v.translation.height)
                    if store.isDragging && distance > 12 {
                        store.dragEnded()
                    } else {
                        if store.isDragging { store.cancelDrag() }
                        onClick()
                    }
                }
        )
    }
}

// MARK: Rows

struct DropLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(Color.accentColor, lineWidth: 1.5).frame(width: 6, height: 6)
            Rectangle().fill(Color.accentColor).frame(height: 2)
        }
        .frame(height: 6)
        .padding(.horizontal, 10)
    }
}

struct RowLabel: View {
    var name: String
    var running = false
    var front = false
    var dimmed = false
    /// Rule 17: the app's count, right after its name.
    var badge: String? = nil
    var icon: NSImage? = nil
    var symbol: String? = nil
    var showsIcon = false
    var folderOpen: Bool? = nil
    var indent = false
    var trailing: String? = nil
    var highlighted = false
    var lineAbove = false
    var lineBelow = false
    var isBeingDragged = false
    var hoverable = true
    /// Letter key shown while ⌥ is held.
    var hint: Character? = nil
    /// Search text to show in bold inside the name.
    var match: String? = nil
    /// Small buttons shown at the end of the row while the pointer is on it.
    var hoverButtons: AnyView? = nil
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact
    @Environment(\.dockVisibleWidth) private var visibleWidth
    /// A folder's heading: shorter and quieter than an app row.
    var header = false
    /// A heading that shows the running bar (a closed folder, 20d).
    var headerMark = false
    /// The symbol turned a quarter: an open folder's chevron.
    var symbolTurned = false
    /// Drawn in the icon's place, instead of `icon` or `symbol`.
    var glyph: AnyView? = nil
    /// Small things right after the name (a folder's tucked-in apps).
    var afterName: AnyView? = nil
    @State private var hovering = false

    private var size: TextSize { prefs.textSize }

    private var nameText: Text {
        guard let m = match?.trimmingCharacters(in: .whitespaces), !m.isEmpty,
              let r = name.range(of: m, options: .caseInsensitive) else { return Text(name) }
        var a = AttributedString(name)
        if let ar = Range<AttributedString.Index>(r, in: a) {
            a[ar].font = .system(size: size.font, weight: .bold)
        }
        return Text(a)
    }

    private var fill: Color {
        if highlighted { return Color.accentColor.opacity(0.18) }
        if front { return Color.primary.opacity(0.08) }
        if hovering && hoverable { return Color.primary.opacity(0.05) }
        return .clear
    }

    var body: some View {
        HStack(spacing: 8) {
            if indent { Color.clear.frame(width: 12, height: 1) }
            if showsIcon {
                Group {
                    if let glyph {
                        glyph
                    } else if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: header ? 9 : 12, weight: header ? .semibold : .regular))
                            .foregroundStyle(header ? .tertiary : .secondary)
                            .rotationEffect(.degrees(symbolTurned ? 90 : 0))
                    }
                }
                .frame(width: size.icon, height: size.icon)
                .opacity(dimmed ? 0.7 : 1)
                // Docked as icons, the count sits on the icon's corner.
                .overlay(alignment: .topTrailing) {
                    if let badge, compact {
                        Text(badge)
                            .font(.system(size: 8, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .frame(minWidth: 12, minHeight: 12)
                            .background(Capsule().fill(Color.red))
                            .offset(x: 5, y: -4)
                    }
                }
            }
            nameText
                .font(.system(size: header ? size.font - 2 : size.font, weight: header || front ? .medium : .regular))
                .foregroundStyle(header || dimmed ? HierarchicalShapeStyle.secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1) // the name first; trailing text gives way
                .opacity(compact ? 0 : 1)
            if let badge, !compact {
                Text("· \(badge)")
                    .font(.system(size: size.font - 1, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let afterName, !compact { afterName }
            Spacer(minLength: 4)
            if compact {
                EmptyView()
            } else if let hint {
                Keycap(text: String(hint).uppercased(), prominent: true)
            } else if hovering && hoverable, let hoverButtons {
                hoverButtons
            }
            if let trailing, !compact {
                Text(trailing)
                    .font(.system(size: size.font - 2).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let open = folderOpen, !compact {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(height: header ? size.row - 6 : size.row)
        .cardFill(fill, radius: 7, inset: 6, compact: compact, visible: visibleWidth)
        .overlay(alignment: .leading) {
            if running && (!header || headerMark) {
                Capsule()
                    .fill(front ? Color.primary : Color.primary.opacity(0.35))
                    .frame(width: 3, height: front ? 14 : 10)
                    .padding(.leading, 3)
            }
        }
        .overlay(alignment: .top) { if lineAbove { DropLine().offset(y: -3) } }
        .overlay(alignment: .bottom) { if lineBelow { DropLine().offset(y: 3) } }
        .padding(.horizontal, 6)
        .opacity(isBeingDragged ? 0.35 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
        .animation(FolderMotion.chevron, value: folderOpen)
        .animation(FolderMotion.chevron, value: symbolTurned)
    }
}

struct AppRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let ref: AppRef
    let entryID: UUID?
    let parentID: UUID?
    let isLastChild: Bool

    /// An app with one window on this desktop has no window row, so its
    /// minimize and close buttons sit on the app's row instead.
    private var soleWindowButtons: AnyView? {
        guard let w = store.soleWindow[ref.key] else { return nil }
        return AnyView(HStack(spacing: 4) {
            if !w.minimized {
                WindowButton(symbol: "minus", label: "Minimize window") { store.minimize(w) }
            }
            WindowButton(symbol: "xmark", label: "Close window") { store.close(w) }
        })
    }

    private var payload: DragPayload { entryID.map { .entry($0) } ?? .app(ref) }

    var body: some View {
        let running = store.isRunning(ref)
        let spot = store.dropSpot
        let below = entryID.map { spot == .after($0) } ?? false
        let belowFolder = isLastChild && parentID.map { spot == .after($0) } ?? false
        // Rule 9a: one mark.
        let mark = RowMark.app(running: running, front: store.isFrontRow(ref),
                               everyWindowAway: store.allMinimizedKeys.contains(ref.key) || store.running[ref.key]?.isHidden == true)
        RowLabel(
            name: ref.name,
            running: running,
            front: mark == .front,
            dimmed: mark == .notRunning || mark == .away,
            badge: store.badges[ref.key],
            icon: prefs.iconsShown ? store.icon(for: ref) : nil,
            showsIcon: prefs.iconsShown,
            indent: false,
            lineAbove: entryID.map { spot == .before($0) } ?? false,
            lineBelow: below || belowFolder,
            isBeingDragged: store.dragPayload == payload,
            hoverable: !store.isDragging,
            hint: store.showHints ? store.hints[.app(ref.key)] : nil,
            hoverButtons: soleWindowButtons
        )
        .modifier(OptionalFrame(key: entryID.map { .row($0) }))
        .modifier(ClickOrDrag(payload: payload, title: ref.name) { store.click(ref, mods: NSEvent.modifierFlags) })
        .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: entryID.map { .before($0) } ?? .end))
        .contextMenu {
            Button(running ? "Show" : "Open") { store.open(ref) }
            FocusOrAdd(focus: { store.focusOn(ref) }, add: { store.open(ref) })
            if running { Button("New window (⌘-click)") { store.newWindow(ref) } }
            if let w = store.soleWindow[ref.key] {
                PairMenu(window: w)
                Button("Later") { store.putLater(w) }
            }
            if running { Button("Quit") { store.quit(ref) } }
            Divider()
            Button("Show in Finder") { store.reveal(ref) }
            if let entryID {
                if parentID != nil { Button("Move out of folder") { store.moveOut(entryID) } }
                Button("Remove from dock") { store.remove(entryID) }
            } else {
                Button("Keep in dock") { store.addToDock(ref) }
            }
            Divider()
            Button("New folder") { store.newFolder() }
            if let entryID {
                Button(parentID == nil ? "Add divider below" : "Add divider below folder") {
                    store.addDivider(after: entryID)
                }
            }
        }
    }
}

/// Windows snapped together, as one card: a heading with a small map of
/// how they're laid out, a title ("Pair", "3 windows"…), then each app on its
/// own row. Clicking the heading shows them all; clicking an app shows them
/// all with that one in front. Docked as icons, the map and the icons stay.
struct SnapGroupCard: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact
    let group: SnapGroup
    /// The open layout this card stands for.
    var layoutEntry: DockEntry? = nil

    private var frontIndex: Int? {
        store.frontMember(of: group)
    }

    var body: some View {
        // Two windows of one app: their titles tell them apart.
        let sameApp = Set(group.members.map(\.app.key)).count < group.members.count
        // Arranged as a saved layout: called by its name.
        let saved = layoutEntry ?? store.layoutShown(by: group)
        let exact = saved.map { store.layoutShown(by: group)?.id == $0.id } ?? false
        let similar = saved == nil ? store.layoutWithSameApps(as: group) : nil
        let grownFrom = saved == nil ? store.layoutGrown(into: group) : nil
        let collapsed = layoutEntry.map { !$0.isOpen } ?? store.isCollapsed(group: group.id)
        let rowID = layoutEntry?.id ?? GroupPlacement.id(group.id)
        let spot = store.dropSpot
        VStack(alignment: .leading, spacing: 1) {
            RowLabel(
                name: saved?.title ?? group.title,
                dimmed: group.minimized,
                showsIcon: prefs.iconsShown,
                highlighted: store.addTarget == (layoutEntry.map { .layout($0.id) } ?? .group(group.id)),
                isBeingDragged: store.dragPayload == .entry(rowID),
                hoverable: !store.isDragging,
                hoverButtons: AnyView(HStack(spacing: 4) {
                    WindowButton(symbol: collapsed ? "chevron.down" : "chevron.up",
                                 label: collapsed ? "Show its windows" : "Fold up") { toggleCollapsed() }
                    if !group.minimized {
                        WindowButton(symbol: "minus", label: "Minimize together") { store.minimize(group) }
                    }
                }),
                header: true,
                glyph: AnyView(LayoutMap(frames: group.members.map(\.frame), highlight: frontIndex,
                                         dimmed: group.minimized))
            )
            .contentShape(Rectangle())
            .modifier(ClickOrDrag(payload: .entry(rowID), title: saved?.title ?? group.title) {
                let mods = NSEvent.modifierFlags
                if let layoutEntry { store.clickLayout(layoutEntry, mods: mods) } else { store.click(group, mods: mods) }
            })
            .help("\(saved?.title ?? group.layout): \(group.names)")
            .accessibilityLabel("\(saved?.title ?? group.layout): \(group.names)")

            if let layoutEntry, store.layoutOffers[layoutEntry.id] != nil {
                OfferRow(layoutID: layoutEntry.id)
            }
            if collapsed {
                EmptyView()
            } else if prefs.arrangementTiles, let tile = DockLayout.tile(group.members.map(\.frame)) {
                cells(tile, sameApp: sameApp)
            } else {
                ForEach(Array(group.members.enumerated()), id: \.element.windowID) { i, m in
                    RowLabel(
                        name: m.app.name,
                        running: true,
                        front: i == frontIndex,
                        dimmed: group.minimized,
                        icon: prefs.iconsShown ? store.icon(for: m.app) : nil,
                        showsIcon: prefs.iconsShown,
                        trailing: sameApp ? store.windowTitle(m.windowID) : nil,
                        hoverable: !store.isDragging
                    )
                    .contentShape(Rectangle())
                    .gesture(tap { click(m) })
                    .help(m.app.name)
                }
            }
        }
        .padding(.bottom, 3)
        .background(alignment: .leading) {
            // Tinted, unlike a folder's grey: these belong together on screen.
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            shape.fill(Color.accentColor.opacity(group.minimized ? 0.04 : 0.08))
                .overlay(shape.strokeBorder(Color.accentColor.opacity(group.minimized ? 0.12 : 0.25), lineWidth: 1))
                .frame(width: compact ? DockPanelController.iconCardWidth - 8 : nil)
                .padding(.horizontal, 4)
        }
        .overlay(alignment: .top) { if spot == .before(rowID) { DropLine().offset(y: -3) } }
        .overlay(alignment: .bottom) { if spot == .after(rowID) { DropLine().offset(y: 3) } }
        .padding(.vertical, 2)
        .contextMenu {
            Button(collapsed ? "Show its windows" : "Fold up") { toggleCollapsed() }
            Button("Show together") { store.reveal(group) }
            FocusOrAdd(focus: { if let layoutEntry { store.focusOn(layoutEntry) } else { store.focusOn(group) } },
                       add: { store.addToWhatsOut(group, layout: layoutEntry) })
            Button("Minimize together") { store.minimize(group) }
            Divider()
            if let grownFrom {
                Button("Add to “\(grownFrom.title)” for now") { store.addToLayout(group, grownFrom.id) }
                Button("Save into “\(grownFrom.title)”") { store.updateLayout(grownFrom.id, from: group) }
            }
            if let similar {
                Button("Update “\(similar.title)” to this arrangement") { store.updateLayout(similar.id, from: group) }
            }
            if let saved {
                if !exact {
                    Button("Update “\(saved.title)” to this arrangement") { store.updateLayout(saved.id, from: group) }
                }
                Button("Rename layout") { store.beginRename(saved.id) }
                Button("Remove layout") { store.remove(saved.id) }
            } else {
                Button("Save as layout…") { store.saveLayout(group) }
            }
            if let layoutEntry {
                Button("Close layout") { store.closeLayout(layoutEntry.id) }
            } else {
                Button("Ungroup") { store.ungroup(group) }
            }
        }
    }

    private func toggleCollapsed() {
        if let layoutEntry { store.toggleCollapsed(layout: layoutEntry.id) } else { store.toggleCollapsed(group: group.id) }
    }

    private func click(_ m: SnapGroup.Member) {
        let mods = NSEvent.modifierFlags
        if let layoutEntry { store.clickLayout(layoutEntry, member: m, mods: mods) } else { store.click(group, member: m, mods: mods) }
    }

    /// Rule 21: the windows as cells, laid out the way they're arranged.
    private func cells(_ tile: DockLayout.Tile, sameApp: Bool) -> some View {
        let line = prefs.textSize.row
        // The card's own side inset; with the cell's padding, the first
        // column's icons sit in the dock's icon column (21e).
        let inset: CGFloat = 8
        return GeometryReader { geo in
            let column = max(geo.size.width - inset * 2, 0) / CGFloat(tile.columns)
            ZStack(alignment: .topLeading) {
                ForEach(Array(group.members.enumerated()), id: \.element.windowID) { i, m in
                    let cell = tile.cells[i]
                    let title = sameApp ? store.windowTitle(m.windowID) : nil
                    TileCell(name: title ?? m.app.name,
                             icon: prefs.iconsShown ? store.icon(for: m.app) : nil,
                             front: i == frontIndex, dimmed: group.minimized, firstColumn: cell.column == 0)
                        .frame(width: max(column * CGFloat(cell.columns) - 2, 0),
                               height: line * CGFloat(cell.rows) - 2)
                        .contentShape(Rectangle())
                        .gesture(tap { click(m) })
                        .help(title.map { "\(m.app.name): \($0)" } ?? m.app.name)
                        .accessibilityLabel(title.map { "\(m.app.name): \($0)" } ?? m.app.name)
                        .accessibilityAddTraits(.isButton)
                        .offset(x: inset + column * CGFloat(cell.column) + 1, y: line * CGFloat(cell.row) + 1)
                }
            }
        }
        .frame(height: line * CGFloat(tile.rows))
    }

    /// Press and release in place, so the first click counts in this panel.
    private func tap(_ action: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0).onEnded { v in
            if hypot(v.translation.width, v.translation.height) < 12 { action() }
        }
    }
}

/// One window in a group or layout card drawn as a tile (rule 21).
struct TileCell: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact
    let name: String
    let icon: NSImage?
    let front: Bool
    let dimmed: Bool
    let firstColumn: Bool
    @State private var hovering = false

    private var fill: Color {
        if front { return Color.primary.opacity(0.13) }
        if hovering && !store.isDragging { return Color.primary.opacity(0.09) }
        return Color.primary.opacity(dimmed ? 0.03 : 0.05)
    }

    var body: some View {
        let size = prefs.textSize
        HStack(spacing: 6) {
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high)
                    .frame(width: size.icon, height: size.icon)
                    .opacity(dimmed ? 0.7 : 1)
            }
            Text(name)
                .font(.system(size: size.font, weight: front ? .medium : .regular))
                .foregroundStyle(dimmed ? HierarchicalShapeStyle.secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(compact ? 0 : 1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill).opacity(compact ? 0 : 1))
        // 21e: narrowed to icons, only the first column shows.
        .opacity(compact && !firstColumn ? 0 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
    }
}

/// The group's windows drawn small, where they are on screen relative to
/// each other. The app in front is filled with the accent colour.
struct LayoutMap: View {
    let frames: [CGRect]
    let highlight: Int?
    let dimmed: Bool

    var body: some View {
        GeometryReader { geo in
            let union = frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
            if union.width > 0, union.height > 0 {
                let scale = min(geo.size.width / union.width, geo.size.height / union.height)
                let ox = (geo.size.width - union.width * scale) / 2
                let oy = (geo.size.height - union.height * scale) / 2
                ZStack(alignment: .topLeading) {
                    ForEach(frames.indices, id: \.self) { i in
                        let f = frames[i]
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(i == highlight ? Color.accentColor : Color.primary.opacity(dimmed ? 0.15 : 0.3))
                            .frame(width: max(f.width * scale - 1.5, 2), height: max(f.height * scale - 1.5, 2))
                            .offset(x: ox + (f.minX - union.minX) * scale, y: oy + (f.minY - union.minY) * scale)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            } else {
                Image(systemName: "rectangle.split.2x1").foregroundStyle(.secondary)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .animation(nil, value: frames)
    }
}

/// Rule 20: a folder is its heading plus its apps on one faint shared
/// background, instead of a folder icon and an indent: every icon stays in
/// the same column.
struct FolderSection: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let folder: DockEntry
    /// How far open it's drawn: 0 closed, 1 open (20k).
    @State private var progress: CGFloat
    /// Whether the rows that are put away while it's closed are built: while
    /// it's open, and until it has finished closing.
    @State private var mounted: Bool

    init(folder: DockEntry) {
        self.folder = folder
        _progress = State(initialValue: folder.isOpen ? 1 : 0)
        _mounted = State(initialValue: folder.isOpen)
    }

    var body: some View {
        // 20e: rows that stay while it's closed.
        let listed = store.listedInClosedFolders
        let rows = folder.children.filter { $0.app != nil && (mounted || DockLayout.staysListed($0, listed: listed)) }
        // The rows that open and close with it, numbered from the top (20k).
        let moving = rows.filter { !DockLayout.staysListed($0, listed: listed) }.map(\.id)
        let anyStay = moving.count < rows.count
        // How much of the background and bottom edge shows.
        let shown = max(progress, anyStay ? 1 : 0)
        VStack(alignment: .leading, spacing: 0) {
            FolderRow(folder: folder)
            if mounted && folder.children.isEmpty {
                emptyRow.padding(.top, 1).modifier(FolderReveal(progress: progress, index: 0, count: 1))
            }
            ForEach(rows) { child in
                if let app = child.app {
                    let stays = DockLayout.staysListed(child, listed: listed)
                    VStack(alignment: .leading, spacing: 1) {
                        AppRow(ref: app, entryID: child.id, parentID: folder.id,
                               isLastChild: child.id == folder.children.last?.id)
                        WindowRows(ref: app, indented: false)
                    }
                    .padding(.top, 1)
                    .modifier(FolderReveal(progress: stays ? 1 : progress,
                                           index: stays ? 0 : moving.firstIndex(of: child.id) ?? 0,
                                           count: stays ? 1 : moving.count))
                }
            }
        }
        .padding(.bottom, 3 * shown)
        .background(alignment: .leading) {
            // 4pt in from the card's sides; ends inside the card when cut short.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035 * shown))
                .frame(width: compact ? DockPanelController.iconCardWidth - 8 : nil)
                .padding(.horizontal, 4)
        }
        .padding(.vertical, 2)
        .onChange(of: folder.isOpen) { _, open in
            let animated = !reduceMotion && store.foldersAnimate && !store.folderChangeUnseen
            let id = folder.id
            if open {
                // Built closed first, then opened on the next turn: a row can
                // only be uncovered from where it has been drawn.
                mounted = true
                let count = max(folder.children.count, 1)
                DispatchQueue.main.async {
                    guard store.isFolderOpen(id) else { return }
                    withAnimation(animated ? FolderMotion.opening(rows: count) : nil) { progress = 1 }
                }
            } else {
                withAnimation(animated ? FolderMotion.closing : nil) { progress = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? FolderMotion.closeTime + 0.05 : 0)) {
                    if !store.isFolderOpen(id) { mounted = false }
                }
            }
        }
    }

    /// 20j: an open folder with nothing in it.
    private var emptyRow: some View {
        Text("Drop apps here")
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .padding(.leading, 18)
            .frame(maxWidth: .infinity, minHeight: prefs.textSize.row, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(store.dropSpot == .into(folder.id) ? Color.accentColor.opacity(0.18) : .clear)
                    .padding(.horizontal, 6)
            )
            .overlay(alignment: .bottom) { if store.dropSpot == .after(folder.id) { DropLine().offset(y: 3) } }
            .modifier(ReportFrame(key: .emptyFolder(folder.id)))
            .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: .into(folder.id)))
    }
}

/// 20k: how a folder opens and closes.
enum FolderMotion {
    /// Quick start, long soft landing, like the dock's own opening. A little
    /// longer for a folder with many rows, so each still has its moment.
    static func opening(rows: Int) -> Animation {
        .timingCurve(0.2, 0.9, 0.25, 1, duration: min(0.2 + 0.012 * Double(rows), 0.32))
    }
    static let closeTime: TimeInterval = 0.18
    static let closing = Animation.timingCurve(0.3, 0, 0.2, 1, duration: closeTime)
    static let chevron = Animation.timingCurve(0.2, 0.9, 0.25, 1, duration: 0.2)
}

/// 20k: uncovers a folder's row from its top edge, as far as the folder's
/// own progress has reached it. The row really is that tall meanwhile, so
/// the rows below, and the dock's height, follow it exactly.
struct FolderReveal: ViewModifier, Animatable {
    var progress: CGFloat
    let index: Int
    let count: Int

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = DockLayout.rowReveal(progress: progress, index: index, count: count)
        RevealLayout(fraction: p) { content.offset(y: -(1 - p) * 5) }
            .clipped()
            .opacity(Double(p))
            .allowsHitTesting(p >= 1)
            .accessibilityHidden(p <= 0)
            // A row still being uncovered isn't a place to drop on yet.
            .transformPreference(RowFramesKey.self) { if p < 1 { $0 = [:] } }
    }
}

/// Gives its one view its full width and `fraction` of its height, placed
/// at the top.
struct RevealLayout: Layout {
    var fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let size = s.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let s = subviews.first else { return }
        s.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct FolderRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let folder: DockEntry

    var body: some View {
        let spot = store.dropSpot
        let hasOpenChildren = folder.isOpen && !folder.children.isEmpty
        // 20d: closed, the heading carries the mark of what's inside.
        let mark = DockLayout.folderMark(folder, running: Set(store.running.keys), front: store.frontKey,
                                         listed: store.listedInClosedFolders)
        let anyClosed = store.entries.contains { $0.isFolder && !$0.isOpen }
        let anyOpen = store.entries.contains { $0.isFolder && $0.isOpen }
        // 20m: running apps not listed as rows, tucked in beside the name.
        let tucked = prefs.iconsShown
            ? DockLayout.tucked(folder, running: Set(store.running.keys), listed: store.listedInClosedFolders) : []
        Group {
            if store.renamingID == folder.id {
                RenameField(initial: folder.title) { store.rename(folder.id, to: $0) }
                    .padding(.leading, prefs.iconsShown ? 42 : 18)
                    .padding(.trailing, 16)
                    .frame(height: prefs.textSize.row - 6)
            } else {
                RowLabel(
                    name: folder.title,
                    running: mark != .plain,
                    front: mark == .front,
                    // The open/closed chevron sits in the icon column; text-only
                    // keeps it at the end of the row instead.
                    symbol: "chevron.right",
                    showsIcon: prefs.iconsShown,
                    folderOpen: prefs.iconsShown ? nil : folder.isOpen,
                    trailing: "\(folder.children.count)",
                    highlighted: spot == .into(folder.id),
                    lineAbove: spot == .before(folder.id),
                    lineBelow: spot == .after(folder.id) && !hasOpenChildren,
                    isBeingDragged: store.dragPayload == .entry(folder.id),
                    hoverable: !store.isDragging,
                    hint: store.showHints ? store.hints[.folder(folder.id)] : nil,
                    header: true,
                    headerMark: true,
                    symbolTurned: folder.isOpen,
                    afterName: tucked.isEmpty ? nil : AnyView(TuckedApps(apps: tucked))
                )
                .modifier(ClickOrDrag(payload: .entry(folder.id), title: folder.title) { store.toggle(folder.id) })
            }
        }
        .modifier(ReportFrame(key: .row(folder.id)))
        .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: .into(folder.id)))
        .contextMenu {
            Button("Rename") { store.beginRename(folder.id) }
            Button("Remove folder, keep apps") { store.remove(folder.id) }
            Divider()
            // 20h. With one folder open at a time, there's no opening them all.
            if anyClosed && !prefs.oneFolderOpen { Button("Open all folders") { store.setAllFolders(open: true) } }
            if anyOpen { Button("Close all folders") { store.setAllFolders(open: false) } }
            if anyOpen || (anyClosed && !prefs.oneFolderOpen) { Divider() }
            Button("New folder") { store.newFolder() }
            Button("Add divider below") { store.addDivider(after: folder.id) }
        }
    }
}

/// 4h: a window snapped in beside an open layout, offered to it.
struct OfferRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.compactDock) private var compact
    let layoutID: UUID

    var body: some View {
        // Docked as icons it keeps its room, unseen, so the card opens over the strip exactly.
        do {
            let names = store.offerNames(layoutID)
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                    .frame(width: prefs.textSize.icon)
                Text(names.isEmpty ? "Add this window?" : "Add \(names)?")
                    .font(.system(size: prefs.textSize.font - 1))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                chip("Add", prominent: true) { store.acceptOffer(layoutID) }
                chip("Not now", prominent: false) { store.declineOffer(layoutID) }
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .frame(height: prefs.textSize.row - 4)
            .opacity(compact ? 0 : 1)
            .allowsHitTesting(!compact)
        }
    }

    private func chip(_ title: String, prominent: Bool, _ action: @escaping () -> Void) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(prominent ? Color.white : Color.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(prominent ? Color.accentColor : Color.primary.opacity(0.08)))
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 6 { action() }
            })
    }
}

/// 20m: a closed folder's other running apps, as small icons beside its
/// name. A click on one brings that app forward.
struct TuckedApps: View {
    @EnvironmentObject var store: DockStore
    let apps: [AppRef]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(apps.prefix(4), id: \.key) { app in
                Image(nsImage: store.icon(for: app))
                    .resizable().interpolation(.high)
                    .frame(width: 13, height: 13)
                    .opacity(0.85)
                    .contentShape(Rectangle())
                    // Its own press and release, which wins over the heading's.
                    .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                        if hypot(v.translation.width, v.translation.height) < 6 {
                            store.click(app, mods: NSEvent.modifierFlags)
                        }
                    })
                    .help(app.name)
            }
            if apps.count > 4 {
                Text("+\(apps.count - 4)")
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 2)
    }
}

/// A saved layout: its name beside a small map of where its windows go.
/// Click to put the windows there and bring them forward together.
struct LayoutRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let entry: DockEntry
    var selected = false
    /// In search results: no dragging, renaming or dropping.
    var inResults = false
    /// On the shelf: can be dragged out, but isn't a place to drop.
    var inShelf = false

    var body: some View {
        let spot = store.dropSpot
        let slots = entry.layout?.slots ?? []
        Group {
            if store.renamingID == entry.id && !inResults {
                RenameField(initial: entry.title, placeholder: "Layout name") { store.rename(entry.id, to: $0) }
                    .padding(.leading, prefs.iconsShown ? 42 : 18)
                    .padding(.trailing, 16)
                    .frame(height: prefs.textSize.row - 6)
            } else {
                RowLabel(
                    name: entry.title,
                    running: store.layoutCards[entry.id] != nil,
                    showsIcon: prefs.iconsShown,
                    highlighted: selected,
                    lineAbove: !inResults && !inShelf && spot == .before(entry.id),
                    lineBelow: !inResults && !inShelf && spot == .after(entry.id),
                    isBeingDragged: !inResults && store.dragPayload == .entry(entry.id),
                    hoverable: !store.isDragging,
                    hint: store.showHints && !inResults && !inShelf ? store.hints[.layout(entry.id)] : nil,
                    match: inResults ? store.query : nil,
                    glyph: AnyView(LayoutMap(frames: slots.map(\.frame), highlight: nil, dimmed: false))
                )
                .modifier(ClickOrDrag(payload: .entry(entry.id), title: entry.title) {
                    store.clickLayout(entry, mods: NSEvent.modifierFlags)
                    if inResults { store.query = "" }
                })
                .help(LayoutRow.apps(slots))
                .accessibilityLabel("Layout \(entry.title): \(LayoutRow.apps(slots))")
            }
        }
        .modifier(OptionalFrame(key: inShelf ? nil : .row(entry.id)))
        .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: inShelf ? .end : .before(entry.id)))
        .contextMenu {
            Button("Open layout") { store.openLayout(entry) }
            FocusOrAdd(focus: { store.focusOn(entry) }, add: { store.openLayout(entry) })
            if let g = store.groupWithSameApps(as: entry), store.layoutShown(by: g)?.id != entry.id {
                Button("Update to the current arrangement") { store.updateLayout(entry.id, from: g) }
            }
            Button("Rename") { store.beginRename(entry.id) }
            Button("Remove layout") { store.remove(entry.id) }
            Divider()
            Button("New folder") { store.newFolder() }
            Button("Add divider below") { store.addDivider(after: entry.id) }
        }
    }

    static func apps(_ slots: [SavedLayout.Slot]) -> String {
        Layouts.suggestedName(slots.map(\.app)).replacingOccurrences(of: " + ", with: ", ")
    }
}

/// An app's windows on this Space, listed under it when it has two or more.
/// Lighter and indented under the app's name; click one to bring it forward.
struct WindowRows: View {
    @EnvironmentObject var store: DockStore
    @Environment(\.compactDock) private var compact
    let ref: AppRef
    let indented: Bool

    var body: some View {
        if let windows = store.windowsByApp[ref.key] {
            ForEach(windows) { w in
                WindowRow(window: w, indented: indented)
                    // Narrowed to icons: a faint mark per window, same height.
                    .opacity(compact ? 0 : 1)
            }
        }
    }
}

struct WindowRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let window: WindowItem
    let indented: Bool
    @State private var hovering = false

    /// Lines up with the app's name above, then steps in a little further.
    private var leading: CGFloat {
        12 + (indented ? 20 : 0) + (prefs.iconsShown ? prefs.textSize.icon + 8 : 0) + 10
    }

    var body: some View {
        // Rule 9b: one mark. In front: a dot. Put away: dimmed, with a dash.
        let mark = RowMark.window(minimized: window.minimized, hidden: store.isAway(window) && !window.minimized,
                                  front: store.frontWindow == window.id)
        let away = mark == .away
        let front = mark == .front
        HStack(spacing: 6) {
            Text(window.title)
                .font(.system(size: prefs.textSize.font - 1, weight: front ? .medium : .regular))
                .foregroundStyle(hovering || front ? HierarchicalShapeStyle.primary : away ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if hovering && !store.isDragging {
                // Shown only under the pointer, so the list stays quiet.
                if !window.minimized {
                    WindowButton(symbol: "minus", label: "Minimize") { store.minimize(window) }
                }
                WindowButton(symbol: "xmark", label: "Close") { store.close(window) }
            } else if away {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .help("Put away: click to bring it back")
            }
        }
        .overlay(alignment: .leading) {
            if front {
                Circle().fill(Color.primary).frame(width: 5, height: 5)
                    .offset(x: -10)
                    .help("In front")
            }
        }
        .padding(.leading, leading)
        .padding(.trailing, hovering ? 4 : 10)
        .frame(height: prefs.textSize.row - 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering && !store.isDragging ? Color.primary.opacity(0.05) : .clear)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Press-and-release, so the first click counts (see DesktopFooter).
        // Press-and-release is a click; a clear pull drags the window onto a
        // group or layout, which makes space for it (rule 24).
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(DockView.space))
            .onChanged { v in
                if store.windowDragging || hypot(v.translation.width, v.translation.height) > 10 {
                    store.windowDragChanged(window, at: v.location)
                }
            }
            .onEnded { v in
                let moved = hypot(v.translation.width, v.translation.height)
                if store.windowDragging && moved > 12 {
                    store.windowDragEnded(window)
                } else {
                    store.cancelWindowDrag()
                    if moved < 6 { store.click(window, mods: NSEvent.modifierFlags) }
                }
            })
        .contextMenu {
            Button("Show") { store.focus(window) }
            FocusOrAdd(focus: { store.focusOn(window) }, add: { store.focus(window) })
            PairMenu(window: window)
            Button("Later") { store.putLater(window) }
            Divider()
            if !window.minimized { Button("Minimize") { store.minimize(window) } }
            Button("Close") { store.close(window) }
        }
        .help(window.title)
    }
}

/// A window under its app in the switcher. Same height as the dock's window
/// rows, so the switcher's size can be worked out before it's drawn.
struct SwitcherWindowRow: View {
    @ObservedObject private var prefs = Preferences.shared
    let window: WindowItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(window.title)
                .font(.system(size: prefs.textSize.font - 1))
                .foregroundStyle(selected ? HierarchicalShapeStyle.primary : window.minimized ? .tertiary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if window.minimized {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 12 + (prefs.iconsShown ? prefs.textSize.icon + 8 : 0) + 10)
        .padding(.trailing, 10)
        .frame(height: prefs.textSize.row - 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.18) : .clear))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
}

/// A small round button on a window row (minimize, close).
struct WindowButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(hovering ? HierarchicalShapeStyle.primary : .secondary)
            .frame(width: 16, height: 16)
            .background(Circle().fill(Color.primary.opacity(hovering ? 0.14 : 0.07)))
            .contentShape(Circle())
            .onHover { hovering = $0 }
            // Its own press-and-release, which wins over the row's: a click
            // here never also brings the window forward.
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { action() }
            })
            .help(label)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
    }
}

/// A thin line between groups of apps. With a label, it reads as a section heading.
struct DividerRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let divider: DockEntry
    @Environment(\.compactDock) private var compact

    var body: some View {
        let spot = store.dropSpot
        let label = divider.folderName
        Group {
            if store.renamingID == divider.id {
                RenameField(initial: label ?? "", placeholder: "Label") { store.rename(divider.id, to: $0) }
                    .padding(.leading, 18)
                    .padding(.trailing, 16)
                    .frame(height: prefs.textSize.row)
            } else {
                HStack(spacing: 8) {
                    if let label {
                        Text(label)
                            .font(.system(size: prefs.textSize.font - 2, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .opacity(compact ? 0 : 1)
                    }
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 1)
                }
                .padding(.leading, 18)
                .padding(.trailing, 16)
                .frame(maxWidth: .infinity)
                .frame(height: label == nil ? 13 : prefs.textSize.row - 4)
                .contentShape(Rectangle())
                .overlay(alignment: .top) { if spot == .before(divider.id) { DropLine().offset(y: -3) } }
                .overlay(alignment: .bottom) { if spot == .after(divider.id) { DropLine().offset(y: 3) } }
                .opacity(store.dragPayload == .entry(divider.id) ? 0.35 : 1)
                .modifier(ClickOrDrag(payload: .entry(divider.id), title: label ?? "Divider") {})
            }
        }
        .modifier(ReportFrame(key: .row(divider.id)))
        .onDrop(of: [.fileURL], delegate: FinderDrop(store: store, spot: .before(divider.id)))
        .contextMenu {
            Button(label == nil ? "Add label" : "Rename label") { store.beginRename(divider.id) }
            if label != nil { Button("Remove label") { store.rename(divider.id, to: "") } }
            Button("Remove divider") { store.remove(divider.id) }
        }
    }
}

struct ResultRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let ref: AppRef
    let selected: Bool

    var body: some View {
        let inDock = store.isInDock(ref)
        RowLabel(
            name: ref.name,
            running: store.isRunning(ref),
            front: store.isFront(ref),
            icon: prefs.iconsShown ? store.icon(for: ref) : nil,
            showsIcon: prefs.iconsShown,
            trailing: store.folderName(of: ref),
            highlighted: selected,
            match: store.query
        )
        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
            if abs(v.translation.width) < 6, abs(v.translation.height) < 6 { store.pickApp(ref) }
        })
        .contextMenu {
            Button("Open") { store.open(ref) }
            if !inDock { Button("Keep in dock") { store.addToDock(ref) } }
            Button("Show in Finder") { store.reveal(ref) }
        }
    }
}

/// Rule 13a: a window found by its title, with its app's name.
struct WindowResultRow: View {
    @EnvironmentObject var store: DockStore
    @ObservedObject private var prefs = Preferences.shared
    let window: WindowItem
    let selected: Bool

    var body: some View {
        let app = NSRunningApplication(processIdentifier: window.pid)
        RowLabel(
            name: window.title,
            dimmed: store.isAway(window),
            icon: prefs.iconsShown ? app?.icon : nil,
            showsIcon: prefs.iconsShown,
            trailing: app?.localizedName,
            highlighted: selected,
            match: store.query
        )
        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
            if abs(v.translation.width) < 6, abs(v.translation.height) < 6 {
                store.pickWindow(window)
                store.query = ""
            }
        })
    }
}

struct RenameField: View {
    @State private var text: String
    let commit: (String) -> Void
    @FocusState private var focused: Bool

    private let placeholder: String

    init(initial: String, placeholder: String = "Folder name", commit: @escaping (String) -> Void) {
        _text = State(initialValue: initial)
        self.placeholder = placeholder
        self.commit = commit
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($focused)
            .onSubmit { commit(text) }
            .onAppear {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    focused = true
                }
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit(text) }
            }
    }
}

// MARK: Apps dragged in from Finder

/// Only for `.app` files dragged from Finder. Reordering inside the dock uses
/// `ClickOrDrag` instead, which tracks the pointer directly.
@MainActor
struct FinderDrop: DropDelegate {
    let store: DockStore
    let spot: DropSpot

    private func resolved(_ info: DropInfo) -> DropSpot {
        if case .into(let id) = spot, info.location.y < 7 { return .before(id) }
        return spot
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) { store.dropSpot = resolved(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let s = resolved(info)
        if store.dropSpot != s { store.dropSpot = s }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if store.dropSpot == resolved(info) { store.dropSpot = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let target = resolved(info)
        store.dropSpot = nil
        let store = self.store
        for provider in info.itemProviders(for: [.fileURL]) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.pathExtension == "app" else { return }
                let ref = AppRef(path: url.path, name: AppRef.displayName(url.path))
                Task { @MainActor in store.drop(.app(ref), at: target) }
            }
        }
        return true
    }
}

// MARK: Background

/// Translucent blur behind the card, rounded on all corners.
struct VisualEffectBackground: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.maskImage = Self.mask(radius: cornerRadius)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}

    static func mask(radius r: CGFloat) -> NSImage {
        let size = NSSize(width: r * 2 + 1, height: r * 2 + 1)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}
