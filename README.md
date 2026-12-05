# OmaPegui

OmaPegui is a clipboard history panel for the Omarchy shell. It slides up from the bottom edge of the screen as a strip of cards, newest on the left, with search, saved categories, and a context menu on every card. It does not capture anything itself: it shows the history that Omarchy's built-in clipboard plugin already records, and keeps its own copies of the clips you choose to save.

![OmaPegui, the clipboard strip](docs/hero.png)

![Saved categories](docs/categories.png)

![Context menu](docs/menu.png)

![Search](docs/search.png)

## Features

- A strip of cards along the bottom edge, one per clipboard entry, newest first, scrolling sideways.
- Each card shows what kind of item it is (text, link, image, color, code, files), how long ago it was copied, a preview, and a size.
- Type anywhere to filter. The search runs inside the tab that is open.
- Click a card to copy it and close the panel. Press Enter to paste it into the window that had focus.
- Right-click a card for Paste, Copy, Paste as plain text, Open link, Save to category, and Delete (saved clips only).
- Categories: save clips into named, colored tabs. A saved clip is its own copy, so it stays after Omarchy trims its history.
- Settings: manage your categories, pick a size, choose the tab it opens on and how many cards a tab lists.
- Keyboard and mouse both work for everything, including the menus.
- Follows the active Omarchy theme for colors and fonts.
- Clicking anywhere outside the strip closes it.

## Requirements

- Omarchy 4.5 or newer. Tested on Omarchy 4.6.0rc1 with Quickshell 0.3.2 and Hyprland 0.57.2; other versions are untested.
- Omarchy's built-in clipboard plugin (`omarchy.clipboard`) must stay enabled. OmaPegui reads the history file it writes (`~/.local/state/omarchy/clipboard-history.json`) and the images it saves.
- `wl-clipboard` (`wl-copy`) and `wtype`. The built-in clipboard panel uses the same two tools, so they are normally already installed.
- `python3` (part of a normal Omarchy install). The setup helper uses it to prepare its private folder and set file modes on opened descriptors, so a path swapped in meanwhile cannot redirect the change.
- `bash`, the coreutils (`stat`, `realpath`, `mktemp`) and `file`, used by the helper scripts.
- `xdg-utils` (`xdg-open`), only for the Open link action.

## Install

```
omarchy plugin add https://github.com/rickeyfaneite/omapegui.git --enable
```

Then restart the shell once so it loads the plugin:

```
omarchy restart shell
```

## Keybinding

OmaPegui does not bind a key by itself. To open it with Super+Shift+P, put this line in `~/.config/hypr/bindings.lua`, replacing the line for the built-in clipboard manager if you have one:

```lua
o.rebind("SUPER + SHIFT + P", "OmaPegui", { panel = "io.github.rickeyfaneite.omapegui" })
```

Reload Hyprland's configuration:

```
hyprctl reload
```

You can also toggle the panel from a terminal with `omarchy-shell shell toggle io.github.rickeyfaneite.omapegui`.

## Usage

| Key or action | What it does |
| --- | --- |
| Type any text | Filters the cards in the open tab |
| Left, Right | Move the selection |
| Home, End | Jump to the first or last card |
| Page Up, Page Down | Move several cards at a time |
| Enter | Paste the selected card into the window that had focus |
| Ctrl+1 to Ctrl+9 | Paste the nth card of the ones currently in view |
| Ctrl+, or the gear | Open Settings; Esc goes back |
| Delete | Delete the selected saved clip (does nothing on History cards: Omarchy owns that history) |
| Esc | Clear the search; with nothing to clear, close the panel |
| Backspace, Ctrl+Backspace, Ctrl+U | Edit the search text (one character, one word, everything) |
| Tab, Shift+Tab, Ctrl+Left, Ctrl+Right | Switch between History and the categories |
| Menu key, Shift+F10 | Open the context menu for the selected card |
| F2 | Rename the selected saved clip; with no clip selected, rename the open category |
| Shift+Left, Shift+Right | Move the selected clip within a category |
| Click a card | Copy it, show "Copied", and close the panel |
| Right-click a card | Open its context menu (on a saved clip it includes Rename…) |
| Hover a card | Select it, so the ringed card is the one a click will take |
| Mouse wheel | Scroll the strip sideways |
| Click a tab | Switch to it |
| Right-click a tab | Rename, change color, or delete the category |
| Click "+" | Create a category |
| `omarchy-shell io.github.rickeyfaneite.omapegui saveToCategory` | Save the current selection into a category (see Copy to category) |
| Click outside the strip | Close the panel (with a menu open, a click elsewhere on the strip closes only the menu) |

