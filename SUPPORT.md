<!-- DRAFT for review: not yet approved for publication. -->

# Tiles Support

Tiles is free and open source, a SOULSPCE Collective product. Support happens in the open, on GitHub.

- **Ask a question or report a bug:** <https://github.com/vannaenae/tiles/issues>
- **Report a security problem privately:** <https://github.com/vannaenae/tiles/security/advisories/new> (see the [security policy](https://github.com/vannaenae/tiles/blob/main/SECURITY.md))
- **Something you can't post in public:** <info@soulspcecollective.com>

Before you open an issue, search the existing ones. Someone may have already found the answer.

## Install Tiles

Tiles needs macOS 13 Ventura or later. It runs on Apple silicon and Intel Macs.

**Terminal (easiest).** Paste this into Terminal. It downloads the latest Tiles, puts it in Applications and opens it.

```bash
curl -fsSL https://github.com/vannaenae/tiles/releases/latest/download/install.sh | bash
```

**Homebrew.**

```bash
brew tap vannaenae/tiles https://github.com/vannaenae/tiles
brew install --cask vannaenae/tiles/tiles
```

**Download.** Get the zip from [Releases](https://github.com/vannaenae/tiles/releases), unzip it and drag `Tiles.app` to Applications. Tiles is signed by its developer but not notarized by Apple, so macOS asks you to confirm the first time:

- **macOS 15 or later:** open Tiles and close the warning. Then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
- **macOS 13 and 14:** right-click `Tiles.app`, choose **Open**, then **Open** again.

The Terminal and Homebrew installs skip this step. If macOS still refuses, run:

```bash
xattr -dr com.apple.quarantine /Applications/Tiles.app
```

## Allow Accessibility access

Tiles needs the macOS Accessibility permission to read where your windows are and to move them. On first launch, Tiles asks you to switch it on in **System Settings → Privacy & Security → Accessibility**. Once you do, Tiles starts on its own.

Tiles doesn't need screen recording. Launch at Login is optional.

## First steps

- New windows tile the moment they open. Tiles lives in the menu bar, the Dock or both.
- Press **⌃⌥Space** (Control + Option + Space) to try the next layout.
- Press **⌃⌥** + arrow keys to move focus between windows, and **⌃⌥⇧** + arrows to swap them.
- Press **⌃⌥F** to float or tile the focused window.
- Open **Open Tiles…** (⌘, from the menu) for the dashboard and settings. Turn on **Launch at login** in **General**.
- Unplug or plug in a monitor whenever you like. Tiles keeps a separate view for each set of screens and brings the right one back. See **Settings → Setups**.
- Every setting is also in the file `~/.config/tiles/config.json`, if you prefer editing text.

## Common fixes

### Accessibility is switched on, but nothing moves

macOS sometimes keeps an old permission entry that no longer matches the app.

1. Click **Reset** on the Tiles dashboard, or choose **Already Allowed? Reset Permission…** from the Tiles menu.
2. Switch Tiles on again in **System Settings → Privacy & Security → Accessibility**.
3. Still stuck? Remove Tiles from that list with **−**, add it again with **+** (from your Applications folder), then choose **Restart Tiles** from the Tiles menu.

This often happens after you build Tiles from source or switch between install methods.

### Some windows don't tile

- Windows in native full screen are left alone.
- Tiles tiles the current Space only.
- Stage Manager should be off, and so should macOS's own window tiling (System Settings → Desktop & Dock → Windows). The dashboard tells you when either is on.
- Check whether the window is floating: press **⌃⌥F**, or look at your app rules in **Settings → App Rules**.
- Check that tiling is on: press **⌃⌥T**, or see **Tiling On** in the menu.
- Press **⌃⌥R** to retile everything.

### Windows disappeared

They are probably on another desktop. Press **⌃⌥1** to go back to desktop 1. The menu bar and dashboard show which desktops hold windows. Turning tiling off or quitting Tiles always brings every window back.

### My windows came back in the wrong place

- Press **⌃⌥Z** to undo, within two minutes and before you move anything else.
- Arrange them how you want, then press **⌃⌥S**. That view is now kept for these screens and always comes back exactly like that.
- To go back to **The way I last left it**, change **Comes back** in **Settings → Setups**. The trash button there forgets a setup for screens that aren't connected right now.
- An app that's closed can't be put back. If you kept this view with **⌃⌥S**, its window goes to its old place the next time the view comes back. Otherwise put it where you want it, and Tiles remembers that.

### The menu bar says "Config error"

Your config file has a mistake in it, often a missing comma or quote.

1. Open the Tiles menu. The ⚠︎ line shows what went wrong.
2. Click that line to open the file, fix the mistake and save. Tiles reloads it as soon as you save.
3. To start over, delete `~/.config/tiles/config.json` and choose **Restart Tiles** from the Tiles menu.

If you change a setting in the app while the file still has the mistake, Tiles writes a working file and keeps yours beside it, as `config.broken-….json` in `~/.config/tiles`.

### A shortcut doesn't work

If macOS already uses a shortcut, the Tiles menu shows a line such as **⚠︎ ⌃⌥X is used by macOS**. Tiles can't always tell when another app uses the same one.

- Change the Tiles shortcut in **Settings → Shortcuts**, or in the `hotkeys` section of the config file.
- Or change or quit the other app.
- Shortcuts follow your keyboard: ⌃⌥Z is the key marked Z, on any layout.

### Updates

- Tiles checks GitHub once a day and shows **Install Tiles x.y.z and Reopen** in the menu when there's a new version.
- To check now, go to **Settings → General → Updates** and click **Check Now**, then **Install Tiles x.y.z**.
- Tiles only installs updates signed by the Tiles developer. If a download isn't, Tiles won't install it. If the new version can't be put in place, the old one goes back.
- You can also update by running the Terminal install line again, or with `brew upgrade --cask --greedy tiles`.
- To turn off automatic checks, switch off **Check for updates automatically** in the same place.

If Tiles stops moving windows after an update, follow the Accessibility steps above.

## Is Tiles working?

The `tiles` command shows what Tiles is doing, as JSON. The install script and Homebrew add it for you.

```bash
tiles status
```

If Terminal says the command isn't found, use the copy inside the app:

```bash
/Applications/Tiles.app/Contents/Resources/tiles status
```

It shows the version, whether Tiles has permission, whether tiling is on, each display's layout, desktop and window count, and a plain-language `problem` if something is wrong. Check it before deciding Tiles is broken.

## Report a bug

Open an issue at <https://github.com/vannaenae/tiles/issues> and include:

- **Tiles version** (in **Settings → About**, or in `tiles status`);
- **macOS version** (Apple menu → **About This Mac**);
- **the output of `tiles status`**;
- your displays, for example "MacBook Air plus a 34-inch ultrawide";
- what you did, what you expected, and what happened instead;
- the relevant part of `~/.config/tiles/config.json`, if you changed it.

Issues are public. `tiles status` includes your displays' names but no window titles. Read anything before you paste it and remove what you'd rather keep private.

## Uninstall Tiles

First, turn off **Launch at login** in **Settings → General** if you turned it on.

**If you installed with Terminal:**

```bash
curl -fsSL https://github.com/vannaenae/tiles/releases/latest/download/install.sh | bash -s uninstall
```

This quits Tiles and removes the app, the `tiles` command and its preferences. Your settings and setups stay, so delete them too if you want:

```bash
rm -rf ~/.config/tiles "$HOME/Library/Application Support/Tiles"
```

**If you installed with Homebrew:**

```bash
brew uninstall --zap --cask tiles
```

`--zap` also removes your settings and setups.

**If you installed by hand:** quit Tiles, drag `Tiles.app` from Applications to the Trash (Bin), then delete `~/.config/tiles` and `~/Library/Application Support/Tiles`.

If you didn't use the Terminal command, clear its preferences too:

```bash
defaults delete io.github.vannaenae.tiles
```

Finally, you can remove Tiles from **System Settings → Privacy & Security → Accessibility**.

## More

- [Privacy Policy](https://the-tiles.vercel.app/privacy.html)
- [Terms of Use](https://the-tiles.vercel.app/terms.html)
- [Source code and documentation](https://github.com/vannaenae/tiles)
