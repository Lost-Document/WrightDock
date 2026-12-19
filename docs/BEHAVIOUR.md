# How Vertical Dock behaves

This is the source of truth: a change to behaviour changes this file first.

## What it's for

Reach apps and windows by reading and pressing keys, not by recognising
icons. Every row has a name, every row has a letter, and a click never
surprises you.

It's also a simple stage manager. With Solo, what you pick is what's on
screen; apps you bring out together come back together; windows put in a
half make room for each other. So the dock is laid out by what's going on:
what's running is at the top, brightest where it's on screen, and what you
could start is below.

## How it's built, and why

An earlier version was hard to trust for three reasons. Each has one answer here.

| Trouble before | Now |
|---|---|
| The dock guessed. Groups were inferred from where windows sat, and Solo, grouping and smooth motion each ran on its own timer, guessing when windows had stopped moving. | The dock only reports what macOS says and does what you ask. Nothing is inferred, and nothing waits a fixed time for something else to finish: Solo acts when the picked app has really come forward. |
| The dock was drawn with SwiftUI in a background panel, which loses clicks and stalls redraws there. About fifteen workarounds. | The dock is one AppKit view that draws its rows and takes plain mouse events. Settings, an ordinary window, is still SwiftUI. |
| One 2,900-line class held everything. | State flows one way: `Scanner` reads macOS → `SystemState` → `Compose.rows` → `DockListView` draws. What shows where is decided in `DockCore`, which touches no macOS API and is checked by `scripts/test.sh`. |

Calls to other apps (Accessibility) never run on the main thread, so a
frozen app can't freeze the dock.

## Rules

### 1. The list

- 1a. Top to bottom: **the running apps**, under no heading; then **Apps**,
  your list of what isn't running (apps, folders, dividers, saved sets, kept
  files) in the order you put it; then **Show desktop**; then **Trash**.
- 1b. An app moves up when it starts and back to its place in your list when
  it quits. One that isn't in your list just goes.
- 1b½. Running apps keep their order: the one you gave them by dragging;
  else those from your list in its order, then the rest as they started.
  Nothing reorders by use. Apps of a set (4e) sit together.
- 1c. An app with two or more windows on this desktop lists them under it,
  oldest first. With one window, the app's row stands for that window.
- 1d. **A folder is a shelf of things to start.** Closed, it's one row with
  a count of what it can start. Open, those hang under it from a thin line.
  A folder's apps that are running are up with the running apps, so nothing
  that's open is ever inside a closed folder.
- 1d½. A divider with nothing left on one side of it isn't drawn.
- 1e. Windows are the ones on the desktop (Space) in front, plus minimized
  ones that were minimized from it.
- 1f. Opening the dock never moves a row: the icon strip is the open dock cut
  narrower.

- 1h. Two copies of one app running share one row, with all their windows.
- 1g. **Rows stay put while the pointer is on the dock.** A window opening
  or closing, an app starting or quitting: none of it adds, removes or moves
  a row under your pointer. Marks still change. What waited lands when the
  pointer leaves. For a couple of seconds after you click or press a key in
  the dock, changes land at once, so what you did shows.

### 2. One mark per row

- 2a. An app is in one of three states, brightest first. **On screen**: a
  bar, a full-strength name and a faint fill; the one in front has a tall
  bar, a stronger fill and a heavier name. **Running, not on screen**
  (hidden, every window minimized, or no window): a short dim bar and a
  softer name. **Not running**: no bar; these are only ever under Apps.
- 2b. Window: in front has a filled dot; put away has a ring; otherwise a
  small dot. On the strip the dots are all you see of windows, and they're
  still clickable.
- 2c. A count on the app's macOS Dock icon (unread mail) shows as a red pill
  after its name, and a red dot on its icon in the strip.

### 3. Clicks

- 3a. A click on an app brings it forward as it is. Hidden, it's shown. With
  every window minimized, the first one comes out. Not running, it starts.
  With no window anywhere, it's asked for one.
- 3b. A click on a window brings that window forward, out of the Dock first
  if it's there. Only that window is raised.
- 3c. With **Click again puts it away**: clicking the app in front hides it;
  clicking the window in front minimizes it.
