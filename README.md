# Vertical Dock

A text-first dock for macOS on the left or right edge of the screen: apps and their
windows as readable rows, each with a letter.

- `docs/BEHAVIOUR.md`: what it does and why it's built the way it is.
- `scripts/test.sh`: checks the rules (no window opens, nothing is touched).
- `scripts/run.sh`: builds and opens `dist/VerticalDock.app`.
- `scripts/install.sh`: checks, builds, installs to `/Applications`.
- `scripts/smoke.sh`: drives the installed dock for real with a scratch
  TextEdit window (pick, minimize, Back, tiling, layouts, switcher, search)
  and puts your settings back. `--crash` also kills the dock hard and checks
  that the macOS Dock and ⌘Tab are given back; `--only "Splits,Search"` runs
  just those parts.

Needs only the Swift toolchain (Command Line Tools are enough; no Xcode
project, no test framework).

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
| `Sources/VerticalDock/RedButton.swift` | Noticing an app's last window being closed. |
| `Sources/VerticalDock/HotKeys.swift` | Keys that work in any app. |

## Checking the running app from Terminal

```
defaults write dev.osama.verticaldock v2.debug -bool true   # then relaunch
VerticalDock --ctl dump        # writes ~/Library/Caches/VerticalDock-dump.txt
VerticalDock --ctl open | close | search | pick:<row id> | click:<row id> | pointer:x,y
```
