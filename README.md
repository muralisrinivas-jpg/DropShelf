# DropShelf

A small macOS shelf that holds files and folders while you switch desktops (Spaces).

Dragging a file to another desktop is awkward on a Mac. DropShelf gives the files somewhere to wait: drop them on the shelf, switch desktops, then drag them out where you need them.

## How to use it

1. Start dragging a file or folder and shake the pointer left-right a few times. The shelf pops up beside the pointer.
2. Drop the files on it. They pile into a stack with a count badge. Nothing is moved or copied yet; the shelf only remembers them.
3. Switch to another desktop. The shelf follows you, also over full-screen apps and onto the display you switched on.
4. Drag the stack out to take everything, or open the list with the arrow at the bottom and drag out single files.

The shelf hides itself once it is empty.

Other things it does:

- **AirDrop:** the round arrow button at the top left sends everything on the shelf by AirDrop. The same menu empties or hides the shelf.
- **Cancel:** the ✕ button at the top right lets go of every file and closes the shelf. Nothing is deleted; the files stay where they were.
- **One file:** in the expanded list, right-click a file for "Show in Finder" or "Remove from Shelf".
- **Menu bar icon:** fills in and shows a count while the shelf holds files, even when it is hidden. Its menu shows or hides the shelf by hand, and quits the app.

Dropping into Finder moves the file when it is on the same disk, as a normal Finder drag does. Hold Option while dropping to copy instead.

A file leaves the shelf once it has really moved. After a copy (into another disk, a mail, a chat or an upload page) it stays, so you can drop it somewhere else too; remove it with the ✕ button or right-click → Remove from Shelf.

## Build

Needs macOS 12 or later and the Xcode command line tools (`xcode-select --install`).

```bash
./build.sh
```

This compiles `main.swift` into `build/DropShelf.app` and signs it for local use. To also copy it into `~/Applications` and open it:

```bash
./build.sh --install
```

## Start at login

Add `DropShelf.app` under System Settings → General → Login Items.

## Limits

- The shelf forgets its files when the app quits.
- It has no Dock icon; look for the tray icon in the menu bar.

## Licence

MIT. See [LICENSE](LICENSE).
