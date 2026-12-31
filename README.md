<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/banner-dark.png">
    <img src="docs/banner-light.png" width="640" alt="DropShelf banner">
  </picture>
</p>

<h1 align="center">DropShelf</h1>

<p align="center">
  A floating shelf for macOS to temporarily park files, images, text and links.<br>
  Drop things onto it, then drag them out again or send them off.
</p>

<p align="center">
  <a href="https://github.com/Horn2208/DropShelf/releases"><img src="https://img.shields.io/github/v/release/Horn2208/DropShelf?label=release&color=2563EB" alt="Latest release"></a>
  <a href="https://github.com/Horn2208/DropShelf/releases"><img src="https://img.shields.io/github/downloads/Horn2208/DropShelf/total?color=2563EB" alt="Downloads"></a>
  <a href="#requirements"><img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14 and newer"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-blue" alt="License PolyForm Noncommercial 1.0.0"></a>
</p>

<p align="center">
  <img src="docs/screenshots/shelf-empty.png" width="300" alt="Empty shelf with the prompt to drag files here">
  <img src="docs/screenshots/history-empty.png" width="300" alt="Empty history panel">
  <img src="docs/screenshots/clipboard-empty.png" width="300" alt="Empty clipboard history with search field">
</p>

<p align="center">
  <img src="docs/screenshots/share-menu.png" width="300" alt="Share menu for a test spreadsheet file">
  <img src="docs/screenshots/clipboard-filled.png" width="300" alt="Clipboard history with sample text entries">
</p>

<p align="center">
  <img src="docs/screenshots/settings-general.png" width="420" alt="Settings window, General tab, with launch at login and update check">
</p>

DropShelf is a small macOS menu bar app. Drop things onto a floating shelf, then drag them out again somewhere else or send them off. Free for noncommercial use, no account, no subscription.

## Install

