# Working on WrightDock

Needs only the Swift toolchain: Command Line Tools are enough. There's no Xcode
project and no test framework.

- `scripts/test.sh`: checks the rules (no window opens, nothing is touched).
- `scripts/run.sh`: builds and opens `dist/WrightDock.app`.
- `scripts/install.sh`: checks, builds, installs to `/Applications`.
- `scripts/smoke.sh`: drives the running dock for real with a scratch
  TextEdit window (pick, minimize, Back, tiling, layouts, switcher, search)
  and puts your settings back. `--crash` also kills the dock hard and checks
  that the macOS Dock and ⌘Tab are given back; `--only "Splits,Search"` runs
  just those parts.
- `scripts/film/`: films the README's pictures again, for real. `film.sh up`
  hides your apps and makes a temporary display with its own windows and its own
  copy of the dock; `takes.sh solo splits places search snap switcher settings hero
  stills` records, with the pointer moving by itself; `film.sh down` puts
  everything back; `cut.sh` makes the files in `docs/images`. Look at every one
  before you commit it: it's your screen. Needs ffmpeg, an installed copy that's
  allowed Accessibility, and Screen Recording for your terminal.

`docs/BEHAVIOUR.md` says exactly how everything behaves and why. A change to
behaviour changes that file first, and gets a check in `Sources/DockChecks` if
it can be decided without macOS.

macOS ties the Accessibility permission to who signed the app. Without a
signing certificate of your own, it asks again after every build.

## Where things are

The app was first called Vertical Dock. Its bundle id (`dev.osama.verticaldock`)
and its folder in Application Support still say so, so nothing anyone set up is
lost.

| Where | What |
|---|---|
| `Sources/DockCore` | Rows, marks, letters, search, splits, tiles, when an app quits with its last window, the dock file. No macOS calls. |
| `Sources/DockChecks` | The checks for DockCore. |
| `Sources/WrightDock/Scanner.swift`, `AX.swift`, `Spaces.swift` | Reading macOS and acting on windows, off the main thread. |
| `Sources/WrightDock/Store.swift` | What a click does. |
| `Sources/WrightDock/DockController.swift`, `DockListView.swift` | The window and the drawn rows. |
| `Sources/WrightDock/SystemDock.swift` | Hiding the macOS Dock and putting it back. |
| `Sources/WrightDock/StripShield.swift` | Keeps the macOS Dock under the strip from showing its own names. |
| `Sources/WrightDock/Placer.swift`, `Snapper.swift`, `Handles.swift` | Putting windows in places; dragging them, with outlines of what would change; the bars between panes. |
| `Sources/WrightDock/RedButton.swift`, `GreenButton.swift` | Answering a window's red and green buttons. |
| `Sources/WrightDock/Switcher.swift` | The held-key app switcher. |
| `Sources/WrightDock/MenuBar.swift` | The menu bar icon and its menu. |
| `Sources/DockCore/BrandMark.swift` | The mark the app icon and menu bar icon are drawn from (`scripts/make-icon.sh`). |
| `Sources/WrightDock/Settings.swift`, `SettingsWindow.swift` | Your choices and the window for them. |
| `Sources/WrightDock/HotKeys.swift` | Keys that work in any app. |
| `Sources/WrightDock/Updates.swift`, `Links.swift` | New versions, and where things are on the web. |
| `Sources/WrightDock/Home.swift` | Where settings and data are kept, and which apps are listed; the filmed copy has its own. |
| `Sources/WrightDock/Demo.swift` | What `scripts/check-update.sh` runs. Not in the app people get. |

## Looking into the running app

```
defaults write dev.osama.verticaldock v2.debug -bool true   # then relaunch
WrightDock --ctl dump        # writes ~/Library/Caches/WrightDock-dump.txt
WrightDock --ctl open | close | search | pick:<row id> | click:<row id> | pointer:x,y
```

## Making a release

For whoever holds the keys. On that Mac, once: `scripts/setup-signing.sh`, and
`scripts/setup-signing.sh --backup <folder>` to keep a copy somewhere safe.

1. Write what's new in `CHANGELOG.md`, under `## Unreleased`.
2. Commit, on `main`.
3. `scripts/release.sh 2.1.0`

That checks, builds, signs, tags, pushes and publishes. Copies out there find
the new version within a day. `--dry-run` stops before anything leaves the
Mac, and `scripts/check-update.sh` checks that updating itself works.
