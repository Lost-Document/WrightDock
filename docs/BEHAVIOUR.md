# How Vertical Dock behaves

This is the source of truth. A change to behaviour changes this file first,
and each rule has scenario checks in `SelfTest.swift` (named after the rule)
that fail the build if the rule is broken.

## What it's for

Reach apps and windows by **reading and pressing keys**, not by recognising
icons. Everything is a readable row, every row has a letter, and a click
never surprises you.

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
- 1e. What shows where is decided in one place (`Ownership.compose`);
  views only draw its answer.

## Rule 2 — Clicks

- 2a. A click on an app or window row brings it forward **as it is**.
- 2b. A click on a group or layout (its card, or one of its windows there)
  **brings that arrangement back**: its windows come out of the Dock, move
  back to where it had them, and come forward together; the one you clicked
  ends up in front. Switching between two arrangements that share windows
  is just clicking one, then the other.
- 2c. With "Click again to minimize" on, a click on something already in
  front minimizes the same windows.
- 2d. A letter key or Return in search does the same as a click.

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
  or snapped into another arrangement right now.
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

## Rule 5 — Space for the dock

- 5a. With "Keep space for it" on, windows don't sit under the dock: one
  against the left edge gives up its left part, others slide right.
- 5b. Never while a mouse button is down, and never a window that is
  minimizing, coming back, or minimized.
- 5c. An app that keeps moving its window back is left alone for a while.

## Rule 6 — Show desktop

- 6a. One click minimizes every window on this desktop; the button then
  reads "Bring windows back", and the next click un-minimizes exactly those.
- 6b. Every window really goes, and really comes back: each is checked
  and asked again if its app was slow or ignored it, and any window still
  showing after that is swept up too.
- 6c. A click while windows are still going away isn't lost: it brings them
  back as soon as they're all away.
- 6d. Bringing an app forward yourself, or switching desktops, ends it: the
  button reads "Show desktop" again.