Download the DMG from the [Releases](https://github.com/Horn2208/DropShelf/releases) page and drag DropShelf to `/Applications`. The app is signed with a Developer ID and notarized by Apple, so it opens normally.

## Features

- **Floating shelf** with a glass look, visible on all Spaces, freely movable
- **Drag in and out** of files, images, text and URLs, singly or as a stack (hold Option to copy)
- **Text and link cards**: a link shows its address and a dropped text or note its first lines, read from the file only, nothing is loaded from the internet. Dragged out on its own, a link also offers its address and a text its content to apps that take text
- **Send** via AirDrop, Messages, Mail and Share…
- **Select** several files in the large shelf window by dragging a selection rectangle like in Finder (⇧/⌘ to extend, auto-scroll at the edges), then drag the whole selection out together
- **Actions**: Quick Look (Space), compress as ZIP, reveal in Finder, copy paths. "Compress as ZIP" in the right-click menu packs all selected files together
- **One-click buttons** for "Merge PDF" ("PDF zusammenfügen", two or more PDFs or images into one PDF) and "Remove background" ("Hintergrund entfernen", one new PNG per image); both are off by default, turn them on in Settings
- **Save to a folder** ("In Ordner speichern"): one click copies the files to Downloads, to a folder of your choice, or asks each time. Existing files are never overwritten; off by default, turn it on in Settings
- **Copy text** ("Text kopieren"): reads the text in an image or PDF offline and puts it on the clipboard; a QR code with a web address in an image lands on the shelf as a link. Off by default as a button, also in the "Edit" ("Bearbeiten") menu
- **Suggestions after a drop**: up to three buttons under the shelf, depending on the files: convert HEIC to JPG, merge PDFs, unpack archives, payment QR, link QR, copy text or rename. Nothing starts without a click (or the keys 1–3 while the shelf is active); you can turn this off in Settings
- **Recognize text** ("Text erkennen …" in the "Edit" menu): a window with the image or PDF next to the recognized text, which you can edit, then copy (⇧⌘C) or save to the shelf as a `.txt` file (⌘S); of long PDFs only the first 20 pages are read
- **Payment QR from an invoice** ("Bezahl-QR …" in the "Edit" menu): reads recipient, IBAN, amount and purpose from an image or PDF (first 5 pages) and builds an EPC/SEPA QR code. It looks for German invoice labels. Every value can be edited, uncertain ones are marked, and there is no code without a recipient and a valid IBAN. DropShelf never triggers a payment: compare the values with the invoice yourself
- **Link to QR code** ("QR-Code …" in the "Edit" menu, for a web link on the shelf): copy the code (⇧⌘C) or add it to the shelf as a PNG (⌘S)
- **File name suggestions** ("Namen vorschlagen …" in the "Edit" menu): builds a name from the date, sender and kind of a German invoice or scanned document. It only fills the name field; nothing is renamed until you press Return, and existing files are not overwritten
- **Optimize** ("Optimieren"): make images and PDFs smaller, or only remove metadata such as the location from images, PDFs and videos. You always get a new file, the original stays. Off by default as a button, also in the "Edit" menu
- **Notes**: write a note straight onto a shelf, from the pencil button on an empty shelf or "Neue Notiz" in the menu bar; "Fertig" (⌘⏎) or closing the window saves it to the shelf as a `.txt` file named after its first line
- **Pin and name shelves**: a pinned shelf never closes on its own when empty; double-click the label under the files (or right-click it) to name the shelf. Name and pin survive a restart and come back when you restore the shelf from the history
- **Unpack** archives (ZIP, RAR, 7z, tar, gz and more) into the shelf from the right-click menu
- **Finder integration**: right-click files in Finder for "New Shelf" ("Neues Shelf"), "Unpack" ("Entpacken") and "Add as ZIP to Shelf" ("Als ZIP ins Shelf") (turn the extension on once, see below)
- **Names and types are kept**: dropped files keep their name and extension
- **Convert** files from the context menu: text, images, audio, video, PDF and fonts, with optional replace-in-shelf
- **Edit** from the context menu: merge PDFs and images into one PDF, compress PDFs, reorder, rotate, delete and extract PDF pages, trim audio and video, shrink a video to 10 MB, 25 MB or a small 720p version, remove image backgrounds
- **Editor windows** (trim, edit image, manage pages): a large preview with the controls beside it; the trim window has its own timeline with frames or a waveform, start and end handles and a playhead
- **Results are not lost**: if you close a shelf while a conversion or edit is still running, the result lands in the active shelf, or a new one
- **Rename** a file by clicking its name on the shelf
- **History** of previous shelves
- **Clipboard history** with a choice of how long unpinned text and links are kept: 1 hour, 24 hours (default), 7 days or never deleted; ⌥⏎ pastes the selected entry as plain text (a link as its address, files as their paths)
- **Clean links** (on by default): tracking parameters such as `utm_*`, `fbclid` or `gclid` are removed from links you drag onto a shelf or paste from the history. The system clipboard is left unchanged and short links are not resolved; you can turn this off in Settings
- **Shake to open**: shake the mouse while dragging a file and a shelf opens at the pointer
- **Smooth movement**: the shelf opens and closes with a spring, glides on when you let go of it with momentum and bounces softly off the screen edges (off with "Reduce motion" or when animations are turned off)
- **Fast with many files**: dropping many files at once is noticeably smoother
- **Menu bar icon**: an arrow into a bowl
- **Name card**: in Settings your name sits on an ID-style card with a lanyard, a brushed-aluminium clip and a faint brushed-aluminium texture on the front; drag it, let it swing, flip it (a welcome window asks for your name on first launch)
- **Settings**: subtle DropShelf watermark, appearance (System / Light / Dark), auto-close, "Clear shelf?" prompt after AirDrop, glass intensity, file format pills (extra formats grouped by image, document and media), animations (respects "Reduce motion"), launch at login
- **Consistent rounded corners**: continuous (Apple-icon style) corners everywhere, including the app icon
- Opening DropShelf via Spotlight or reopening it shows Settings; closing the window does not quit the app. Cached shelf files are cleaned up once a day.

## Keyboard shortcuts

| Action | Default |
|---|---|
| New shelf at the mouse | ⌃⌥Space |
| Send the active shelf via AirDrop | ⌃⌥A |
| Open history | ⌃⌥V |
| New shelf from the clipboard | ⌃⌥C |
| Open clipboard history | ⌃V |
| Paste as plain text (inside the clipboard history) | ⌥⏎ |
| Add the Finder selection to the shelf | ⌃⌥F |

Global shortcuts can be re-recorded under Settings › Shortcuts (they need at least ⌃, ⌥ or ⌘) or turned off.

## Requirements

- macOS 14 or later
- To build from source: Xcode (Swift 6) and [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Privacy & security

- The clipboard history is on by default. It is stored locally in the app's sandbox container, at `~/Library/Containers/com.horn2208.DropShelf/Data/Library/Application Support/DropShelf/clipboard/`.
- Unpinned text and links expire after 24 hours by default. You can choose 1 hour, 7 days or never instead; with "never", copied passwords and other confidential text stay on disk until you delete them.
- Entries that password managers mark as concealed or transient are skipped, and copies from the Passwords app and Keychain Access are always ignored. Passwords copied from sources that don't mark them, such as notes or some browser extensions, may still be recorded. Use "Pause 5 minutes" in Settings in that case.
- The history is excluded from backups and can be cleared in Settings.
- The Accessibility permission is optional. It is only needed for pasting directly into the previous app when you pick a history entry, and for shake-to-open. Without it, picking an entry just copies it.
- Text recognition runs on your Mac. With suggestions on, dropped images and PDFs are read automatically to find fitting actions (text is not searched for when more than five are on the shelf).
- Invoice data read for a payment QR code is neither logged nor stored. A copied payment code is marked as concealed, so the clipboard history skips it.
- The app makes one kind of network request for updates: Sparkle reads the update feed (`appcast.xml`) from GitHub, at most once a day at launch. You can turn this off in Settings › General ("Automatisch nach Updates suchen"), or check manually. An update is only downloaded and installed after you confirm it.
- Updates are checked against an EdDSA signature (`SUPublicEDKey` in `Info.plist`) before they are installed.
- The app and DMG are signed with a Developer ID and notarized by Apple. Build from source if you prefer.

## Updates

DropShelf updates itself with [Sparkle](https://sparkle-project.org). On launch (at most once a day, if enabled) it checks for a newer version. You can also check at any time under Settings › General › "Jetzt prüfen". A glass-style update window shows the release notes with "Update" and "Not now"; the update is downloaded and installed after you confirm.

### Finder extension

Settings › Permissions shows whether the extension is on; the "Einschalten…" button there opens the system's extension management. Turn it on once (if the button does not open anything, go there by hand):

- macOS 15.2 or later: System Settings › General › Login Items & Extensions › Extensions › By App › ⓘ next to DropShelf › switch it on (or By Category › Finder).
- macOS 14: System Settings › Privacy & Security › Extensions › Added Extensions › tick DropShelf.

## Permissions

- **Accessibility** (optional): for shake detection (it reads mouse movement only) and for pasting a clipboard history entry directly into the previous app.
- **Automation (Finder)**: macOS asks for it when you add the Finder selection with its shortcut.
- The other keyboard shortcuts need no permission.

## Sandbox

DropShelf runs in the App Sandbox. File access goes through files the user dropped and security-scoped bookmarks, so shelves survive a restart. Its entitlements also include read-only access to the whole file system (a sandbox exception), read and write access to Downloads and Apple Events to Finder. The only network access is the update check against GitHub and, after you confirm, the update download. Audio and image conversion use statically linked open-source codec libraries (Ogg/Vorbis, Opus, FLAC, LAME, WebP, WavPack); see [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md).

## Build from source

```sh
xcodegen
xcodebuild -project DropShelf.xcodeproj -scheme DropShelf -configuration Release -derivedDataPath build build
```

The app ends up in `build/Build/Products/Release/DropShelf.app`. For launch at login to work reliably, copy it to `/Applications`. The icon can be regenerated with `swift scripts/make-icon.swift`.

The "Troll" build variants use a bundled sound and image that are not included in this repository, so those targets do not build from a clone.

## License

Source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE). Free for personal and other noncommercial use. Commercial use is not permitted.

© 2026 Lennet Schierhorn (Horn2208)
