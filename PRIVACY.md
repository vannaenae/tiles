<!-- DRAFT for legal review: not yet approved for publication. -->

# Tiles Privacy Policy

**Effective 22 December 2026**

Tiles is a free, open-source window manager for Mac. It is a SOULSPCE Collective product. This policy covers the Tiles app and the Tiles website at <https://the-tiles.vercel.app/>. In this policy, "we" and "us" means SOULSPCE Collective.

## The short version

**Tiles collects nothing.**

- There is no account and no sign-in.
- There are no ads and no in-app purchases.
- There is no analytics, no telemetry and no crash reporting.
- Your settings stay on your Mac.
- The only network traffic is for updates from GitHub, and you can turn the automatic check off.
- We never collect, sell or share your personal data.

The rest of this page gives the details.

## What stays on your Mac

Tiles saves a few files on your Mac so it can remember your setup. They never leave your Mac unless you copy or share them yourself.

| File | What's in it |
|---|---|
| `~/.config/tiles/config.json` | Your settings, app rules and keyboard shortcuts. |
| `~/.config/tiles/config.broken-….json` | A copy of your own settings file, kept if it had a mistake in it and Tiles had to write a new one. |
| `~/.config/tiles/profiles/` | Settings snapshots that you save as profiles, and one Tiles makes before you apply a profile or import settings. |
| `~/Library/Application Support/Tiles/scenes.json` | Your setups, one for each set of screens: display IDs and names, the name you give the setup, when it was saved, whether you've kept it exactly as it is, which display is the Mac's own, the desktop each display was showing, its layouts and how its space is split, and for each window its app's bundle identifier (such as `com.apple.Safari`), its desktop, its width and which window it shares a tile with. Never window titles, and never what's in a window. If this file can't be read, Tiles keeps a copy next to it as `scenes.unreadable.json`. |
| `~/Library/Application Support/Tiles/status.json` | What Tiles is doing right now: its version, process number, mode and current phase, whether tiling is on, any update or settings problem, your displays' names, their layouts, desktops and window counts, and counts of the trackpad gestures it has noticed. Tiles writes it while running and deletes it when it quits. |
| `~/Library/Preferences/io.github.vannaenae.tiles.plist` | Small things macOS keeps for every app, such as whether you've seen the welcome tour and which warnings you've hidden. |

If you export your settings, the file goes wherever you choose to save it.

When you install an update, the downloaded copy sits in macOS's temporary folder. From version 0.11.1, Tiles deletes it the next time it opens. macOS also keeps a line in its system log if your settings file or Launch at Login has a problem.

We can't see any of these files. You can open, edit or delete them at any time.

## Permissions and why Tiles needs them

**Accessibility.** Tiles uses the macOS Accessibility permission to read each window's position, size, app and title, what kind of window it is and whether it's minimised, full screen or in front, and to move and resize windows. Tiles can't tile without it. You can turn it off at any time in **System Settings → Privacy & Security → Accessibility**.

**Window titles.** Tiles reads window titles in memory only, to check app rules that use `titleContains` (for example, "float Finder windows whose title contains Copy"), to list windows when you search with the window finder, and to label the tabs when windows share a tile. Titles are never stored and never sent anywhere.

**Keyboard shortcuts.** Tiles registers global keyboard shortcuts so its commands work in any app. macOS tells Tiles when you press one of its own shortcuts, and when a modifier key such as ⌃, ⌥, ⇧ or ⌘ goes down or up, so it knows when you're holding ⌥ to pinch or scroll. It is never told which letters you type, and it records none of this.

**Mouse and trackpad.** Some features react to the pointer as you use it, such as dragging a window, focus follows mouse, pinching with ⌥ held, and scrolling with ⌃⌥ held in the Scrolling layout. Tiles handles these events as they happen and does not send them anywhere. macOS also tells Tiles about pinches made without ⌥. Tiles counts them and does nothing else with them. It keeps only counts of trackpad gestures, in `status.json` above.

**Apps and screens.** Tiles notices when apps open and quit, when displays come and go, and when the screen locks or sleeps, so it knows when to arrange windows and when to hold still. It doesn't keep a log of this or send it anywhere.

**Other window managers.** To warn you when something else is moving windows too, Tiles checks whether Stage Manager or macOS's own window tiling is on, and whether one of a few well-known window managers is running. It never sends the answer, and stores it only if you click **Hide** on a warning, so it can remember not to show that one again.

**Launch at Login (optional).** If you turn on Launch at Login, Tiles registers itself with macOS to open when you log in. You can turn it off in Tiles' settings or in **System Settings → General → Login Items**.

## Network: update checks

The only network traffic Tiles makes is for updates.

