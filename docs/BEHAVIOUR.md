# How Vertical Dock behaves

This is the source of truth. A change to behaviour changes this file first,
and each rule has scenario checks in `SelfTest.swift` (named after the rule)
that fail the build if the rule is broken.

## What it's for

Reach apps and windows by **reading and pressing keys**, not by recognising
icons. Everything is a readable row, every row has a letter, and a click
never surprises you.

## Principles

Every rule below fits these. A new idea that breaks one is talked through first.

1. **Nothing moves unless you moved it.** Rows keep their place (rule 7).
2. **Every action answers.** You see what a click did (rules 8, 9).
3. **Everything can be undone, if you want it.** With Offer Undo on, what
   the dock does to your windows it can put back (rule 8).
4. **Nothing is lost.** A window put away is still a row you can read.
5. **One look tells you the state.** One mark per row (rule 9).
6. **Keys do everything clicks do.** (2d)

## The things in the dock

| Thing | What it is | Made by |
|---|---|---|
| App row | An app; its windows are listed under it when it has 2 or more | You (pinned, folders) or automatic (Open) |
| Group | Windows snapped together right now | Automatic, from where windows are |
| Layout | A saved arrangement of windows | You, from a group |
| Open layout | A layout whose windows are out | Opening it, or arranging windows just like it |

## Rule 1 — Arrangements, and where windows show

Groups and open layouts are both **arrangements**: a set of windows and where
each one goes. A window can be in several arrangements at once (a hybrid):
snap Mail over Obsidian's half of "Work" (Zen | Obsidian), and Zen is in
"Work" and in the Zen | Mail group. Both stay, each with its own card, and
clicking either brings that one back.

- 1a. An app row lists only its windows that aren't in any arrangement. With
  one such window left, no list: the row stands for that window.
- 1b. An app row leaves the pinned list, its folder and Open only when
  **all** of its windows on this desktop are in arrangements.
- 1c. A window that leaves every arrangement goes back to its app row, and
  the app row comes back where it was.
- 1d. A group made only of an open layout's windows is that layout, shown
  once, in the layout's place.
- 1f. What the dock shows is kept up to date whenever any of it is on
  screen (the icon column in icons mode too), not only once you point at it.
- 1e. What shows where is decided in one place (`Ownership.compose`);
  views only draw its answer.

## Rule 2 — Clicks

- 2a. A click on an app or window row brings it forward **as it is**.
- 2b. A click on a group or layout (its card, or one of its windows there)
  **brings that arrangement back**: its windows come out of the Dock, move
  back to where it had them, and come forward together; the one you clicked
  ends up in front. Switching between two arrangements that share windows
  is just clicking one, then the other.
- 2b'. A click on **one window** in a group or layout card does what the
  setting **Clicking a window in a group** says:
  - *Whole arrangement* (default): as 2b, with that window in front.
  - *Just that window, in its place*: only it comes out, to where the
    arrangement has it, and comes forward. The others stay as they are,
    minimized or not.
  - *Just that window, on its own*: only it comes out, to its own spot (18a)
    if it has one, else to its place in the arrangement.
  The card's heading always brings back the whole arrangement.
- 2c. With "Click again to minimize" on, a click on something already in
  front minimizes the same windows.