In a menu, the arrow keys move, Right or Enter opens a submenu or runs the item, Left closes a submenu, and Esc closes only the menu.

## Categories

Save to category in the context menu stores a copy of the clip in the category you pick. Choose New category to create one on the spot. Text clips can be up to 1 MiB. A saved clip can be given a name (Rename… in its menu, or F2): the name shows on the card in place of the kind label, the preview stays below, and searching inside the category matches the name too. Names are plain text, up to 80 characters, and an empty name clears it. A category can be renamed (right-click its tab), given another color from the theme, or deleted; deleting asks once.

Saved data lives in `~/.local/state/omarchy/omapegui/`:

- `categories.json` holds the categories, the text clips and their optional names.
- `images/` holds the copies of saved images.
- `times.json` holds the "copied x ago" labels for history entries.
- `salt` is a random value used to label those entries (see below).

## Settings

Press Ctrl+, or click the gear at the right end of the top row. Settings replaces the cards inside the same panel, so the keyboard, the menus and the dialogs work the way they do everywhere else. Esc goes back to the strip with your search and selection as you left them. Tab and Shift+Tab (or Ctrl+Left and Ctrl+Right) move between the three sections.

![Settings, Categories section, with demo categories](docs/settings.png)

**Categories** lists every category with its clip count. Create, rename, change the color, reorder and delete them here; the buttons on the focused row, the row menu (Enter or right-click), F2, Shift+Up and Shift+Down, and Delete all work. Deleting asks once. These are the same actions as the tab menu in the strip, with the same checks.

**Panel** has three rows. Left and Right change a choice at once, and the strip updates while it is open.

| Setting | Default | What it does |
| --- | --- | --- |
| Size | Standard | Compact, Standard or Large. Changes the height of the strip and the width of the cards together. |
| Open on | History | The tab the strip shows when it opens: History, the last tab you used, or one category. |
| Cards shown | 100 | How many cards a tab lists, newest first: 50, 100, 200 or 500. Search covers everything and lists up to this many matches. |

Omarchy keeps its last 500 copies. That number belongs to the built-in clipboard plugin, and OmaPegui doesn't change it. "Last tab used" is forgotten when the shell restarts. If the category you chose for Open on is deleted, the strip opens on History.

**About** shows the version, the license and three links.

![About](docs/about.png)

The three settings are stored in OmaPegui's own entry in `~/.config/omarchy/shell.json`, written through the shell. You can edit the keys by hand (`"size"`, `"cardLimit"`, `"openOn"`) and the change applies after the next time the panel opens (the file is checked every 2.5 s while the panel is open, and an unchanged file costs no read). A missing or invalid value falls back to the default, and choosing a default again removes the key, so a full reset leaves the entry as it was before. Categories are not in that file; they stay in `categories.json`, which is read each time the panel opens, not watched: a hand edit shows up the next time you open it. Copy to category re-reads it first, so it never saves over a hand edit, and refuses with a message if that read fails. A save in the first fraction of a second after opening (before that read finishes) is refused with "Saved clips are read-only" rather than risk overwriting the file with a stale copy; just try again.

To open Settings from a terminal or a keybind:

```bash
omarchy-shell io.github.rickeyfaneite.omapegui openSettings
```

## Copy to category

Select something in any app, run the command, and a small picker lists your categories. It shows what will be saved (the first lines of the text, or the image) and where it came from: "Selection" for highlighted text, "Current clipboard" for what is on the clipboard now, "Copied" for something an opted-in Ctrl+C just copied. Type to filter, move with the arrow keys, press Enter to choose, Esc to cancel (a click works too). The item is saved into the category as its own copy, with the same limits and checks as Save to category, and it is also left on the regular clipboard. The picker says "Saved to <category>" and closes. "New category…" at the end of the list creates one on the spot.

```bash
omarchy-shell io.github.rickeyfaneite.omapegui saveToCategory
```

Bind it to a key or a mouse button in `~/.config/hypr/bindings.lua`, for example:

```lua
o.bind("SUPER + CTRL + K", "OmaPegui: copy to category", "omarchy-shell io.github.rickeyfaneite.omapegui saveToCategory")
```

Where the item comes from, in this order:

1. The PRIMARY selection (highlighted text). It needs no keystroke, so it works in terminals and in any app that fills it. The picker labels it "Selection".
2. If nothing is highlighted, what is on the clipboard right now. The picker labels it "Current clipboard" because it can be an hours-old item, not a new copy. Nothing is sent to any window.
3. Only if nothing is highlighted and the focused window's class is listed in the optional `ctrlCClasses` setting (see below), the plugin sends Ctrl+C to that exact window and uses the clipboard if it was replaced; the picker labels it "Copied". If the clipboard was not replaced, it says "Nothing new copied" and saves nothing. This is opt-in and off by default.

Images are checked from their header before they are staged: at most 25 megapixels and 12000 px per side, the same rule for the picker and for the cards (History and saved clips). A 6000 x 4000 photo or a 7680 x 2160 dual-4K screenshot is fine, and the 8 MiB file limit still applies. A larger one says "Image too large (pixel limit)", and the picker shows the size as "W x H". Previews, in the picker and on the saved cards and History, are shown for PNG, JPEG and static WebP (lossy and lossless) only, decided from the file's content (not its name or the type it was offered as). GIF and animated WebP are kept and can be copied back, but the shell never decodes them, because decoding happens inside the shell, which cannot bound the work of decoding frames; those cards show "No preview".

"Nothing selected" appears when there is nothing copy to category can save: both are empty, the content is binary, the offer is one it cannot use (for example `text/html` alone), or the window moved. A highlighted selection that could not be read cleanly falls through to the current clipboard, labelled as such. A sensitive highlighted selection stops everything: the clipboard is not read and no key is sent.

In apps that do not fill the highlighted-text selection (file managers, some editors), press Ctrl+C yourself first, then run copy to category. The old automatic Ctrl+C list is gone: Ctrl+C is now opt-in only, through `ctrlCClasses`.

No keystroke is ever sent by default. The Ctrl+C path (3) works only for window classes you list in the `ctrlCClasses` array in OmaPegui's entry in `~/.config/omarchy/shell.json` (as `hyprctl activewindow` shows the class): up to 50 plain strings of at most 80 characters, anything else is ignored. Terminals never get it, even when listed (Ctrl+C would interrupt the running program), and neither do XWayland windows (Hyprland sends a targeted shortcut to the current XWayland client, not necessarily that window). The window is inspected when the command starts, must still have focus at the moment of sending, and receives both halves of the key by address; if focus moved, or either key fails to dispatch, nothing is used ("Could not copy from that window"). Be aware that a Wayland clipboard change cannot be tied to the keystroke: with this option on, an unrelated clipboard change within the short wait (another app, a clipboard sync tool) can be mistaken for the copy, so the picker preview is the confirmation. Leaving it off is recommended.

A selection that a password manager marks as sensitive (the `x-kde-passwordManagerHint` type) is not read, previewed or saved: the picker says "Sensitive content skipped". Copy to category needs wl-clipboard 2.3 or newer, because older releases report ordinary data for a hinted offer; on older versions it refuses with "Needs wl-clipboard 2.3 or newer" and reads nothing. Every path (highlighted text, the current clipboard and the opt-in Ctrl+C copy) takes its data from the selection event itself (the data and its sensitivity state come from the same offer), never from a separate read. An image is taken only when the offer is an image and nothing else (PNG, JPEG, GIF or WebP, with matching file signature); an image that a browser offers next to `text/html` is not picked up here, but you can still save it from the History tab with Save to category.

## Privacy and security