If **Check for updates automatically** is on, Tiles asks GitHub for the latest release when it launches, when you switch this on, once a day, and when you open **Settings → About**. If GitHub can't be reached, it tries again every 10 minutes until it can. It also asks when you click **Check Now** or **Check for Updates**. It contacts this address:

`https://api.github.com/repos/vannaenae/tiles/releases/latest`

When you click **Install**, Tiles downloads the new version from:

`https://github.com/vannaenae/tiles/releases/download/v<version>/Tiles.zip`

Before installing, Tiles checks that the download is signed by the Tiles developer (team ID GQ638955FB). If it isn't, Tiles doesn't install it.

These requests go to GitHub, Inc. Like any website, GitHub receives your IP address and standard request headers, and handles them under the [GitHub Privacy Statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement). Tiles adds no identifiers, no settings and nothing about your windows. From version 0.11.1, Tiles refuses cookies and keeps no network cache. In earlier versions, macOS could keep cookies that GitHub set when you installed an update, and send them back to GitHub with later checks. Version 0.11.1 deletes those cookies and the old cache the first time it opens.

**Turn it off:** in Tiles, go to **Settings → General → Updates** and switch off **Check for updates automatically**. Or set `"checkForUpdates": false` in `~/.config/tiles/config.json`. Update checks are on by default.

**Installing Tiles.** The install script and the Homebrew cask download Tiles from GitHub too, so GitHub handles those requests in the same way. Homebrew is a separate project with its own privacy policy.

**Mac App Store.** If you get Tiles from the Mac App Store, Apple handles the download under Apple's own privacy policy. Apple may give developers aggregated download figures that don't identify you.

## The website

The Tiles website is hosted on Vercel. Vercel may log visits, including your IP address, under the Vercel Privacy Policy. The site sets no cookies and has no analytics. If you pick a colour or dark mode on the site, your browser remembers that choice on your device and it isn't sent to us. To show the current version number, each page asks GitHub for the latest Tiles release, so GitHub also sees your IP address. Nothing else is loaded from other websites.

## Contacting us

If you open an issue or start a discussion on GitHub, it is public and handled under GitHub's terms. Please don't post anything private. Check `tiles status` output and config files before you paste them.

If you email us at <info@soulspcecollective.com>, we receive your email address and whatever you write. We use it only to reply to you.

## Children

Tiles is not directed at children. It collects no data from anyone, including children.

## Your rights and choices

Everything Tiles saves is on your Mac and under your control. The only personal data we could hold about you is in an email you've sent us, and you can write to us about that.

- **Turn off update checks:** Settings → General → Updates, or `"checkForUpdates": false` in the config file.
- **Remove Accessibility access:** System Settings → Privacy & Security → Accessibility.
- **Delete your data:** quit Tiles, delete `~/.config/tiles` and `~/Library/Application Support/Tiles`, and any settings files you exported. Then run `defaults delete io.github.vannaenae.tiles` in Terminal to clear its preferences.
- **Remove Tiles completely:** see the uninstall steps on the [Support page](https://the-tiles.vercel.app/support.html#uninstall-tiles). If you used the install script, run `curl -fsSL https://github.com/vannaenae/tiles/releases/latest/download/install.sh | bash -s uninstall`, which also clears its preferences. Then delete the two folders above.

Depending on where you live, you may have legal rights over your personal data, such as the right to complain to your local data protection authority. Those rights still apply.

## Changes to this policy

If Tiles changes how it handles data, we will update this policy first. We will change the effective date at the top and publish the new version on the website and in the [Tiles repository](https://github.com/vannaenae/tiles). The repository history shows every past version.

## Contact

- Publisher: SOULSPCE Collective
- Email: <info@soulspcecollective.com>
- Questions and issues: <https://github.com/vannaenae/tiles/issues>
- Security reports: <https://github.com/vannaenae/tiles/security/advisories/new>

## Appendix: App Store privacy answers

For the Mac App Store listing ("App Privacy" in App Store Connect):

| Question | Answer |
|---|---|
| Data collection | **Data Not Collected.** Tiles does not collect any data from this app. |
| Tracking | **No.** Tiles does not track you across apps or websites owned by other companies. |
| Third-party SDKs | None. |
| Privacy Policy URL | <https://the-tiles.vercel.app/privacy.html> |
| Support URL | <https://the-tiles.vercel.app/support.html> |

Notes for whoever fills in the form:

- Everything Tiles saves stays on the Mac. Apple counts data handled only on the device as not collected.
- The update check adds no identifiers and refuses cookies. If the App Store build leaves out the built-in updater, because the App Store delivers updates, then the App Store copy makes no network requests at all.