- 2d. A letter key or Return in search does the same as a click.
- 2e. One click is always enough, even the first one right after pointing
  opens the dock (the dock isn't the active window then).

## Rule 3 — Groups

- 3a. Windows form a group only when really snapped: edges touching (a gap
  of up to 16pt) along most of an edge. Overlapping never joins a group.
- 3b. Snapping looks only at windows showing now. A window mostly covered
  (70% or more) by a window in front of it doesn't count, so a window
  snapped over another's place takes it. Within a cluster of touching
  windows, of two lying over each other, the one already grouped stays and
  the newcomer is left out. Separate groups may overlap each other: two
  windows snapped together partly over another group are a group too.
- 3c. Snapping forms or changes only after holding for two checks, and
  never while a mouse button is down. Mission Control and other animations
  never snap anything.
- 3d. Once formed, a group is **remembered**: its windows and where they
  are. While they're snapped by themselves it follows your changes
  (resizing at the seam). A third window snapping on makes it bigger.
- 3e. A group stays while each of its windows is **accounted for**: where
  the group put it (even covered by another window), minimized or hidden,
  snapped into another arrangement right now, or **visiting**: shown on its
  own by the dock (2b') and still where the dock put it. A visiting window
  goes back into place when its arrangement is brought back; dragged
  elsewhere, it isn't visiting any more.
- 3f. A group ends when one of its windows is closed, or is left somewhere
  loose (not where the group had it, and not snapped into anything) for
  1.5 seconds, or you choose Ungroup. The wait lets a tool that resizes two
  windows move one, then the other. A window that moved in the last few
  seconds is still settling (snapping takes a moment to notice where it
  went), so the 1.5 seconds start only once it has settled.
- 3g. A group only learns where its windows are while they really are
  snapped there, and not while windows are on the move.

## Rule 4 — Layouts

- 4a. A closed layout is a row with a map of its arrangement. Clicking it
  starts apps that aren't running, brings back minimized windows, and puts
  each window in place.
- 4b. A layout opens when you open it, or when a group is arranged exactly as
  it is. From then on it holds **those windows** (not positions).
- 4c. An open layout is **one card in the layout's own place**, holding its
  own windows.
- 4d. It remembers its arrangement like a group (3d): bringing it back uses
  the last one. "Update layout" saves that for good; a closed layout opens
  as saved.
- 4e. It stays open by the same rule as a group (3e). It closes when one of
  its windows is dragged somewhere loose, or all of them are closed, or you
  choose Close layout. A closed window just leaves its card; bringing the
  layout back opens a new one.
- 4f. On another desktop it stays open, out of sight, and shows again when
  you're back. Closed by hand while still arranged, it doesn't reopen until
  its windows have been apart.
- 4g. Just after a layout or group is brought back, windows are on the move:
  nothing ends for a couple of seconds.

- 4h. A window snapped to an open layout's windows is told apart by what
  the layout's own windows did. If they **gave way** (snapping reshaped them,
  to make room), the layout's card **offers** to take the window in: "Add
  Mail?" with **Add** and **Not now**. Add puts it in the open layout, where
  everything is now; Not now stops it being offered again. Nothing is added
  unasked. If the layout's windows **stayed** where the layout has them, the
  window only sits beside the layout: a group of its own, hybrid (rule 1),
  and not offered. The group's menu also has *Add to “layout” for now* (this
  opening only) and *Save into “layout”* (kept for good). A group arranged
  exactly as another saved layout is that layout (4b); the same apps
  arranged differently only offer "Update".

## Rule 5 — Space for the dock

- 5a. With "Keep space for it" on, windows don't sit under the dock: one
  against the left edge gives up its left part, others slide right.
- 5b. Never while a mouse button is down, and never a window that is
  minimizing, coming back, or minimized.
- 5c. An app that keeps moving its window back is left alone for a while.
- 5d. A dock button that minimizes or brings back a window (a row, its
  buttons, Show desktop, Focus) holds the space keeper off from the moment it
  is pressed, not from when the app reports it, so the window is never moved
  while it is drawn into or out of the macOS Dock.

## Rule 7 — Rows stay put

- 7a. While the pointer is on the dock, nothing happening elsewhere adds,
  removes or reorders rows: a window opening or closing, an app starting or
  quitting, a group forming or ending. Those changes wait, and land when
  the pointer leaves.
- 7b. Marks still change while you look (rule 9): a row's state isn't its
  place.
- 7c. What you do in the dock shows at once: for a few seconds after you
  click or press a key there, changes land straight away.

## Rule 8 — The answer line and Undo

