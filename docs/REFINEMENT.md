# Refinement plan

A proposal, not yet rules. What we agree on moves into `BEHAVIOUR.md`
(with checks) before any code changes, one piece at a time.

## The aim

The dock should feel **boring in the best way**: you never wonder what a
click will do, never lose a window, and never have to remember where you
left something, because the dock remembers for you.

## Six principles

These would go at the top of `BEHAVIOUR.md` and every rule must fit them.

1. **Nothing moves unless you moved it.** Rows keep their place. No
   sorting by recent use, and no row jumps while your pointer is on the
   dock: changes wait until you leave, or slide in below.
2. **Every action answers.** Whatever a click does, you see it happen:
   the row reacts at once, and anything that touches more than one window
   says so in a short line at the bottom ("6 windows put away").
3. **Everything can be undone.** That same line offers Undo for a few
   seconds, and ⌘Z on the dock undoes the last thing it did to your
   windows: minimize, show desktop, bring back a layout, quit.
4. **Nothing is lost.** A minimized or hidden window is always a row you
   can read, under its app, dimmed. The dock never makes a window
   disappear without leaving a row for it.
5. **One look tells you the state.** Each row has a single mark: in front
   / showing / put away / not running. Not several icons that each mean a
   little.
6. **Keys do everything clicks do.** Every row has a letter, and so does
   every action.

## Everyday situations

How each one goes today, and what the plan changes.

| Situation | Today | Planned |
|---|---|---|
| "Where was I?" after a distraction | Find the app, find the window | **Back**: one key (and a row at the top) returns to the window you were in before, then the one before that |
| "I need only this, nothing else" | Show desktop, then click it | **Focus**: ⌥-click a row (or its letter + F) puts every other window away; again brings them back |
| "I want this next to that" | Drag and snap the windows by hand | **Pair**: drag a window row onto another row: they're snapped side by side as a group |
| "I'll come back to this later" | Minimize it, then lose it among others | **Later**: drag a window to a Later shelf at the bottom: put away, listed by title, one click returns it to where it was |
| "Switching from work to email" | Click the other layout; the first stays out | Your choice (see Decisions): the first one is put away, or stays |
| "Which window was it?" | Scroll rows | **Search windows**: typing finds window titles, layouts and groups, not only apps |
| "I need another window of this app" | Use the app's menu | ⌘-click an app row opens a new window |
| "Did I miss something?" | Look for the red badge | Readable count after the name: "Mail · 3" |
| "I restarted the Mac" | Everything is gone | Layouts you had out can be brought back with one click ("Restore last session") |
| "What did I just do?" | No way to tell | The answer line, and Undo |

## Order of work

**Phase 1: Trust.** Make what exists completely predictable first.
- Rows don't move under the pointer (principle 1).
- The answer line, with Undo (2, 3).
- One clear state mark per row (5).
- Go through every click, key, and menu item with the debug channel and
  write down what each one does in `BEHAVIOUR.md`. Anything that
  surprises us gets fixed.

**Phase 2: Flow.** Back, Focus, Pair, searching windows, ⌘-click for a
new window.

**Phase 3: Memory.** The Later shelf, restoring the last session, counts
after names.

## Decisions for you

1. Bringing back a layout while another is out: put the other one away,
   or leave it out?
2. Show desktop: keep it as is, or replace it with Focus, which keeps
   one window out?
3. The answer line: always, or only for actions on several windows?
4. Should Later remember windows across a restart (reopening the app's
   file or page), or only while the app keeps running?
