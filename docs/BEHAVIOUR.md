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

## Rule 1 — Every window has exactly one home

A window shows in one place only. Its home, by priority:

1. an **open layout** it belongs to,
2. else a **group** it's in,
3. else its **app row**.

- 1a. An app row lists only the windows that aren't at home elsewhere. With
  one such window left, no list: the row stands for that window.
- 1b. An app row leaves the pinned list, its folder and Open only when
  **all** of its windows on this desktop are at home elsewhere.
- 1c. A window leaving a group or layout goes back to its app row, and the
  app row comes back where it was. Nothing is forgotten.
- 1d. What owns which window is decided in one place
  (`Ownership.compose`); views only draw its answer.

## Rule 2 — Clicks

- 2a. A click on any row brings its windows forward **as they are**. It never
  moves or resizes a window.
- 2b. With "Click again to minimize" on, a click on a row that is already in
  front minimizes the same windows.
- 2c. Windows are moved only when you ask: opening a closed layout, or
  "Put windows back in place".
- 2d. A letter key or Return in search does the same as a click.

## Rule 3 — Groups

- 3a. Windows form a group only when really snapped: edges touching (a gap
  of up to 16pt) along most of an edge. Overlapping never joins a group.
- 3b. A group forms or breaks only after holding for two checks, and never
  while a mouse button is down.
- 3c. Minimizing or hiding windows keeps their group; closing one doesn't.
- 3d. Mission Control and other animations never form a group.

## Rule 4 — Layouts

- 4a. A closed layout is a row with a map of its arrangement. Clicking it
  starts apps that aren't running, brings back minimized windows, and puts
  each window in place.
- 4b. A layout opens when you open it, or when a group is arranged exactly as
  it is. From then on it holds **those windows** (not positions).
- 4c. An open layout is **one card in the layout's own place**: its windows,
  plus any group one of them has joined. That group isn't shown again.
- 4d. It closes when none of its windows is snapped to anything any more, or
  they're all closed, or you choose Close layout. Just opened, it gets a few
  seconds for its group to be noticed.
- 4e. On another desktop it stays open, out of sight, and shows again when
  you're back.
- 4f. Closed by hand while still arranged, it doesn't reopen until its
  windows have been apart.

## Rule 5 — Space for the dock

- 5a. With "Keep space for it" on, windows don't sit under the dock: one
  against the left edge gives up its left part, others slide right.
- 5b. Never while a mouse button is down, and never a window that is
  minimizing, coming back, or minimized.
- 5c. An app that keeps moving its window back is left alone for a while.
