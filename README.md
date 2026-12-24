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
  <img src="docs/images/hero-light.png" alt="The dock open at the right of the screen, with a split of Safari, Notes and Calendar tiled beside it">
</picture>

It rests as a strip of icons, on the right or the left. Point at it and it opens into a list: what's
running on top, your own apps, folders and files below.

## Windows that stay together

Drag one app onto another and they become a **split**. One click brings all of
it out, one click puts it away. ⌥-click another app to add it, drag the bars
to change sizes, drag a window out to let it go.

![Bringing out a split, adding a third app, resizing the panes, and putting it all away](docs/images/splits.gif)

## Everything a key away

⌥Space and type. Or hold ⌥ and press the letter beside a row.

![Searching for Calendar, then picking Mail by its letter](docs/images/search.gif)

## Snapping that thinks of the other window

Drag a window to an edge. Outlines show where it goes, and where the others
will make room.

![Dragging Notes to the left edge while Safari takes the right half](docs/images/snap.gif)

## And also

- **Solo**: what you pick is what's on screen; everything else is hidden.
- **Layouts**: save how your windows are, and open it again as one row.
- **Switcher**: the dock as your ⌥Tab or ⌘Tab, and ⌥\` to go back.
- **Arranging keys**: halves, thirds and corners with ⌃⌥ and the arrows.
- **Red button** that can quit an app with its last window, and a **green
  button** that can fill the screen without a new desktop.
- **A menu bar menu** for the everyday switches, without opening Settings.
- **Instead of the macOS Dock**, if you like: it can hide it, and puts it back
  when it quits.

Most of these are off until you turn them on in Settings.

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
- The pictures here are drawn by the app's own dock, over made-up windows.

## Support

WrightDock is free. If it makes your day at the Mac a little calmer, you can
[buy me a coffee](https://buymeacoffee.com/osama_jabbar) ☕

## Contributing

Bug reports and ideas are welcome in [issues](https://github.com/Lost-Document/WrightDock/issues).
[CONTRIBUTING.md](CONTRIBUTING.md) says how to build it and where things are.

[MIT license](LICENSE). Updates by [Sparkle](https://sparkle-project.org).
