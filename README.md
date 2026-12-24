<div align="center">
<img src="Resources/AppIcon-preview.png" width="112" alt="">

# WrightDock

**The dock you read.** Your apps and their windows as rows with names,
at the side of the screen, and windows that come and go together.

[**Download**](https://github.com/Lost-Document/WrightDock/releases/latest/download/WrightDock.dmg) ·
[What's new](CHANGELOG.md) ·
[How it behaves](docs/BEHAVIOUR.md) ·
[Buy me a coffee](https://buymeacoffee.com/osama_jabbar)

Free and open source, for macOS 14 and later, Apple silicon and Intel.
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
  <img src="docs/images/hero-light.png" alt="The dock open at the right of the screen, listing a split of Safari, TextEdit and Finder that's tiled on screen">
</picture>

It rests as a strip of icons, on the right or the left. Point at it and it opens into a list: what's
running on top, your own apps, folders and files below.

## Solo: one thing at a time

Turn on **Solo** and what you pick is what's on screen. Everything else is
hidden, not closed, and one click brings it back. ⌥-click to add an app beside
what's already out.

![Picking Preview, then Safari, from a crowded screen: each time everything else goes away. An ⌥-click then puts TextEdit beside Safari](docs/images/solo.gif)

## Splits: windows that stay together

Drag one app onto another and they become a **split**, tiled side by side. Drag
in a third, or up to six. Pull the bars between them to change sizes. One click
on the split puts all of it away, one click brings all of it back, and dragging
a window out lets it go.

![Dragging TextEdit onto Safari, adding Finder, resizing with the bar between them, then hiding and showing the whole split](docs/images/splits.gif)

**And each window keeps its own place.** A split doesn't take your windows over.
Click one app in it and that window comes out by itself, at the size and place
you last had it. Click the split and the arrangement is back, just as it was.
Move things around in either: both are remembered.

![From a split, clicking Safari brings it out by itself at its own size, then TextEdit, which is moved. The split comes back tiled, and TextEdit alone is again where it was left](docs/images/places.gif)

## Everything a key away

⌥Space and type, then Return. Or keep ⌥ held and every row shows a letter:
press it to go there.

![Searching for Dictionary and opening it, then going to Safari by its letter](docs/images/search.gif)

If you'd rather Tab, the dock can be your **⌥Tab or ⌘Tab** too. ⌥\` goes back
to the window you were in before.

![Holding ⌥ and pressing Tab to step through the running apps in the dock](docs/images/switcher.gif)

## Snapping that thinks of the other window

Drag a window to an edge or a corner. Outlines show where it goes, and where
the others will make room. ⌃⌥ with the arrows does the same from the keyboard,
once you turn that on.

![Dragging TextEdit to the left edge while Safari takes the right half](docs/images/snap.gif)

## Make it yours

Keep it a strip, hide it until you reach the edge, or leave it open. Choose the
side, the text size, the spacing and the width. What you change shows right away.

![Leaving the dock open, making its text larger and its background see-through, then turning on Solo](docs/images/settings.gif)

Each setting says what it does, and most of the extras are off until you turn
them on:

- **Click again puts it away**: clicking the app in front hides it.
- **Red button** quits an app with its last window. **Green button** fills the
  screen without a new desktop.
- **Hide the macOS Dock** while WrightDock runs. You get it back when you quit.

The everyday ones are in the menu bar as well, and a right-click on any row has
what you can do with that app.

<table><tr>
<td><img src="docs/images/menubar.png" alt="The menu bar menu: Search, Show Desktop, Solo, Arrange Front Window, Save Windows as Layout, how the dock rests, and Settings"></td>
<td><img src="docs/images/rowmenu.png" alt="The right-click menu of Safari's row: Show, Add Beside What's Out, New Window, Move and Resize, Options, Hide and Quit"></td>
</tr></table>

**Save Windows as Layout** remembers which windows are where, and gives you a
row that opens them all again.

## Install

1. [Download it](https://github.com/Lost-Document/WrightDock/releases/latest/download/WrightDock.dmg),
   open the disk image, and drag WrightDock to Applications.
2. Open it. macOS will say it can't check who made it: I'm not in Apple's paid
   developer program, so Apple hasn't looked at it. Click **Done**.
3. Go to **System Settings → Privacy & Security**, scroll down, and click
   **Open Anyway** beside WrightDock. You only do this once.
4. Allow **Accessibility** when it asks. That's how it lists and moves windows.

It keeps itself up to date from then on. If you'd rather not run something
Apple hasn't checked, you can [build it yourself](CONTRIBUTING.md).

**To remove it**, quit it from its menu bar icon and put the app in the Trash.
Quitting gives you the macOS Dock back.

## Privacy

Nothing about you or your Mac leaves it. There are no accounts, no analytics
and no ads. The only thing it uses the internet for is asking GitHub once a day
whether there's a new version, which you can turn off. It asks for
Accessibility and nothing else: no Screen Recording.

## Good to know

- It's made and used on current macOS. Versions 14 and 15, Intel Macs and a
  second display should work, but haven't been tried much. If something is off,
  [tell me](https://github.com/Lost-Document/WrightDock/issues).
- The dock is on the main display only.
- With a second display on the same side as the dock, macOS can't keep the icon
  strip's space free. WrightDock's own tiling stays clear of it; a window you
  zoom yourself may go under it.

## Support

WrightDock is free. If it makes your day at the Mac a little calmer, you can
[buy me a coffee](https://buymeacoffee.com/osama_jabbar) ☕

## Contributing

Bug reports and ideas are welcome in [issues](https://github.com/Lost-Document/WrightDock/issues).
[CONTRIBUTING.md](CONTRIBUTING.md) says how to build it and where things are.

[MIT license](LICENSE). Updates by [Sparkle](https://sparkle-project.org).