- 8a. An action that touches more than one window says what it did on a
  line at the bottom of the dock for a few seconds: "6 windows put away",
  "Work brought back", "Group put away".
- 8b. The line offers Undo while it shows (6 seconds), and ⌘Z does the same
  while the dock has the keyboard: the windows go back to where they were,
  out or minimized as before, and the app that was in front is in front
  again. Show desktop's Undo is its other half (put away ↔ brought back).
- 8d. The line is its own small window just beside the dock, at its bottom
  and a little apart from it: it never covers or moves a row, and still
  shows when the dock closes after your click.
- 8c. Closing and quitting can't be undone, so they never say Undo.
- 8e. All of this is a setting, **Offer Undo**, off by default. Off, nothing
  is said after the dock moves your windows, and ⌘Z does nothing. Other
  notes (an app with no New Window command, the "Last time" offer) still show.

## Rule 9 — One mark per row

- 9a. An app row: not running is dimmed with no bar. Running has a short
  bar. In front has a tall bar and a light fill. Running with every window
  put away (minimized or hidden) is dimmed with a short bar.
- 9b. A window row: the window in front has a dot. A window put away
  (minimized, or its app hidden) is dimmed with a dash. Otherwise plain.
- 9c. A group or layout card: its windows out has the accent outline; put
  away is faint.

## Rule 10 — Back

- 10d. A setting, **Back**, off by default. Off, there's no Back row and ⌥\`
  types as usual.

- 10a. The dock remembers the windows you've been in on this desktop, most
  recent first. A window counts once it has been in front for a second, so
  passing through one on the way somewhere doesn't.
