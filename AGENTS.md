# Working on ZLKTR-XZ

Start with [README.md](README.md), [architecture](docs/architecture.md) and the
[current work](docs/board.md). Follow the umbrella's worktree and evidence rules.
Keep cross-component work in one umbrella worktree with separate component clones.
Use a branch, stage by path, test the result, commit and push the completed branch.
Record tested pins through the umbrella. See [integration](docs/landing.md).
Preserve other checkouts, unpublished work, recovery data and shared stores.

## Implementation

- Write a failing test for the behavior first. Make the smallest working change,
  then simplify it. Keep one production path. Remove obsolete implementations and
  keep test helpers in tests. Generate small fixtures from named fields.
- Keep portable models, DSP, drawing and protocols in Core. `build.zig.zon`
  names the exact Core commit. Keep device facts in `src/board/`, deck constants and
  their units in `src/deck/config.zig` and OS calls in `src/os/`.
- The audio thread has a fixed block deadline. Bound work per turn, preallocate
  memory and keep blocking operations, logging and storage off that path. Use
  the existing rings and published snapshots. Exercise full queues and late data.
- Drive transitions from observed state. Release outputs once audio runs silent
  and the mixer frame has gone out. Keep jog tracking independent of brake timing.
  Preserve published counter, enum and exit values.
- Update the applicable spec with the behavior, tests and limits in the same
  commit. Keep proposals explicit. Document decisions once, without personal
  attribution or a running history. Keep private captures, identifiers, credentials
  and local paths out of the repository. Label uncertain protocol fields.

## Test selection

Start with the smallest relevant suite in [README.md](README.md). Run
`zig build fmt` and check affected builds. In an umbrella, run builds and tests
capped, in its build place ([integration](docs/landing.md)). Use `zig build test`
for broad Linux integration. A jog parser or display frame test needs neither a
machine nor flash. Run Core's own tests for tracker, platter and model changes.

| Boundary changed | Additional check |
|---|---|
| Audio or deck scheduling | `deck` |
| Link driver interaction and controls | `links`, `far` |
| Rendering and display deadlines | `display` |
| How the program fits together: its threads, what one hands another, a key to the sound it ends in | `program` |
| Storage and drive events | The one that covers the change: `drive` (a track's load and play, the disk thread, the mounter, and the listing and a stick's refusal as the loader meets them), `files` (the file layer: volumes, peers, a stick's files), `stream` (a track past its load window), `stream_desktop` (a desktop's converted one: run it for a change to how a page-form file is loaded or refilled, or to a peer's reads). A change to the listing or the tree's version runs `drive` and `files` |
| Network thread | `deck` and the relevant system cases |
| Supervisor | `supervisor`, `boot`, and `restart` for stop behavior |
| Root generation or recovery | `root` or `recovery` as affected |
| System volume layout | `zig build system-volume` with configured inputs |
| Kernel boundary, shared emulator infrastructure | Full machine suite |

For machine areas use `zig build test-deck -Dtest-area=AREA` with a lease
holder. The machine's clock is counted by the instructions it runs. Neither it nor
held links establish physical timing, which is read on the unit. Record what ran and
any missing coverage. Separate authorization is required for physical trials, writes,
deployment or controller restarts. Follow [unit.md](docs/unit.md).
