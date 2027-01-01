# deck: the library on a drive, and the drive's management

**Partial.** Browsing, settings and eject are implemented. Catalogue persistence
remains proposed. This spec covers the library database, browsing and drive management
(eject, a pull, two sticks, space, the settings file). It extends [files.md](files.md): the
same disk thread, the same `Files`, the same navigator. What a drive holds, and every
writer's rules for it, are zlktr-core's ([drive.md](../../../../../zlktr-core/docs/spec/drive.md),
[tables.md](../../../../../zlktr-core/docs/spec/tables.md),
[schema.md](../../../../../zlktr-core/docs/spec/schema.md)); this spec says how the deck
meets them. Keep catalogue scope, Arrow placement, table definitions and pack
layout aligned with Core's `docs/library-plan.md`. The proposed drive layout
uses `.zlktr`. The browser does not require a catalogue.

## What a stick holds, as the deck sees it

The rows for the database, its journal, the packs and `incoming/` are proposed: the deck
opens none of them today. `deck.conf` and the audio files are as built.

| Path | The deck |
|---|---|
| `.zlktr/library.db` (core's `constants.drive.directory`), the one database file of a library | reads it through core's `library` module, one connection, on the disk thread; writes the few rows below |
| `.zlktr/library.db-journal` | SQLite's rollback journal (`PERSIST`); a hot journal is rolled back at open, the one write an open may make |
| `.zlktr/pack-<nnnn>.zpk` | the packs: what can be made again from the audio (waveforms, the beat grid, artwork in the jog's form, a sample index), in core's container format ([container.md](../../../../../zlktr-core/docs/spec/container.md)). The database's assets table names each entry by its pack, offset and length; nothing finds an entry but the table (below, "Waveforms and artwork") |
| `._<name>`, `.DS_Store` in `.zlktr/` | what a Mac leaves; never read, counted, refused or removed (container.md's rule) |
| `.zlktr/incoming/` | a file being sent; removed at the next mount if left (core's rule). The deck stores no sent file yet |
| `deck.conf` | the settings ([files.md](files.md#the-settings-kept-on-a-drive)) |
| the audio files | read only; a library's rows name them by their path on the drive |

A stick with no `.zlktr/library.db`, or one the deck refuses, plays from its files: the file
browser below.

## Reading the library

**Proposed; nothing of it is built.** Through core's `library` module ([schema.md](../../../../../zlktr-core/docs/spec/schema.md)),
which core builds; the deck calls it and holds none of its code.

| | |
|---|---|
| The thread | the disk thread, the one thing that touches a stick; SQLite built single-threaded, one connection a drive at most, so two at most |
| Memory | one buffer reserved at the program's start and handed to SQLite (`memsys5`), its size a constant to come in `config.zig`; no allocation after; never memory-mapped, so a pull is never `SIGBUS`. Rows cross to other threads only as core's capped copies (`model.library.Listing` with fixed caps), never as slices |
| Its I/O | at first SQLite's own file calls on the disk thread, which wait on the stick: bounded by core's rule that a step costs at most one index descent and one table lookup, cold. Then, with no change of core's API, a VFS that routes its reads through the ring (core's VFS name is the seam) |
| Open | at a drive's coming, after the settings' read: `application_id` and `user_version` checked; another version is `unknown_schema` and the stick plays from its files; a drive in WAL mode is refused `not_a_library`; a hot journal on a read-only stick is a refusal |
| A screen | a keyset query the disk thread steps one row a turn, between page reads, into a capped `Listing` of a screen's rows; a short screen gives the last key examined and whether the range ended |
| What it gives the deck | the lists (folders, playlists, filter views), a list's tracks sorted by an indexed key, a track's row (its path, its points, its artwork asset), and its waveform if the container holds one |
| LOAD from the library | by the track's row: its path on that drive, then the loader as for any file; the row's points and artwork go with the load |
| The search | a typed prefix folded by core's sort key; refused `unknown_fold` when the file's fold version is not the build's. Typing on the deck is not specified |

## Writing the library

**Proposed; nothing of it is built.** What the deck writes, and only these (core's tables.md, "What the deck writes while a set
plays"): a play begun or ended (`play` rows, a `session` row at its first play), later a
point set or cleared, and an overview or detail it made at a load for a track with none
(below, "Waveforms and artwork"). Never a schema change, a migration, `VACUUM`, a scan's
rows or a track's counts: those are the desktop's.

| Rule | |
|---|---|
| When | in small batches every few seconds and at eject, each one core write batch. Not while a load reads that drive, as the settings' write already waits. A track loaded whole plays from the arena and holds no write back. A streamed one reads its drive as it plays ([files.md](files.md)), so a write there is ordered with its refills on the disk thread |
| A failed write | the batch is kept and tried again at the next; a drive full or read-only plays and is written nothing, and the screen says so |
| Creating a library | not on the deck in the first build: a stick with none plays from its files, and the desktop prepares one. Decide whether a deck ever makes one |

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
| Eject | **built** for the settings (the plays wait on the library): a touch on `EJECT`, at the right end of a present stick's row on the browser's first page. The disk thread writes what is owed it (the settings, at once, not after their wait), closes its files, unmounts, and says `ejected`: the row says `EJECTED`, and the stick may be pulled. A track whole in the arena plays on; one still being made from it is `gone` once it was ready, and its load refused before, as at a pull |
| A pull | as today: what is in flight fails `gone`, the drive is let go; with the library, one open on it is closed with nothing written; tracks whole in the arena play on, a track still being made is `gone` once it was ready and its load refused before, a streamed one as [files.md](files.md) says |
| Space | not built: a drive's free space read at mount and after each write, through the helper (`statfs`), and published with the drive's state; a write that would not fit is not begun |
| Read-only | a drive the kernel mounted read-only, or turned read-only on an error, plays, and a write to it is refused `read_only`. Saying so on the screen is not built |
| A drive's health | not built: exFAT's dirty mark read at mount and published; the deck repairs nothing, and the screen says to check the stick on a computer |
| The settings file | as built ([files.md](files.md#the-settings-kept-on-a-drive)): written at eject. The plays go with it once the library is built |

## Waveforms and artwork

| | |
|---|---|
| Today | the deck makes a track's overview and detail as it loads (`waveform/`), and finds embedded art (zlktr-core's `audio.picture`) |
| With a prepared stick | the desktop writes a track's overview and detail, and its artwork in the jog's form (core's drive.md), so the browser shows a waveform before a load and the jog shows art the deck never decodes |
| Where they live | in core's container format; its layout is proposed, ([container.md](../../../../../zlktr-core/docs/spec/container.md), reviewed by the deck): packs, a few files under `.zlktr/` of at most a GiB each, any kind in any pack, each entry aligned to 4 KiB, self-describing and checked by its hash against its row. A damaged or unknown entry is absent, and what it held is made again |
| Reading one | proposed: the disk thread reads the row's length at the row's offset in the row's pack, in the loader's bounded page reads; core's pure `Entry.decode` and `Entry.check` judge it. A deck walks no pack and lists `.zlktr/` once at a mount |
| What the deck writes into them | proposed: the overview and the detail it made at a load, for a track with none, flagged peaks only, at its engine's rate. Written only past a pack's live end, into space the desktop already grew, the pack synced before the row is committed; never a new pack, never a compaction, never into a pack of another library. With no grown space it writes nothing and keeps what it made for the load. No sample index in the first build: the deck decodes a track whole from its start |
| A write's cost | on the deck's kernel, a 4 KiB write inside a grown pack writes its own 8 sectors and no directory entry, with the deck's mount; `lazytime` is not needed (measured on the emulator; not yet on the unit's stick) |
| One code | the overview and detail the deck makes and the ones the desktop writes are the same code, moved to core ([files.md](files.md#portability-what-moves-to-core)), so a prepared waveform and a made one match |

## What the deck needs

| From | What | State |
|---|---|---|
| zlktr-core | the `library` module: create, open, the fixed statements, the capped `Listing`, the write batch, the SQLite build and its declarations, cross-compiled for the deck | built in core: the SQLite build and a schema in code (create, open a drive's or a local library, a file that is not a library refused), its tables proposed. The statements, the capped copy of a `Listing` and the batch are not built; the deck does not link the module |
| zlktr-core | the sort key's fold, small enough for the deck | built in core (`sortkey`); the deck does not call it |
| zlktr-core | the container's code (`Entry.decode`, `check`, `encode`, the grid's decode) | proposed ([container.md](../../../../../zlktr-core/docs/spec/container.md)) |
| zlktr-core | the moved pieces: the formats' header readers first, then waveforms, then the decoders ([files.md](files.md#portability-what-moves-to-core)) | built in core and used by the deck: the header readers, the waveforms, the decoders |
| the desktop | a library writer for a drive: `.zlktr/library.db` at the schema's version, rows naming the audio by path, sort keys, artwork in the jog's form, waveforms | not built |
| the desktop | serving a library over 9P (`lib/<uid>/library.db`, `query`, core's tree.md), for the deck's browser of a peer's library | not built |

## Open

- Unbuilt: everything here but the file browser for a stick and eject.
- Confirm Core's schema and container layout before implementing persistent writes.
- Check at the unit: the file browser, LOAD with it closed, and `EJECT`, as built; whether a deck ever creates a library; what the screen shows for a full, read-only or dirty drive.
- Not measured on the unit: a library query's step behind playing lanes; the SQLite buffer's size; a write batch's cost on the deck's stick with the arena whole; a pack entry's read and write on the stick.
- Waits on core: the `library` module's statements and batch, and the container's code.
