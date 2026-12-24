# How WrightDock behaves

This is the source of truth: a change to behaviour changes this file first.

## What it's for

Reach apps and windows by reading and pressing keys, not by recognising
icons. Every row has a name, every row has a letter, and a click never
surprises you.

It's also a simple stage manager. With Solo, what you pick is what's on
screen; windows you put together are a split that comes back tiled; one of
them picked by itself comes back as it was before. So the dock is laid out by what's going on:
what's running is at the top, brightest where it's on screen, and what you
could start is below.

## How it's built, and why

- **It does what you ask.** The dock reports what macOS says is going on and
  acts on your clicks and keys. It doesn't group or move windows by guessing
  from where they sit: Solo acts when the picked app has really come forward.
- **One drawn view.** The dock is a single AppKit view that draws its rows and
  takes plain mouse events, since a background panel loses clicks in SwiftUI.
  Settings, an ordinary window, is SwiftUI.
- **State flows one way.** `Scanner` reads macOS → `SystemState` →
  `Compose.rows` → `DockListView` draws. What shows where is decided in
  `DockCore`, which touches no macOS API and is checked by `scripts/test.sh`.

Calls to other apps (Accessibility) never run on the main thread, so a
frozen app can't freeze the dock.

## Rules

### 1. The list

- 1a. Top to bottom: **the running apps**, under no heading; then **Apps**,
  your list, in the order you put it: apps that aren't running, folders,
  dividers, splits and layouts, and kept files; then
  **Show desktop**; then **Trash**. **Back** (7½), when it's on, and the
  request for Accessibility (10a), until it's allowed, sit at the very top.
- 1b. An app moves up when it starts and back to its place in your list when
  it quits. One that isn't in your list just goes. One in a folder stays in
  the folder (1d).
- 1b½. Running apps keep their order: the one you gave them by dragging;
  else those from your list in its order, then the rest as they started.
  Nothing reorders by use. A split (4½) sits where the first of its apps would.
- 1c. An app with two or more windows on this desktop lists them under it,
  oldest first. With one window, the app's row stands for that window.
- 1d. **What's in a folder is in the folder, and nowhere else.** An app
  you put in one has one row and one place, running or not: started, it
  gets its bar and its windows right there, and it isn't up with the running
  apps as well. Open, what a folder holds hangs under it from a thin line,
  in your order. Closed, it's one row: its first four icons in a little
  grid, its name, how many it holds, and the bar of the brightest thing
  running in it, so a closed folder still says something's open. Putting an
  app in a folder is how you tuck it away; taking it out puts it back up top.
- 1d¼. **Folders hold apps; splits hold windows.** A window that's a pane is
  on its split's card, up with the running apps, wherever its app is kept.
  The app's row stays in its folder, with the windows that aren't panes
  under it; with every window in a split it reads as running, not on screen,
  and a click brings the app forward. A layout starts its apps where they
  are, folder or not.
- 1d½. A divider with nothing left on one side of it isn't drawn.
- 1e. Windows are the ones on the desktop (Space) in front, plus minimized
  ones that were minimized from it.
- 1f. Opening the dock never moves a row: the icon strip is the open dock cut
  narrower.

- 1g. **Rows stay put while the pointer is on the dock.** A window opening
  or closing, an app starting or quitting: none of it adds, removes or moves
  a row under your pointer. Marks still change. What waited lands when the
  pointer leaves. For a couple of seconds after you click or press a key in
  the dock, changes land at once, so what you did shows.
- 1h. Two copies of one app running share one row, with all their windows.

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
- 3f. One click is always enough, whether or not the dock has the keyboard.
- 3g. An app you just started shows as running at once, before macOS says
  it is, so the click is answered.
- 3h. Messages ("Mail has no New Window command") show for a few seconds in
  a small bubble beside the dock's foot, whether it's open or only the strip.

### 4. Solo

- 4a. A setting, off by default. On, picking an app or window hides every
  other app, once the pick is really in front. So the desktop never shows
  empty, and a slow launch can't clear your screen early.