- 10b. A **Back** row at the top of the dock names the window you were in
  before this one ("Back to Obsidian — Notes"). Clicking it, or ⌥\`, takes
  you there, minimized or not, as it is (2a). Pressing again goes back to the
  one you just left, so two windows can be flipped between.
- 10c. A closed window drops out of the trail; Back skips to the one before.

## Rule 11 — Focus

- 11a. ⌥-click (or "Focus" in the right-click menu) on any app, window,
  group or layout brings it out the way a click does (2a, 2b), and puts
  every other window on this desktop away.
- 11b. The answer line says so, with Undo: the others come back as they were.
  ⌥-clicking the same thing again does the same as Undo.

## Rule 12 — Pair

- 12a. "Pair with…" in a window's (or a single-window app's)
  right-click menu lists the other windows on this desktop. Picking one puts
  that one on the left half and this one on the right, both in front: a
  group (rule 3), with Undo (rule 8).

## Rule 13 — Search

- 13a. Typing in search finds layouts, apps, and windows by their title, in
  that order. Return or a click on a window brings it forward as it is (2a).

## Rule 14 — Another window

- 14a. ⌘-click on an app row (or "New window" in its menu) opens a new
  window of it with the app's own command: the one on ⌘N, or else one called
  "New … Window" or "New Document". An app that isn't running just starts.
  An app with neither says so on the answer line.

## Rule 15 — Later

- 15a. "Later" in a window's right-click menu (or a single-window app's)
  puts the window away and lists it, by title, on a **Later** shelf at the
  bottom of the dock, newest last. It leaves its app row while it's there
  (decided in `Ownership.compose`, like groups and layouts).
- 15b. Clicking it on the shelf brings it back exactly where it was, in
  front, and it leaves the shelf. ✕ on its row brings it back too.
- 15c. A window that comes back some other way (from the macOS Dock, its
  app) or is closed leaves the shelf by itself.
- 15d. The shelf is kept across a restart of the dock (18d). A window whose
  app quits leaves it.
- 15e. With nothing on it, the shelf isn't shown.

## Rule 16 — Last session

- 16a. The dock remembers which layouts were open, as you go.
- 16a'. A change counts once it has lasted 10 seconds, so apps quitting one
  by one as you log out don't count as closing layouts.
- 16b. After the dock starts (a restart, or opening it again), if layouts
  were open last time and aren't now, the line beside the dock (rule 8d)
  offers "Last time: Work, Email · Bring back". It stays until used or
  dismissed with ✕, and no row moves for it. Bring back opens them all.

## Rule 17 — Counts

- 17a. An app with a count on its macOS Dock icon (unread mail, messages)
  shows it as text after its name: "Mail · 3". A badge without a number
  shows "•". Docked as icons with names hidden, the count sits on the
  icon's corner.
- 17b. Counts are checked every few seconds; they're marks, not rows, so
  they change even while the pointer is on the dock (7b).

## Rule 18 — Window memory

The dock remembers where things go as you use them, so you never set
anything up twice.

- 18a. **Each window has its own spot**: its size and place while it's in no
  group or open layout, learned once it has settled (not moving, no mouse
  button down, not just placed by the dock).
- 18f. A window snapped on its own is learned where it was snapped, before
  any group exists. When it then joins a group and its spot is just where the
  group has it, its spot goes back to where it floated before: the dock keeps
  each window's last few spots for this.
- 18g. A window shown on its own (2b', 3e) and moved or resized there keeps
  that: its new size and place become its spot, and it goes on visiting from
  there, so the group stays. Floating windows learn the same way (18a).
- 18b. Choosing Close layout or Ungroup sends each of its windows back to its
  own spot, unless it's in another arrangement right now (rule 1, hybrid).
  A window you drag out yourself stays where you dropped it, and that
  becomes its own spot.
- 18c. An open layout's last arrangement (4d) is also kept per slot, not only
  per window, so it still applies when its apps or the Mac restart: "Last
  time · Bring back" (16b) brings layouts back as you last had them.
- 18d. The dock's memory is saved as it changes and loaded when it starts:
  remembered groups, open layouts and their last arrangement, each window's
  own spot, and the Later shelf. A window is recognised again by its id,
  else by its app and title.
- 18e. What's remembered about windows that no longer exist is kept for a
  week, for apps that restart, then forgotten.

## Rule 19 — Switching into an arrangement

- 19a. A setting, **Switcher brings back groups and layouts**, off by
  default. On, choosing an app or window in the dock's switcher (⌘Tab or
  ⌥Tab) whose window is in a group or open layout brings that arrangement
  back as a click on its card's heading does (2b), with that window in front.
- 19b. An app's window here means its window in front; if all are put away,
  one that's in an arrangement.
- 19c. A window in both a group and a layout (hybrid) brings back the one
  it's in place for right now; if neither, the group.
- 19d. Already in place and in front, only the keyboard moves: nothing
  jumps.

## Rule 20 — Folders

A folder is a heading with its apps under it, one level deep, on one faint
background.

- 20a. A click on the heading, or its letter, opens or closes the folder.
  The heading says how many apps it holds.
- 20b. A folder stays as you left it, open or closed, on each Space's list
  and across restarts. Only you open or close one, apart from 20c and the
  settings in 20f and 20g.
- 20c. Dropping an app on a heading puts it last in the folder and opens
  it. A drop between a folder's rows puts it there.
- 20d. A closed folder's heading carries the mark of what's inside (rule 9):
  a short bar when one of its apps is running, a tall bar and a light fill
  when one is in front. Open, the heading has no mark: its rows have their
  own.
- 20e. A setting, **Closed folders list their running apps**, off by
  default. On, a closed folder keeps the rows of its apps that are running,
  in their order, and puts the rest away. **Show at most** says how many:
  1, 2, 3, 5 or all of them (the default); with more running than that, the
  first ones in the folder's order are listed. The heading has a mark (20d)
  only for running apps that aren't listed. These rows come and go as apps
  start and quit, and wait while the pointer is on the dock (7a).
- 20f. A setting, **One folder open at a time**, off by default. On,
  opening a folder (20a, 20c) closes the others.
- 20g. A setting, **Close folders when you leave the dock**, off by
  default. On, open folders close once the dock has closed or, when it's
  always on screen, once the pointer has left it. Never during a drag, while
  renaming or searching, or while the dock has the keyboard.
- 20h. A heading's right-click menu has Open all folders and Close all
  folders (with 20f on, only Close all).
- 20i. Search finds apps in closed folders without opening them; the result
  names the folder.
- 20j. Apps put away in a closed folder have no letter; running apps listed
  there (20e) do. An open folder with nothing in it says "Drop apps here".
  A folder whose apps are all in arrangements steps aside (1b).
- 20k. Opening uncovers the rows from the heading down, one after another,
  each fading in as it's uncovered, while the rows below slide down and the
  dock grows with them. Closing is the same backwards and a little quicker.
  The chevron turns with it. With Reduce motion on in macOS, or while the
  dock isn't showing, it's instant.
- 20l. A setting, **Folders spring open during a drag**, on by default.
  Holding a dragged app (from the dock or from Finder) on a closed folder's
  heading for a moment springs the folder open, so the app can be dropped at
  a place inside. Dropped in it, the folder stays open (20c). Dropped
  anywhere else, or the drag given up, it goes back: the folder closes
  again, and any folder it closed (20f) reopens. Springing another folder
  sends the first one back.

- 20m. With 20e on, a closed folder that holds the app in front, and another
  running app, lists just the app in front, as its one row: switching to an
  app (⌘Tab, a click, anything) puts that app there. The folder's other
  running apps tuck in as small icons right after the heading's name (up to
  4, then "+n"); a click on one brings that app forward. Switching to
  an app outside the folder lists it as 20e says. Rows wait while the
  pointer is on the dock (7a). Not shown docked as icons.

## Rule 21 — Tiles

- 21a. A setting, **Draw groups and layouts as tiles**, off by default. On,
  the card of a group or open layout draws its windows the way they're
  arranged instead of one under another: windows side by side share a line,
  stacked windows each have their own, and a tall window beside two stacked
  ones spans both of their lines. A Pair side by side is one line.
- 21b. Each window is a cell with its app's name (its title, when two cells
  are the same app). A click on a cell is a click on that window (2b'); the
  heading is as before. The window in front has a stronger fill and a
  bolder name; put away, the whole tile is faint (9c).
- 21c. A tile is at most two cells across. An arrangement that's wider
  (three windows side by side), or whose windows lie over each other, is
  listed as before.
- 21d. Small differences aren't lines: edges closer together than 15% of
  the arrangement's width or height (24pt at least) count as one edge, so
  two windows of slightly different heights still share a line.
- 21e. Docked as icons and narrowed, each line shows the icon of its first
  window; the map in the heading shows them all.

## Rule 22 — Solo

One thing out at a time, without Stage Manager: the dock is the list of
what's put away, and a pick swaps what's out.

- 22a. A setting, **Solo**, off by default. On, picking something in the
  dock brings it out as usual (rule 2), and then every other window is put
  away (minimized). A pick is a click on a row, card or cell, its letter,
  Return or a click in search, the dock's switcher, Back, and a window on
  the Later shelf.
- 22b. What stays out is what was picked: an app's windows, one window, a
  group's or layout's windows (a layout that was closed: every window of
  its apps). With "Clicking one shows" set to just that window (2b'), only
  that window stays.
- 22c. ⌥-click, which is Focus (rule 11) with Solo off, **adds** with Solo
  on: the pick comes out and nothing is put away. So do Show, Open and
  "Add to what's out" in a row's right-click menu.
- 22d. Only a pick in the dock puts windows away. A window that comes out
  any other way (a notification, a link opening the browser, macOS's own
  ⌘Tab, a new window, a dialog) joins what's out and stays until the next
  pick.
- 22e. The pick comes out first and the others go a moment after, so the
  desktop never shows empty in between. Picking again before that moment is
  up only counts the last pick. Nothing is put away while a mouse button is
  down.
- 22f. With more than one display, only the displays the pick is showing on
  are cleared; if it isn't showing anywhere yet (an app still starting),
  the display the pointer is on.
- 22g. It says what it did like any other action (rule 8, with Offer Undo
  on): "Solo: Mail · 4 put away", and Undo brings those back.
- 22h. Windows Solo put away are put away like any others: dimmed rows with
  a dash (9b), and in the macOS Dock. Turning Solo off or quitting the dock
  leaves them as they are.

## Rule 23 — Groups and layouts as items of the dock

- 23a. A group is an item of the dock's list like an app or a folder: drag
  it and it stays where it's dropped, under the entry it was put beneath.
  New groups appear at the top. A group has no saved place, as it is found
  on screen: its place lasts while it does. Saving it as a layout puts the
  layout in the group's place.
- 23b. Apps, folders and dividers can be dropped over or under a group. An
  app dropped over a group goes just where the group was, and the group
  moves under it.
- 23c. Moving or removing the entry a group sits under leaves the group
  where it looks to be.
- 23d. A layout shows in one of three ways. **Out**: its card, in its place,
  with its windows listed. **Out, folded up**: only its heading (the arrow
  button on the heading, or "Fold up" in its menu); a group folds up the
  same way. **Not out**: not in the list at all, but on the **Layouts**
  shelf near the bottom, one row that opens to list them (closed by
  default; it remembers how it was left). It is hidden while the dock is
  docked as icons.
- 23e. Opening a layout (click, search, letter key of its row) puts its
  card back in its place in the list; closing it sends it back to the shelf.
  A layout dragged from the shelf into the list is placed there.
- 23f. Letter keys go only to rows in the list: layouts that aren't out are
  found by search.

## Rule 23 — Smooth motion

The dock moves, resizes, hides and brings back windows. None of that should be
watched: it shows one dissolve from how the screen was to how it is.

- 23a. A setting, **Smooth motion**, off by default. It needs Screen Recording;
  without it the setting says so and everything works as before.
- 23b. Whenever the dock opens, it keeps a picture of the windows on each
  display ready (refreshed twice a second, never over a drag). Nothing is
  saved or sent; it's only ever held in memory and shown back.
- 23c. An action that moves windows (a pick under Solo, Focus, bringing a
  group or layout back, showing one window of one, Pair, Ungroup, Close
  layout) puts that picture up first, over every window, macOS's own minimize animation included, with the dock's
  own windows riding above it (live, no cut-out seam); the menu bar and the macOS Dock are never in it.
  The windows move, resize, minimize and hide beneath it.
- 23d. Once the action has landed (a window coming out of the Dock needs a
  moment more), the old windows fade out and then the new ones fade in, like a switch (about
  a quarter of a second in all), in place: only its opacity changes, nothing scales or moves. It never stays more than 1.6 seconds.
- 23e. A second action while one is up shares the picture; one while it is
  fading takes it back up. With no fresh picture, an action just runs.

## Rule 24 — Make space

A window can join a group or an open layout, and the windows already there
make room for it.

- 24a. A window row's right-click menu has **Add to**, listing every group
  and open layout the window isn't in. Dragging the row onto a group's or
  layout's card does the same; the card lights up while it can take it.
- 24b. The windows already there and the newcomer share the arrangement's
  area evenly: up to three as equal columns, four or more as two rows. They
  keep their reading order and the newcomer takes the last cell.
- 24c. The area is where the arrangement is now, or the whole usable area
  (not under the dock, rule 5a) when it takes up less than 40% of it.
- 24d. Minimized windows come out, everything is placed in one go (behind
  smooth motion's dissolve when it's on, rule 23), and all of it comes
  forward with the newcomer in front.
- 24e. It says what it did and offers Undo (rule 8): every window goes back
  as it was.
