# deck: the library on a drive, and the drive's management

**Partial.** Browsing, settings and eject are built. The library itself is not: what it is to be,
what the owner has answered and the order of work are zlktr-core's
(its `docs/spec/library.md`), and what a drive holds is in its `docs/spec/drive.md`. This extends [files.md](files.md): the
same disk thread, the same `Files`, the same navigator. The browser needs no library.

Of what a drive holds the deck opens `deck.conf` ([files.md](files.md#the-settings-kept-on-a-drive))
and the audio files, which it only reads.

## A file browser for a stick

**Built** ([files.md](files.md#the-navigator), [screen.md](screen.md#the-file-browser)).
A drive lists as a peer does through `Files` (`list`), so the paging, the
generation and the choice are the same.

| | |
|---|---|
| Sources | the navigator's first page: USB 1, USB 2 and the desktop, each to enter while it is there. With a library, its lists will come first and the files beside (not built: the library) |
| A drive's root | the drive's own root; `up` there goes back to the first page. Names starting with `.` are not shown (macOS's `._name` files among them) |
| LOAD with the navigator open on a file | exactly that file, from that source; unloadable is `refused` with why, and no other file is tried |
| LOAD with the navigator closed | opens the navigator on the source last used, and loads nothing. The first-loadable-file rule is deleted |
| Two sticks | each its own source and its own settings, and with the library its own library; the settings' drive is chosen as files.md says |

## Managing a drive

| | |
|---|---|
| Eject | **built** for the settings (the plays wait on the library): a touch on `EJECT`, at the right end of a present stick's row on the browser's first page, or the socket's STOP key kept down for Core's `constants.ui.eject_hold_ms`, whatever the screen shows. The disk thread writes what is owed it (the settings, at once, not after their wait), closes its files, unmounts, and says `ejected`: the row says `EJECTED`, and the stick may be pulled. A track whole in the arena plays on; one still being made from it is `gone` once it was ready, and its load refused before, as at a pull |
| A pull | as today: what is in flight fails `gone`, the drive is let go; with the library, one open on it is closed with nothing written; tracks whole in the arena play on, a track still being made is `gone` once it was ready and its load refused before, a streamed one as [files.md](files.md) says |
| Space | not built: a drive's free space read at mount and after each write, through the helper (`statfs`), and published with the drive's state; a write that would not fit is not begun |
| Read-only | a drive the kernel mounted read-only, or turned read-only on an error, plays, and a write to it is refused `read_only`. Saying so on the screen is not built |
| A drive's health | not built: exFAT's dirty mark read at mount and published; the deck repairs nothing, and the screen says to check the stick on a computer |
| The settings file | as built ([files.md](files.md#the-settings-kept-on-a-drive)): written at eject. The plays go with it once the library is built |

## Waveforms and artwork

The deck makes a track's overview and detail as it loads, by core's code, and finds embedded art
(core's `audio.picture`). Kept on a drive beforehand they would show before a load: proposed in
core's `docs/spec/library.md`, "What is kept beside the database".

## Open

- Check at the unit: the file browser, LOAD with it closed, and `EJECT`, as built; each socket's STOP key lets its own socket's drive go, and not the other's; what the screen
  shows for a full, read-only or dirty drive.
- What the deck does with a library is written here when core's questions are answered.
