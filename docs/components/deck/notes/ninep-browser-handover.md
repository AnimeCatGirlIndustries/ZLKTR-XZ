# 9P browser hand-over, 2026-11-25

Branch `ninep-browser`, implementation commit `fb149bd`, cut from `main` at
`128f7aa`. The settings UI was already merged there; Colin chose that UI.

MENU opens settings, with NETWORK's link, pairing and outgoing 9P connection
details. BROWSE opens the server's libraries and folders; the rotary selector or
touch moves the highlight, rotary push or OPEN enters a folder, and either LOAD
loads that file into its deck's cache. The full behavior is specified in
[files.md](../spec/files.md#the-file-navigator) and
[net.md](../spec/net.md#network). [browser-controls](browser-controls.md) holds the
mapping evidence, including the recovered rotary capture and existing touch and
pressure mapping.

The disk thread resolves a selection against the directory generation. It keeps
full paths separate from shortened display names, rejects stale choices and
unsupported selected files without falling back to another file, and invalidates
choices across disconnects. Its bounded listing reads through EOF and pages in
both directions without requiring server-side sorting.

## Verification

| Check | Exit | Result |
|---|---|---|
| `zig build fmt` | 0 | Formatting checked |
| `zig build` | 0 | Every program and test compiled for Linux and the deck |
| `zig build test` | 0 | Pure, system and encoded suites passed |
| `test-deck`, areas deck, links, far, drive, display, supervisor, boot, root | 1 | All but deck-machine passed; its existing tone case starved and the binary timed out while the host was busy |
| `test-deck`, area deck, filter naming that tone case | 0 | Passed on the quieter host, 5,320 ms |
| `test-deck`, area deck, no filter | 0 | All five area binaries passed on the quieter host, 35,744 ms |

The first emulator run is
`<projects>/.run/zlktr-xz/18eb54a463b7a0d8/console.log`. Host load was recorded at
15.38 during that run, above AGENTS.md's limit of 12; it was 5.19 before the
narrowed retry. The first run's pass lines were:

```text
draw: passed
deck: passed
supervisor: passed
links-chart: passed
deck-system: passed
supervisor-machine: passed
links-machine: passed
far-machine: passed
drive-machine: passed
measure-machine: passed
display-machine: passed
```

The same invocation passed boot (all 11 expected lines, 3,847 ms) and root (all
10 expected lines and 17 SSH questions, 13,361 ms). The final narrowed pass line:

```text
test-deck: 5 test binaries passed on the emulator's machine (only the area deck) in 35744 ms
```

All runs used kernel `bd03c76ec2b1`, utility variant, and emulator
`ac32aff0c7907698e6f2256b80c1f84ac6003dc1` (QEMU `8dee9dd5cebc`). This is the affected
areas, not the whole coordinator-only set; os, board and restart were not asked.

The new machine checks cover mapped MENU and BROWSE, rotary movement, a touch
report carrying pressure, the chosen row on the disk request, NETWORK and file
highlight pixels, and a selected 9P file's decoded samples in the cache. The peer
case also covers unsupported files, stale refresh selections, cancellation and
disconnect. Pure cases cover multiple directory messages, unsorted pagination,
full filenames, path overflow and borrowed-memory lifetime.

## Unit and desktop

The MENU and BROWSE mappings were captured on the unit, three presses each; the
rotary push and both directions reuse the earlier marked capture. These are the
evidence levels stated in browser-controls, not claims that every control was
remeasured today.

The tested release binary ran from `/tmp/ninep-browser/deck` under the unit's
supervisor for about five minutes. Its SHA-256 was
`d9344def2a24ad0beb0e34ad29baf603f7e3906c01d9791190834bb23038e913` on both host
and unit. The binary carries the pre-commit dirty build label; its code is the
tested implementation committed as `fb149bd`. An initial launch named
`deck-ninep` was refused by the supervisor's executable-name rule; naming it
`deck` used the supported override. The installed `/usr/bin/deck` was verified
running again, the override and temporary files removed, and the unit lease
released. No boot image was published or selected.

Colin was asked to check MENU, NETWORK and BROWSE during that trial; no screen
feedback arrived before it ended. Physical UI behavior is therefore unconfirmed.
Trial and discovery logs are in the vault's
`sittings/20261125-ninep-browser/`, beside the mapping capture.

The existing desktop process has not been replaced. The last live discovery
browse found the deck's advertisement only. No desktop files were changed by
this session. A live selected-file LOAD from this navigator is still unproven; the corresponding path
passed against the emulator test's 9P peer. Earlier physical `peer-read` measurements
against Colin's desktop server are recorded in
[files-plan.md](files-plan.md#the-peers-readings-over-wi-fi-2026-11-24). They establish
direct peer reads and pairing over Wi-Fi, not this discovery-to-browser interaction.

The desktop integration is now committed on `ninep-resume` in
`<projects>/zlktr-desktop/.tmp/ninep-resume`: `e30ecd1` preserves the recovered
readiness probes and `e7df294` implements discovery and reciprocal pairing. Its
handover is `docs/streaming/desktop-discovery.md` in that worktree. The worktree
was checked clean, and the production code was reviewed against the XZ contract:
one desktop UID across pairing, serving and discovery; the retained key indexed
by the controller UID; all four DNS-SD records in each announcement; and the
existing `lib/<library>/audio` namespace. No XZ or shared-core change is needed
for that contract.

The desktop session reports a passing native build, 14 tests, the test importing
this branch's discovery decoder, and a Linux cross-build. Its loopback test
includes the reverse connection, a selected file and reconnect. Live multicast
is still blocked: the first native announcement returns `HostUnreachable`, while
the independent Python send succeeds on the same interface. The cause remains
unresolved; macOS Local Network access is a hypothesis, not a diagnosis. The
desktop owner has requested that setting check. Live query replies, withdrawal
and the unit integration trial remain pending; the existing server and unit were
left unchanged by the desktop work.

XZ's `.tmp/wt-jr` is the jog rebuild. The relevant 9P work is this `ninep-browser`
worktree and the already-merged `peer-late` worktree; no further uncommitted
browser, peer, discovery or desktop changes were found in the XZ worktrees.

## Specification and decision changes

Line numbers refer to `fb149bd`; the old numbers refer to the branch base.

| File | Old lines | New lines | Change |
|---|---|---|---|
| `spec/files.md` | 10–13, 21 | 10–11, 19 | Current callers and peer volume |
| `spec/files.md` | 246, 251, 277 | 244, 249–250, 276 | Request size, selected loads and browse requests, endpoint publication |
| `spec/files.md` | insertion after 280 | 280–321 | Navigator behavior, bounds, concurrency and selection rules |
| `spec/files.md` | 283 | 324–330 | Exact selected-file load; existing default outside the navigator |
| `spec/files.md` | 668 | 715 | Remaining USB navigator gap |
| `spec/net.md` | 8–10 | 8–10 | Current connection and pairing callers |
| `spec/net.md` | insertion after 19 | 20 | Connection value |
| `spec/net.md` | insertion after 84; old 89 removed | 86–104 | NETWORK behavior and removal of the obsolete missing-PAIR gap |
| `takeover/decisions.md` | insertions after 187 and 242 | 188–195, 251 | D122–D124 and N48; user answers distinguished from session defaults |

`ui-plan.md` was reconciled with those specs and points to the mapping evidence.
The coordinator's `main` has since advanced with the jog/controls spec work;
integration must retain the new browser/menu rules when the controls refactor
lands. This branch neither changes the jog rules nor moves `kernel.lock`.
