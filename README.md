# Vertical Dock

A text-first dock for macOS on the left or right edge of the screen: apps and their
windows as readable rows, each with a letter.

## What it does

- **Running apps on top, your list below**, with folders, dividers and kept
  files. Type to search, or hold ⌥ and press a row's letter.
- **Solo**: what you pick is what's on screen; everything else is hidden.
- **Splits and layouts**: windows tiled together that come back as they were.
- **Window arranging**: halves, quarters and thirds by dragging, keys or menu.
- **Switching**: the dock as your ⌥Tab or ⌘Tab, and ⌥\` to go back.
- **Window buttons**, each a setting: the red one can quit an app with its
  last window, the green one can fill the screen without a new desktop.
- Can hide the macOS Dock, and puts it back when it quits.

It needs Accessibility to list and move windows, and asks for nothing else.
`docs/BEHAVIOUR.md` says exactly how everything behaves and why.

## Building

Needs only the Swift toolchain (Command Line Tools are enough; no Xcode
project, no test framework).

- `scripts/test.sh`: checks the rules (no window opens, nothing is touched).
- `scripts/run.sh`: builds and opens `dist/VerticalDock.app`.
- `scripts/install.sh`: checks, builds, installs to `/Applications`.
- `scripts/smoke.sh`: drives the running dock for real with a scratch
  TextEdit window (pick, minimize, Back, tiling, layouts, switcher, search)
  and puts your settings back. `--crash` also kills the dock hard and checks
  that the macOS Dock and ⌘Tab are given back; `--only "Splits,Search"` runs
  just those parts.

## Layout

| Where | What |
|---|---|
| `Sources/DockCore` | Rows, marks, letters, search, splits, when an app quits with its last window, the dock file. No macOS calls. |
| `Sources/DockChecks` | The checks for DockCore. |
| `Sources/VerticalDock/Scanner.swift`, `AX.swift`, `Spaces.swift` | Reading macOS and acting on windows, off the main thread. |
| `Sources/VerticalDock/Store.swift` | What a click does. |
| `Sources/VerticalDock/DockController.swift`, `DockListView.swift` | The window and the drawn rows. |
| `Sources/VerticalDock/SystemDock.swift` | Hiding the macOS Dock and putting it back. |
| `Sources/VerticalDock/StripShield.swift` | Keeps the macOS Dock under the strip from showing its own names. |
| `Sources/VerticalDock/Placer.swift`, `Snapper.swift`, `Handles.swift` | Putting windows in places; dragging them, with outlines of what would change; the bars between panes. |
| `Sources/VerticalDock/RedButton.swift`, `GreenButton.swift` | Answering a window's red and green buttons. |
| `Sources/VerticalDock/Switcher.swift` | The held-key app switcher. |
| `Sources/VerticalDock/Settings.swift`, `SettingsWindow.swift` | Your choices and the window for them. |
| `Sources/VerticalDock/HotKeys.swift` | Keys that work in any app. |

## Checking the running app from Terminal

```
defaults write dev.osama.verticaldock v2.debug -bool true   # then relaunch
VerticalDock --ctl dump        # writes ~/Library/Caches/VerticalDock-dump.txt
VerticalDock --ctl open | close | search | pick:<row id> | click:<row id> | pointer:x,y
```