- Settings are written only to OmaPegui's own entry in ~/.config/omarchy/shell.json, through the shell's own API. Only OmaPegui's entry changes; the shell writes the file in its own format.
- Nothing is sent over the network. The only thing the plugin launches besides its own helper scripts is `xdg-open`, and only for Open link on a card, or a link in About; both must be http or https.
- The state folder and its `images` folder are created with mode 0700 and set to 0700 again every time the plugin loads. The JSON files and the salt are 0600. If the state folder is a symlink or is not owned by you, the plugin does not use it and shows a message in the panel.
- Saved clips are kept in plain text, as is, until you remove them. They outlive the built-in history on purpose, so do not save anything you would not want to find on disk later.
- Entries that a password manager marks as sensitive are skipped by Omarchy's capture, so they never reach the history and never reach the panel. Selections marked sensitive are likewise not read, previewed or saved by copy to category (copy to category needs wl-clipboard 2.3 or newer and otherwise refuses with a message).
- `times.json` does not contain clipboard text. Its labels are a keyed hash of a short prefix of each entry and its length, keyed with the random salt. Someone who can read the folder can read the salt too, so the folder permissions are what protect it. Deleting `salt` only loses the old "x ago" labels.
- Images are measured from their header before they are staged or previewed (at most 25 megapixels and 12000 px per side), so a small file that declares enormous dimensions never reaches the shell's image decoder; the preview is decoded off the UI thread, an image can never exceed 25 megapixels (about 100 MB while decoding), and a JPEG preview is additionally scaled while decoding. The pixel budget trusts the image header: it is a guard against careless or hostile files, not a decoder's verdict.
- A JPEG whose first frame header sits after more than 64 KiB of metadata shows "No preview" on cards (it is still saved and can be copied back).
- Files OmaPegui reads that are not its own (Omarchy's clipboard history, the theme colours, shell.json) are read by one small helper that opens the file once, checks that same open file (a regular file within a size limit) and reads at most the limit; a FIFO, a replaced or growing file can neither hang the shell nor exceed it. The helpers (`readstate.sh`, `imgio.py`) only ever read a bounded regular file; the theme file and `shell.json` may be links by design (Omarchy points the theme folder at the chosen theme, and a dotfile manager may link `shell.json`) and are followed, every other file is opened without following a link. Images copied or saved from the history are handled the same way: opened once, signature-checked on that file, and copied with an 8 MiB limit counted on the bytes actually read. A history image is never handed to the image decoder directly: once it passes the checks, one bounded copy goes into OmaPegui's private preview cache (`preview-cache` in the state folder, 0700, files 0600 named by content hash; a copy not used for a day is removed, and the oldest go first if the folder passes 1000 files or 1 GiB (never one used in the last hour); a copy that has gone missing is asked for again once, then the card says "No preview"), the copy is checked again, and the card decodes only the copy. No copy means no preview. GIFs and animated WebP are never copied for preview or decoded.
- OmaPegui only reads Omarchy's clipboard history and never writes to it (the built-in clipboard plugin is its only writer). To delete a history entry, for example a sensitive one, use Omarchy's own clipboard panel. Saved clips are OmaPegui's own data and can be deleted from it.
- A card's preview size is validated per format from the file's own bytes (PNG header, JPEG frame header walked from its markers, WebP chunk header) and must match what `file` reports; a JPEG's pixel density or Exif thumbnail size is never taken as its size, and any doubt means no preview.
- Copy to category sends no keystroke or anything else to other windows by default (the Ctrl+C option is opt-in and described above). Text is never typed into a window key by key. Paste and Paste as plain text both put the text on the clipboard and send Shift+Insert, so the receiving program's own paste handling applies (for example bracketed paste in a terminal).
- The helper scripts only touch Omarchy's `clipboard-images` folder and the plugin's own `images` folder. They refuse symlinks, files outside those folders, and file names that are not of the form Omarchy generates. Images are pasted or saved only if they are PNG, JPEG, WebP or GIF.
- Images are put on the clipboard by the plugin's own helper (`wl-copy --type <image type>`), and the paste gesture is sent only if that succeeded.
- The checks described here are there to contain mistakes and malformed data. They are not a defense against another program already running as your user, which could change these files between a check and their use.
- Limits: a saved set larger than 12 MiB, or more than 50 categories, is refused; a history or categories file larger than 16 MiB is not read, at most 500 history entries are held in memory, previews are skipped for images over 20 MiB or 40 megapixels, and links open only if they are http or https.

## Known limitations

- Paste goes to whichever window has focus when the paste fires, a fraction of a second after the panel closes. If you change focus in that moment, it goes there.
- File reads and writes are synchronous, so a very large saved set can make the shell pause briefly while it is saved.
- The shell does not reload a plugin when its files change. After updating the plugin, restart the shell with `omarchy restart shell`.
- Some terminals, such as foot, treat Shift+Insert as a paste of the primary selection instead of the clipboard, so pasting from the panel may not land there. Copying with a click and pasting yourself works everywhere.
- Image previews appear only once the image has been inspected, so a card may show a placeholder for a moment when the panel opens.

## Uninstall

```
omarchy plugin disable io.github.rickeyfaneite.omapegui
omarchy plugin remove io.github.rickeyfaneite.omapegui
```

Change the key binding back to `{ panel = "omarchy.clipboard" }` and run `hyprctl reload`. Saved clips stay on disk until you delete the folder:

```
rm -r ~/.local/state/omarchy/omapegui
```

## License

MIT. See [LICENSE](LICENSE).

## Trademark

The RHQ name and the /RHQ keycap logo (`assets/rhq-keycap-paper.png` and `assets/rhq-keycap-ink.png`) belong to RicardoHQ LLC. They are not covered by the MIT license. If you fork OmaPegui, remove or replace them.
