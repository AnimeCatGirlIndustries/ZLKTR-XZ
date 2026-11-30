# deck: the library on a drive, and the drive's management

**Proposed. Nothing here is built.** What the deck reads and writes of a drive beyond its
audio: the library's database, a file browser for a stick, and what managing a drive covers
(eject, a pull, two sticks, space, the settings file). It extends [files.md](files.md): the
same disk thread, the same `Files`, the same navigator. What a drive holds, and every
writer's rules for it, are zlktr-core's ([drive.md](../../../../../zlktr-core/docs/spec/drive.md),
[tables.md](../../../../../zlktr-core/docs/spec/tables.md),
[schema.md](../../../../../zlktr-core/docs/spec/schema.md)); this spec says how the deck
meets them. Behaviour felt at the unit (what LOAD does, how eject is asked, what the screen
shows) is marked **for the owner** and is read by him before it is built.

## What a stick holds, as the deck sees it

| Path | The deck |
|---|---|
| `.zlktr/library.db` (core's `constants.drive.directory`), the one database file of a library | reads it through core's `library` module, one connection, on the disk thread; writes the few rows below |
| `.zlktr/library.db-journal` | SQLite's rollback journal (`PERSIST`); a hot journal is rolled back at open, the one write an open may make |
| the assets | a table of the database names each asset's file; what can be made again from the audio (analysis, the beat grid, waveforms) is in a container format of core's own (below, "Waveforms and artwork") |
| `.zlktr/incoming/` | a file being sent; removed at the next mount if left (core's rule). The deck stores no sent file yet |
| `deck.conf` | the settings ([files.md](files.md#the-settings-kept-on-a-drive)) |
| the audio files | read only; a library's rows name them by their path on the drive |

A stick with no `.zlktr/library.db`, or one the deck refuses, plays from its files: the file
browser below, and LOAD as today.

## Reading the library

Through core's `library` module ([schema.md](../../../../../zlktr-core/docs/spec/schema.md)),
which core builds; the deck calls it and holds none of its code.

| | |
|---|---|
| The thread | the disk thread, the one thing that touches a stick; SQLite built single-threaded, one connection a drive at most, so two at most |
| Memory | one buffer reserved at the program's start and handed to SQLite (`memsys5`), its size in `config.library`; no allocation after; never memory-mapped, so a pull is never `SIGBUS`. Rows cross to other threads only as core's capped copies (`model.library.Listing` with fixed caps), never as slices |
| Its I/O | at first SQLite's own file calls on the disk thread, which wait on the stick: bounded by core's rule that a step costs at most one index descent and one table lookup, cold. Then, with no change of core's API, a VFS that routes its reads through the ring (core's VFS name is the seam) |
| Open | at a drive's coming, after the settings' read: `application_id` and `user_version` checked; another version is `unknown_schema` and the stick plays from its files; a WAL file is refused by name; a hot journal on a read-only stick is a refusal |
| A screen | a keyset query the disk thread steps one row a turn, between page reads, into a capped `Listing`, `config.library.screen` rows; a short screen gives the last key examined and whether the range ended |
| What it gives the deck | the lists (folders, playlists, filter views), a list's tracks sorted by an indexed key, a track's row (its path, its points, its artwork asset), and its waveform if the container holds one |
| LOAD from the library | by the track's row: its path on that drive, then the loader as for any file; the row's points and artwork go with the load |
| The search | a typed prefix folded by core's sort key; refused `unknown_fold` when the file's fold version is not the build's. Typing on the deck is not specified |

## Writing the library

What the deck writes, and only these (core's tables.md, "What the deck writes while a set
plays"): a play begun or ended (`play` rows, a `session` row at its first play), and later a
point set or cleared. Never a schema change, a migration, `VACUUM`, a scan's rows or a
track's counts: those are the desktop's.

| Rule | |
|---|---|
| When | in small batches every few seconds and at eject, each one core write batch. Not while a load reads that drive, as the settings' write already waits. A loaded track is whole in the arena, so playing lanes do not hold a write back |
| A failed write | the batch is kept and tried again at the next; a drive full or read-only plays and is written nothing, and the screen says so |
| Creating a library | not on the deck in the first build: a stick with none plays from its files, and the desktop prepares one. **For the owner** whether a deck ever makes one |

## A file browser for a stick

The navigator ([files.md](files.md#the-navigator)) gains the drives. A drive lists as a peer
does through `Files` (`list`), so the paging, the generation and the choice are the same.

| | |
|---|---|
| Sources | USB 1, USB 2 and the peer, each shown when present; with a library, its lists first and the files beside |
| A drive's root | the drive's own root, not `lib`; `up` stops there. Names starting with `.` are not shown (macOS's `._name` files among them) |
| LOAD with the navigator open on a file | exactly that file, from that source; unloadable is `refused` with why, and no other file is tried |
| LOAD with the navigator closed | **for the owner.** Proposed: it opens the navigator on the source last used, and loads nothing. The first-loadable-file rule is then deleted |
| Two sticks | each its own source, its own library and its own settings; the settings' drive is chosen as files.md says |

## Managing a drive

| | |
|---|---|
| Eject | asked by a control (**for the owner** which). The disk thread writes what is owed (settings, plays), lets any load reading that drive finish or refuses it, closes its files, unmounts, and says `ejected`: the screen says it may be pulled. A track loaded from it plays on: it is whole in the arena. `volume.Event.eject` exists and has no sender today |
| A pull | as today: what is in flight fails `gone`, the drive is let go; a library open on it is closed with nothing written; tracks whole in the arena play on, a track still loading is `gone` |
| Space | a drive's free space read at mount and after each write, through the helper (`statfs`), and published with the drive's state; a write that would not fit is not begun |
| Read-only | a drive the kernel mounted read-only, or turned read-only on an error, plays and is written nothing; said on the screen |
| A drive's health | exFAT's dirty mark read at mount and published; the deck repairs nothing, and the screen says to check the stick on a computer |
| The settings file | as built ([files.md](files.md#the-settings-kept-on-a-drive)); written at eject with the plays |

## Waveforms and artwork

| | |
|---|---|
| Today | the deck makes a track's overview and detail as it loads (`waveform/`), and finds embedded art (`codec/picture.zig`) |
| With a prepared stick | the desktop writes a track's overview and detail, and its artwork in the jog's form (core's drive.md), so the browser shows a waveform before a load and the jog shows art the deck never decodes |
| Where they live | in core's container format, a file an asset that the database's assets table names. The format is being planned in core, and the deck reviews it, since the deck reads it and partly fills it (the overview and detail it makes at a load, for a track that has none). The deck needs that a track's row names its asset and that one asset is read in bounded steps |
| One code | the overview and detail the deck makes and the ones the desktop writes are the same code, moved to core ([files.md](files.md#portability-what-moves-to-core)), so a prepared waveform and a made one match |

## What the deck needs

| From | What | State |
|---|---|---|
| zlktr-core | the `library` module: create, open, the fixed statements, the capped `Listing`, the write batch, the SQLite build and its declarations, cross-compiled for the deck | not built: core builds it first, for the desktop's library |
| zlktr-core | the sort key's fold, small enough for the deck | drafted, not built |
| zlktr-core | the container format's plan, for the deck's review; the schema in code | in progress in core |
| zlktr-core | the moved pieces: the formats' header readers first, then waveforms, then the decoders ([files.md](files.md#portability-what-moves-to-core)) | planned |
| the desktop | a library writer for a drive: `.zlktr/library.db` at the schema's version, rows naming the audio by path, sort keys, artwork in the jog's form, waveforms | not built |
| the desktop | serving a library over 9P (`lib/<uid>/library.db`, `query`, core's tree.md), for the deck's browser of a peer's library | not built |

## Open

- Every part of this is unbuilt.
- For the owner: what LOAD does with the navigator closed; which control ejects; whether a deck ever creates a library; what the screen shows for a full, read-only or dirty drive.
- Not measured on the unit: a library query's step behind playing lanes; the SQLite buffer's size; a write batch's cost on the deck's stick with the arena whole.
- Waits on core: the `library` module, the container format, the fold.