- 4b. ⌥-click (or **Add Beside What's Out** in the right-click menu) adds:
  the pick comes out and nothing is hidden.
- 4c. Others are hidden, not minimized: it's instant, there's no animation
  to sit through, and a click on a hidden app brings all of it back.
- 4d. An app that comes out some other way counts as a pick too: started
  or brought back from Spotlight, a launcher, ⌘Tab, a link in another app,
  Terminal. The others are hidden once it's in front with a window to look
  at. **Also for apps opened elsewhere**, a setting under Solo, on to begin
  with; off, only a pick in the dock hides anything.
- 4d¼. Coming out is what counts: an app that was started, was hidden, or
  had nothing on screen. Going from one window that's out to another hides
  nothing, so what you ⌥-added stays together; nor does an app in the split
  that's out, an app that comes forward with no window (a click on the
  desktop is Finder coming forward), or anything while Show desktop has
  cleared the screen.
- 4e. ⌥-click adds an app to what's out, as a split (4½), and again adds
  another, up to six. What's snapped keeps its place, also at a size of your
  own; a loose window in front takes the left half. The new one takes the
  biggest empty part of the screen, or, with none, half of the biggest
  window. **Tile what you add**, a setting, on to begin with: off, the app
  comes out where it was and nothing else moves.

- 4i. **Solo** is also in the menu bar menu, and in the menu of the dock's
  empty space, to switch it on and off without opening Settings.

### 4½. Splits

- S1. **A split is windows that come out together, tiled.** In the dock it's
  a card: a heading ("Split · 2 panes", or the name you gave it) with a row
  for each pane, read left to right, then top to bottom. Each row starts
  with a little map of the split, its own tile lit.
- S2. **The heading brings out the split**; with Solo, everything else is
  hidden. Every window goes to its tile. An app that isn't running is
  started, and one with no window is asked for one.
- S2½. **Clicked again, all of it goes**, with "Click again puts it away" on,
  and again, all of it comes back, however fast you click: a click turns
  around what you last asked for, even if the windows are still on their way.
  Hiding an app makes macOS bring the next one forward, which shows it again,
  so the pane in front is hidden last and all are watched until they stay
  hidden. macOS never hides the last app that's showing, so with nothing else
  out, Finder comes forward first, with its windows if it has any open.