- 3d. ⌘-click an app: a new window (the app's own ⌘N, or "New Window").
- 3e. A window row shows minimize and close buttons under the pointer. Close
  presses the window's own close button, so the app can still ask to save.
- 3g. An app you just started shows as running at once, before macOS says
  it is, so the click is answered.
- 3h. Messages ("Mail has no New Window command") show for a few seconds in
  a small bubble beside the dock's foot, whether it's open or only the strip.
- 3f. One click is always enough, whether or not the dock has the keyboard.

### 4. Solo

- 4a. A setting, off by default. On, picking an app or window hides every
  other app, once the pick is really in front. So the desktop never shows
  empty, and a slow launch can't clear your screen early.
- 4b. ⌥-click (or Show in the right-click menu) adds: the pick comes out and
  nothing is hidden.
- 4c. Others are hidden, not minimized: it's instant, there's no animation
  to sit through, and a click on a hidden app brings all of it back.
- 4d. Only a pick in the dock hides anything. Windows that come out some
  other way stay until the next pick.
- 4e. **Sets.** Apps you bring out together come back together. ⌥-click
  adds an app to the one in front, and from then on the two are a set:
  picking either shows both and hides the rest, each window where it was
  left (hiding never moves a window). A third app joins the same way.
  With **Put a new set side by side**, a setting that's on to begin with,
  the first two are placed left and right as the second joins, once both
  are out; after that they come back wherever you leave them.
  Side by Side and opening a layout make sets too.
- 4f. Only what you ask for makes a set. An app that turns up by itself (a
  link opening the browser) joins nothing, and is hidden at the next pick.
- 4g. **A set shows in the dock.** Its running apps sit together and share
  one outline, darker while they're what's out. An app whose set isn't all
  there beside it (one of them isn't running) says who it comes with after
  its name: "+ Mail", or "+2".
- 4h. An app is in one set. It leaves when you put it away yourself (⌘H,
  Hide, or a click on it while it's in front), when it's added to another
  set, or with **Show Alone** in its right-click menu. A set of one is no
  set. Quitting an app doesn't take it out, and sets are kept between runs;
  an app in a set that isn't running is not started.
- 4j. Dragging an app's row onto the middle of another app's row makes the
  two a set and brings them out. (Dropped between rows, it moves, as ever.)
- 4k. **Keep Set in Dock…**, in the menu of an app that's in a set, saves
  the set as a row with a name: a layout (W2), made of the set's windows as
  they are now. Under Solo a layout is a set with a name:
  - its row is marked in front while its apps are what's out;
  - picking it while its apps are running and still a set brings them back
    as you left them, and nothing is moved;
  - otherwise it opens as saved: apps are started, windows placed;
  - **Put Windows Back in Place** in its menu always does the latter.
- 4l. **Start a set's apps that aren't running**, a setting, off to begin
  with: a pick also opens the set's other apps, behind the one picked.
- 4m. Back (7½) goes to what was out before, not to another app of the set
  that's out now. Back again returns to the set, on the app you left it on.
- 4i. **Solo** is also in the dock's right-click menu, to switch it on and
  off without opening Settings.

### 5. Show desktop

- 5a. Hides every app. The row becomes **Bring windows back**, which shows
  them again with the same app in front.
- 5b. Picking something else, or one of those apps being shown again some
  other way, ends that offer.
- 5c. **Trash**: a click opens it in Finder. Files dropped on it go to the
  Trash (Put Back still works).

### 6. Opening and closing

- 6a. **Icon strip**: a column of icons always on screen; pointing at it
  opens the dock. **Hidden**: nothing until the pointer rests on the screen's
  left edge. **Always open**.
- 6a½. **Open when pointed at**, a setting for the icon strip, on to begin
  with. Off, the strip stays a column of icons under the pointer: clicks,
  drags and right-clicks work on it as it is, and ⌥Space, the switcher and
  ⌥ letters still open the dock.
- 6b. The pointer has to stay a tenth of a second, so passing by doesn't
  open it. Dragging a window past doesn't either.
- 6c. It closes a quarter second after the pointer leaves. Never while a
  menu is open, a row is being dragged, or a mouse button is down.
- 6d. Opened with ⌥Space, it stays until Escape, a pick, a click elsewhere,
  or the pointer has come and gone.
- 6e. Dragging an app from Finder onto the strip opens it.
- 6f. **Folders and files** can be kept in the dock beside the apps: drop
  one from Finder anywhere that isn't an app's row (dropped on an app, it
  opens in that app), or right-click, **Add Folder or File from Finder…**.
  Clicking one opens it as Finder would. It moves, goes in folders, gets a
  letter and is found by search like any row.

### 6½. Look

- L1. Text size, row spacing (Compact, Regular, Roomy) and the open dock's
  width (Narrow, Regular, Wide) are separate settings.
- L0. **Screen edge**, Left or Right. The macOS Dock, when it's held aside,
  moves to the same edge, so the strip's space is kept there.
- L2. **See-through background**, off to begin with: the desktop shows
  faintly through the dock, like a Finder sidebar.

### 7. Keys

- 7a. ⌥Space opens the dock with the keyboard in the search field. Again
  closes it.
- 7b. Typing searches every installed app, then windows by title. Running
  apps come first among equal matches.
- 7c. ↑ ↓ move through rows (with or without a search), Return picks,
  Escape clears the search and then closes.
- 7d. While ⌥ is held, every row shows a letter; ⌥ and the letter picks it.
  A row keeps its letter for as long as it exists.
- 7e. Closing by keyboard gives the keyboard back to the window that had it.

### 7½. Back and the switcher

- B1. **Back**, a setting. ⌥\` (or the Back row at the top) returns to the
  window you were in before, minimized or not; again flips back, so two
  windows can be flipped between. A window counts once it has been in front
  for a second, so passing through one doesn't. The row is always there
  while Back is on ("Back", faint, when there's nowhere to go), so it never
  pushes the rows down. Off, ⌥\` types as usual.
- B2. **The switcher**, a setting: Off, ⌥Tab or ⌘Tab. Hold the key and Tab:
  the dock opens on your running apps, most recently used first, each with
  its windows, starting on the app you were in before. Tab and ⇧Tab (or ← →)
  step apps, ↑ ↓ step every row, Q quits, H hides, Escape cancels. Letting go
  picks. A quick tap switches without the dock opening at all.
- B2½. Under Solo the switcher goes set by set: a set's apps are listed
  together, outlined as in the dock, where its most recently used app is,
  and it starts on the first app that isn't out with the one in front. So
  one press changes what's out, as Back does (4m). The apps of the set
  you're in are still there to step to.
- B3. Its rows don't change while it's up. The dock never takes the
  keyboard for it: the app you're in keeps it until you let go.
- B4. ⌘Tab replaces macOS's own only once the dock's is in place, and macOS's
  is given back when Vertical Dock quits or crashes (a watchdog). If another
  app holds the key, Settings says so.
- B5. Solo applies to Back and switcher picks as to any other. "Click again
  puts it away" doesn't: a switcher pick or a search result only ever brings
  forward, so landing on the app you're already in changes nothing.
- B6. A click on a row while the switcher is up is the pick; letting go of
  the key afterwards picks nothing else.

### 7¾. Full screen

- F1. Beside a full-screen app the dock behaves as Hidden, whatever the
  setting: nothing on screen until the pointer rests on the left edge, ⌥Space,
  or the switcher.

### 8. Arranging

- 8a. Drag a row to move it. Upper half of a row drops above it, lower half
  below. An app held on a folder's heading goes into the folder.
- 8a½. Among the running apps, dragging one puts it in order (1b½). Rows
  from your list can't be dropped up there: an app is up there because it's
  running.
- 8b. Dragging a running app down into **Apps** keeps it in the dock, at
  that place: where its row will be when it isn't running. For one that's
  already in your list, that moves its place.
- 8c. Apps dragged in from Finder land where the line shows. Documents
  dropped on an app's row open in that app, as on the macOS Dock.
- 8d. Right-click: Show/Open, New Window, Hide, Quit, Keep in Dock / Remove
  from Dock, Move Out of Folder, Show in Finder, New Folder, Add Divider,
  Rename. Holding ⌥ with the menu open turns Quit into Force Quit.
- 8d½. A middle-click on a window's row (or on an app with one window)
  closes that window.
- 8e. Folders are one level deep. Removing a folder keeps its apps.

### 8½. Arranging windows

Only ever because you asked. The dock never watches where windows are.

- W1. A window's right-click menu (or a one-window app's): **Left Half**,
  **Right Half**, **Fill**, and **Side by Side with** another window, which
  takes the left half while this one takes the right.
- W1a. **More Places** in the same menu: top and bottom halves, the four
  corners, thirds, two thirds, and Centre.
- W1b. **Keys for the window in front**, a setting, off to begin with:
  ⌃⌥← and ⌃⌥→ for the halves (pressed again with the window already there:
  a third, then two thirds, then the half again), ⌃⌥↑ ↓ top and bottom,
  ⌃⌥U I J K the corners, ⌃⌥Return fills, ⌃⌥C centres. If another app already
  holds one of them, Settings says which.
- W1c. **Snapping**, a setting, on to begin with: drag a window until the
  pointer is at the left or right edge of the screen and it takes that half;
  near a corner, that quarter; at the top, the whole screen. An outline
  shows the place first; move away and it goes. Nothing is watched on a
  timer: the window under the pointer is noted when you press, and looked at
  once more when the pointer reaches an edge. Only a window that has moved
  without changing size snaps, so resizing, or dragging something inside a
  window, never does.
- W1c½. **Other windows make room**, a setting, on to begin with. Put a
  window in a half, a third or two thirds (by dragging, a key, or the menu)
  and the other window on screen takes what's left; two others share it,
  one above the other, keeping the order they were in. Top and bottom
  halves work the same way, sideways. A corner, the middle, Fill and Centre
  move nobody, and neither does anything when three or more other windows
  are out. Which windows are on screen is read at that moment, because you
  asked. Holding ⌥ while dragging moves only that window.
- W1d. **Gap**, a setting (None, Small, Large): space left around windows
  the dock arranges, one gap between two side by side. Saved layouts keep
  the places they were saved with.
- W1e. Dragging a window's row onto another window's row (or onto an app
  with one window) puts the two side by side: the one dropped on keeps the
  left, the dragged one takes the right.
- W1f. A window is arranged on the display it's on. With a second display
  attached, the menu also has **Move to Other Display**, which keeps the
  window's place and share of the screen. Snapping by dragging and saved
  layouts are for the main display.
- W2. **Save Windows as Layout…** (right-click anywhere in the dock) saves
  the windows that are out right now, as fractions of the usable screen. The
  layout is a row in your list: drag it, rename it, remove it, give it a letter.
- W3. Clicking a layout starts its apps that aren't running, waits until each
  has a window (it looks for the window, not a guessed time; an app that
  never shows one is named on the notice line), brings minimized windows
  out, puts every window in its place, and brings them forward with the
  first one in front. With Solo, every other app is then hidden; ⌥-click adds.
- W4. A layout slot takes the window with the title it was saved with, else
  a window that's out before a minimized one.
- W5. A layout is a command, not a state: it isn't "open" or "closed", and
  moving a window afterwards changes nothing in the dock. **Update to the
  Windows Out Now** re-saves it.
- W6. Windows are read back after being placed and set again until they're
  there, since some apps apply a size late. Full-screen windows are left alone.
- W7. A layout's icon is a small map of its windows, so two layouts can be
  told apart at a glance. Layouts come first in search, marked "Layout".

### 9. The macOS Dock

- 9a. A setting. On, the macOS Dock is kept out of sight while Vertical Dock
  runs, and put back when it quits, is killed, or crashes (a watchdog
  process). Your own Dock settings are saved to a restore script first:
  `sh ~/Library/Application\ Support/VerticalDock/v2/restore-dock.sh`.
- 9b. With the icon strip and **Keep screen space**, the macOS Dock is sized
  to exactly the strip's width and sits underneath it. Only the macOS Dock
  can reserve screen space, so windows, zoom and tiling tools then stay
  clear of the strip without the dock moving anything.

### 10. Permissions

- 10a. Accessibility is needed to list, show, minimize and close windows.
  Without it the dock still starts and switches apps, and a row at the top
  says how to allow it. It notices within two seconds when you do.
- 10b. Nothing else is asked for. No Screen Recording.

## Limits that are macOS's, not the dock's

- There's no public way to read desktops (Spaces). The dock uses the window
  server's private calls, looked up by name; if a future macOS drops them,
  windows on every desktop are listed.
- With two displays that have separate Spaces, the desktops showing on both
  are "in front": their windows are all listed. A full-screen app only hides
  the strip when it's on the dock's display. (Written from how macOS reports
  displays; not yet tried on a second display.)
- A minimized window belongs to no desktop. It's listed where the dock last
  saw it; one minimized before the dock started shows on every desktop.
- Window titles are read on a timer (every second while the dock is open,
  every three otherwise), not the instant they change: some apps retitle
  their windows many times a second.
- Tabs are separate windows to the window server but one window to you. The
  dock lists the window, not its tabs.
- Only the macOS Dock can reserve screen space, hence 9b. In Mission Control
  the macOS Dock can still show.
- macOS ties the Accessibility permission to who signed the app. Built with
  a stable signing identity you allow it once; built unsigned, macOS asks
  again after every build. `scripts/build.sh` warns when that happens.
- The dock is on the main display's left edge only.

## Still left out

| Left out | Why |
|---|---|
| Snap groups, hybrid arrangements, "visiting", adoption offers | Inferred from window positions on a timer: about half the old code and nearly all of its timing bugs. Layouts and Side by Side cover the need by asking. |
| Smooth motion | Needed Screen Recording and wrapped every action. Solo hides instead of minimizing, so there's no animation to cover. |
| Undo | Dropped for good: not worth its weight. Nothing the dock does destroys anything, and a put-away window is always a row. |
| Later, Make space | A minimized window is already a row under its app, which is most of what Later was. Add only if missed. |
| Pinned apps per desktop | One list. |
| Rows that never move | Before, every row stayed where you pinned it, running or not, and folders held running apps. Now running apps are together at the top: the dock shows what's going on first. |
| Fit-height floating card | The dock is a full-height sidebar, so the strip can cover the macOS Dock holding its space. |
| A dock on each display | The dock is on the main display only. |