- S3. **A row brings that window by itself**, where it was before it joined.
  It's still in the split. A window has two places, then: its tile, and its
  own. Each is noted when you move on to something else, so both are kept as
  you left them. (Something zoomed to the whole screen, or carried to
  another display, doesn't change its tile.)
- S4. The card is brighter while the split is out, not while one of its
  windows is out by itself. Put away, it's dimmed like its panes.
- S5. **Making one**: drag a row onto the middle of one that's running; ⌥-click under
  Solo; or **Side by Side with** in a window's menu. The one dropped on
  keeps the left. Dropped on a pane, a row joins that split and takes half
  of that pane, along its longer side; dropped on a heading, half of the
  biggest one. Six panes at most.
- S6. **Panes make way** (with "Other windows make room" on). Resizing one
  by its own edges moves the lines it's on, once you let go. Putting one in
  a half, a third or a corner shares what's left among the others, however
  many. ⌥ moves only that one.
- S6a. **Dragging a pane's window**: to the middle of another, the two swap;
  to one of its sides, it takes that half of it (above or below only once
  you've moved it up or down: carried straight across, it swaps); anywhere over its own tile,
  it comes out of the split at the size it had before it joined, under the
  pointer. A few points of movement is no drag: it goes back into its tile.
  While you drag, each window that would change has an outline with its icon
  and name where it would go. The outlines and the drop are the same rule.
- S6b. **Bars between panes**, a setting, on to begin with: drag one and the
  panes on both sides change size as you go. In a grid of four each pair has
  a bar of its own. Double-click shares the room evenly. A bar stops where a
  pane would be too small, or where an app won't get any smaller. They show
  only while a pane of the split is what you're in.
- S6c. **A pane that's away lends its tile.** Minimize or hide one, close it
  or quit its app, by whatever means, and the ones beside it grow over its
  tile; the rest stay put. The tiles themselves don't change, so when it's
  back so is everything. A click on its row while the split is out brings it
  back to its tile. The heading, with one minimized or hidden, brings back
  all of it; the next click puts it all away. Not with one on another
  desktop: that one's still in its tile there. Moving a bar meanwhile moves
  the real line.
- S6d. With only the split and one loose window on screen, putting that one
  in a half, a third or a corner makes it a pane.
- S7. **Leaving**: drag a pane's row off the card, or **Take Out of Split**.
  It goes back to where it was by itself and the panes beside it take its
  room. With one left there's no split. **Ungroup** sends them all back.
- S8. A pane is a window, not an app: an app's other windows keep a row of
  their own, and two windows of one app can be in two splits. A window is in
  one split at most. Hiding is macOS's and is by app, so an app's other
  windows come out behind it.
- S9. Splits are kept until you take them apart. An app that quits keeps its
  pane, greyed; a window is found again by its title, or by being the only
  one. Closing a window leaves its pane waiting too, and no other window of
  the app is taken for it until you bring the split out. With nothing of it
  running, a split is one row under Apps, and a click starts it all.
- S10. A saved layout (W2), opened, becomes a split under its name; its row
  is back when that's ungrouped.
- S11. Dropping one pane's row on another of the same card swaps them.
  Dragging the heading moves the card among the running apps. **Even Out**
  shares the screen evenly again. Splits are on the main display.

### 4¾. The red button

- R1. **Red button quits an app with its last window**, a setting, off to
  begin with. It answers a click on a window's red button, and closing a
  window from the dock. ⌘W isn't one: it closes the window and no more.
- R2. Nothing happens until the window is really gone, so an app can ask to
  save and you can cancel. A moment later its windows are counted again, on
  every desktop, minimized and hidden ones too. Any left, or no answer: it
  stays.
- R3. Then it's asked to quit, never forced.
- R4. These stay: Finder, an app with a menu bar icon (it works without a
  window), and one that's playing or recording, which the dock tells you.
- R5. **When Its Last Window Closes**, in an app's right-click menu, decides
  for that app whatever the setting says: As in Settings, Quit, Keep Running.
- R6. Where it goes is what quitting always does: in your list, back to its
  place under Apps; not in it, gone; in a split, its pane waits, greyed.
  One that stays running keeps its row among the running apps.
- R7. With Solo, if that leaves nothing on screen, what was out before comes
  back.

### 4⅞. The green button

- G1. **Green button fills the screen**, a setting, off to begin with. A
  click on a window's green button puts the window over the whole usable
  screen of the display it's on, where it is: no desktop of its own, no
  animation, and the dock, the menu bar and your other windows are as they
  were. Nothing else moves.
- G2. Clicked again while it's still there, the window goes back to the
  place and size it had. Moved or resized in between, it fills again.
- G3. ⌥-click is real full screen: ⌥ swaps the two, as it always has.
  ⌃⌘F and the app's own menu go full screen too; only the button is changed.
- G4. On a window that's already full screen the button is macOS's own, so
  it's still the way out. So is a green button that only ever zooms.
- G5. **Keep full screen in these apps**, a list in Settings, and **Green
  Button Goes Full Screen** in an app's right-click menu: for those the
  button isn't touched at all.
- G6. The click is kept from the app, or it would go full screen as well.
  Only a left press near a window's top left corner is looked at; every
  other click goes straight through. Settings says whether the button is
  being answered: it needs Accessibility.
- G7. A window in a split fills like any other and keeps its tile (S3).

### 5. Show desktop

- 5a. Hides every app. The row becomes **Bring windows back**, which shows
  them again with the same app in front.
  macOS won't hide the last app that's showing, so Finder stays, and its
  windows are minimized instead; they come back with the rest.
- 5b. Picking something else, or one of those apps being shown again some
  other way, ends that offer.
- 5c. **Trash**: a click opens it in Finder. Files dropped on it go to the
  Trash (Put Back still works).

### 6. Opening and closing

- 6a. **Icon strip**: a column of icons always on screen; pointing at it
  opens the dock. **Hidden**: nothing until the pointer rests on the dock's
  edge of the screen. **Always open**.
- 6a½. **Open when pointed at**, a setting for the icon strip, on to begin
  with. Off, the strip stays a column of icons under the pointer: clicks,
  drags and right-clicks work on it as it is, and ⌥Space, the switcher and
  ⌥ letters still open the dock. Pointing at an icon shows its name beside
  the strip.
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

- L0. **Screen edge**, Right to begin with, or Left. The macOS Dock, when it's held aside,
  moves to the same edge, so the strip's space is kept there.
- L1. Text size, row spacing (Compact, Regular, Roomy) and the open dock's
  width (Narrow, Regular, Wide) are separate settings.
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
- B2½. A split is one stop, its heading, so one press changes what's out.
  ↑ ↓ still reach its panes. Back does the same: from a split it goes to
  what was out before it, and Back to a split brings all of it.
- B3. Its rows don't change while it's up. The dock never takes the
  keyboard for it: the app you're in keeps it until you let go.
- B4. ⌘Tab replaces macOS's own only once the dock's is in place, and macOS's
  is given back when WrightDock quits or crashes (a watchdog). If another
  app holds the key, Settings says so.
- B5. Solo applies to Back and switcher picks as to any other. "Click again
  puts it away" doesn't: a switcher pick or a search result only ever brings
  forward, so landing on the app you're already in changes nothing.
- B6. A click on a row while the switcher is up is the pick; letting go of
  the key afterwards picks nothing else.

### 7¾. Full screen

- F1. Beside a full-screen app the dock behaves as Hidden, whatever the
  setting: nothing on screen until the pointer rests on the dock's edge, ⌥Space,
  or the switcher.

### 8. Arranging

- 8a. Drag a row to move it. Upper half of a row drops above it, lower half
  below. An app held on a folder's heading goes into the folder, at its end;
  dropped among what an open folder holds, it goes in at that place. Either
  way the heading lights up, and the line is set in, so in and beside a
  folder never look the same.
- 8a¼. On a row that isn't running a drop only ever places: the whole of
  the row is above or below. Rows make a split (S5) when dropped on something
  that's running, in a folder or not.
- 8a½. Among the running apps, dragging one puts it in order (1b½). Rows
  from your list can't be dropped up there: an app is up there because it's
  running. A running app dragged up from a folder comes out of the folder.
- 8b. Dragging a running app down into **Apps** keeps it in the dock, at
  that place: where its row will be when it isn't running. For one that's
  already in your list, that moves its place. Dropped in a folder, it's in
  the folder from then on and leaves the top.
- 8c. Apps dragged in from Finder land where the line shows. Documents
  dropped on an app's row open in that app, as on the macOS Dock.
- 8d. A right-click offers what fits the row, short: what you do often is at
  the top level and the rest is one step in. An app: Open or Show, New Window,
  **Move & Resize** (8½, for its one window), **Options**, then Hide and Quit
  (⌥ turns it into Force Quit). **Options** holds what you set once in a
  while: Keep in Dock or Remove from Dock, Move to Folder, Move Out of Folder,
  Show in Finder, and what its red and green buttons do (4¾, 4⅞). A window:
  Show, Move & Resize, Minimize, Close. Splits, folders, layouts, dividers and
  kept files have their own.
- 8d⅛. What's for the whole dock is on a right-click of **empty space** (or
  Show desktop, or Trash): New Folder…, Add Divider, Add Folder or File from
  Finder…, Save Windows as Layout…, Solo and Settings…. A row of your list
  that isn't running has the first four under **Add**, and they land after it.
- 8d¼. **Move to Folder** lists your folders and **New Folder…**, which
  makes one where the app was with the app in it. It works on any app's row,
  running or not, in your list or not (then it's **Keep in Folder**), so
  nothing has to be dragged.
- 8d½. A middle-click on a window's row (or on an app with one window)
  closes that window.
- 8e. Folders are one level deep. Removing a folder keeps its apps.

### 8½. Arranging windows

Only ever because you asked. The dock never watches where windows are.

- W1. **Move & Resize** in a window's right-click menu (or a one-window
  app's): **Left Half**,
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
  window in a half, a third, two thirds or a corner (by dragging, a key, or
  the menu) and the other window on screen takes what's left; two others
  share it, each going to the place nearest where it is. Fill and Centre
  move nobody, and neither does anything when three or more others are out,
  unless they're a split (S6). Which windows are on screen is read at that
  moment, because you asked. ⌥ while dragging moves only that window.
- W1c¾. Dragged out of a place the dock put it in, a window gets back the
  size it had before.
- W1d. **Gap**, a setting (None, Small, Large): space left around windows
  the dock arranges, one gap between two side by side. Saved layouts keep
  the places they were saved with.
- W1e. Dragging a window's row onto another's makes a split of them (4½).
- W1f. A window is arranged on the display it's on. With a second display
  attached, the menu also has **Move to Other Display**, which keeps the
  window's place and share of the screen. Snapping by dragging and saved
  layouts are for the main display.
- W2. **Save Windows as Layout…** (menu bar, or right-click empty space in the
  dock) saves
  the windows that are out right now, as fractions of the usable screen. The
  layout is a row in your list: drag it, rename it, remove it, give it a letter.
- W3. Clicking a layout starts its apps that aren't running, waits until each
  has a window (it looks for the window, not a guessed time; an app that
  never shows one is named on the notice line), brings minimized windows
  out, puts every window in its place, and brings them forward. With Solo,
  every other app is then hidden. It's a split from then on (S10).
- W4. A layout slot takes the window with the title it was saved with, else
  a window that's out before a minimized one.
- W5. A layout is a command, not a state. **Update to the Windows Out Now**
  re-saves it.
- W6. Windows are read back after being placed and set again until they're
  there, since some apps apply a size late. Full-screen windows are left alone.
- W7. A layout's icon is a small map of its windows, so two layouts can be
  told apart at a glance. Layouts come first in search, marked "Layout".

### 8¾. The menu bar

- M1. The icon is the app icon's mark: three names, and beside the middle one
  the bar of the app in front. macOS colours it.
- M2. Its menu has what you'd want without opening the dock: Search, Show
  Desktop (or Bring Windows Back), Solo, **Arrange Front Window**, Save
  Windows as Layout…; under **Dock**, when not in use (Icon strip, Hidden,
  Always open), Screen Edge and Hide the macOS Dock; then Open at Login,
  Settings… (⌘,), About and Quit (⌘Q).
- M3. It says how things are each time it opens: what's ticked, and whether
  windows are cleared. Without Accessibility it starts with **Allow
  Accessibility…**, and arranging isn't offered.

### 9. The macOS Dock

- 9a. A setting. On, the macOS Dock is kept out of sight while WrightDock
  runs, and put back when it quits, is killed, or crashes (a watchdog
  process). Your own Dock settings are saved to a restore script first:
  `sh ~/Library/Application\ Support/VerticalDock/v2/restore-dock.sh`.
- 9b. With the icon strip and **Keep screen space**, the macOS Dock is sized
  to exactly the strip's width and sits underneath it. Only the macOS Dock
  can reserve screen space, so windows, zoom and tiling tools then stay
  clear of the strip without the dock moving anything.
- 9b½. macOS puts a Dock at the side on the display that's furthest out. With
  another display beyond the strip's edge, it would be over there, in sight,
  so it's hidden altogether instead. It's looked at again when a display
  comes, goes or moves.
- 9b¾. What the dock places itself (splits, snapping, layouts, the green button)
  always stays clear of the strip, whether macOS keeps the space or not. An
  app's own zoom doesn't, where macOS isn't keeping it.
- 9c. The macOS Dock follows the pointer even through a window on top of it,
  and would show the names of its own icons beside ours. So moves of the
  pointer over the strip are kept from other apps and go only to the dock.
  Clicks, drags and scrolling aren't touched.

### 10. Permissions

- 10a. Accessibility is needed to list, show, minimize and close windows.
  Without it the dock still starts and switches apps, and a row at the top
  says how to allow it. It notices within two seconds when you do.
- 10b. Nothing else is asked for. No Screen Recording.

### 11. Updates

- 11a. Once a day the dock asks GitHub whether there's a new version. That's
  the only thing it uses the internet for, and a setting turns it off.
- 11b. It never throws a window at you. A new version found by itself changes
  the menu bar icon, and its menu offers it. Asking by hand shows the usual
  update window.
- 11c. **Install them by themselves**, off to begin with: it's downloaded in
  the background and put in place when the dock next quits, or right away with
  **Restart to Update** in the menu.
- 11d. An update is only installed if it's signed with the project's own key,
  and so is the list of versions. The certificate stays the same too, so
  macOS keeps the Accessibility permission.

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
- The dock is on the main display only, at its left or right edge.

## Still left out

| Left out | Why |
|---|---|
| Groups made by guessing, hybrid arrangements, "visiting", adoption offers | Inferred from window positions on a timer: about half the old code and nearly all of its timing bugs. Splits cover the need by asking. |
| Smooth motion | Needed Screen Recording and wrapped every action. Solo hides instead of minimizing, so there's no animation to cover. |
| Undo | Dropped for good: not worth its weight. Nothing the dock does destroys anything, and a put-away window is always a row. |
| A "later" pile | A minimized window is already a row under its app. |
| Pinned apps per desktop | One list. |
| Rows that never move | Running apps are together at the top, so the dock shows what's going on first. What you put in a folder stays in it (1d). |
| Fit-height floating card | The dock is a full-height sidebar, so the strip can cover the macOS Dock holding its space. |
| A dock on each display | The dock is on the main display only. |
