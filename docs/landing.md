# Integrating XZ

Work on a branch in an isolated checkout. For a change spanning components,
use the umbrella's worktree procedure. Keep the component branch in its own clone.

1. Bring the branch up to date with the intended base. Inspect the staged diff
   for private data and check that the spec and tests match the implementation.
2. Run the [checks for the affected boundaries](../AGENTS.md#test-selection).
   Commit by path and push the branch. Keep proposals separate from release work.
3. Verify CI against the exact revision. Resolve conflicts on the branch and
   recheck affected behavior. Published dependencies must be available before
   consumers reference them, including the Core commit in `build.zig.zon`.
4. Record the integrated revision in the umbrella and run the workspace checks.
   Report the commit, checks performed and unresolved validation.

`tools/land` is a publishing operation. It takes a lock, updates the base,
rebases, runs integration checks, pushes to main and prunes caches. Its
`--area AREA` option adds machine tests. Use it only for an intended landing.
For local validation use the direct build commands in [README.md](../README.md).

The lock is shared across umbrella worktrees. Python 3 acquires a kernel lock
before checking for local edits. Set `ZLKTR_LAND_TIMEOUT` in seconds to change
the 60 second wait, or use zero to fail immediately. Exit 75 is that lock, the build
place or the emulator not given (below), held or refused for want of disk; its last line
says which, and for the last two a line above it says why. Exit 68 is a landing asked for
as it is whose main had moved (below).
Use `lsof` on the reported path to check holders. Keep the lock file in place
even if the recorded PID has exited. The kernel releases it on the last close.
Run `python3 tools/test-land-lock` to check contention and crash recovery locally.

The checks' builds are capped, since `zig build` and `zig build test` each start as
many compilers as the host has processors (the ARM test roots, seven at once). The
cap's rule is the umbrella's (`DEVELOPMENT.md`, "Kernel work in a worktree", row 9,
and `tools/wide`); this project holds no cap of its own beside it.

In an umbrella with a lease store (`XS_STORE`, or `zlktr.store` in the umbrella's
configuration), `tools/land` runs the format's check, `zig build`, `zig build test`
and the compile of any `--area` (`test-deck-compile`) in one hold of the machine's
build place, through the umbrella's `tools/wide`, each with `-j` at the figure it
gives (`ZLKTR_BUILD_JOBS`). The area's run comes after, outside the build place,
since it holds the emulator itself: its compile is done but for the images its
starts make (the root's, recovery's and release's, a stick's), and it builds those
one job at a time. The landing's `checks:` line says which way the builds went. So
there:

- `ZLKTR_HOLDER` names the session for every landing that builds. Unset, the landing
  is refused by name before anything is rebased or built (exit 64).
- A build place not given ends the landing with 75, nothing landed. `tools/wide` says why
  above the landing's line: held by another wide build, land again; `not started: `, too
  little disk, land once there is room. The landing does not wait for either, since it
  holds the landing lock.
- Anything else `tools/wide` refuses before it starts the checks (a store or build
  directory it cannot use, Services with no synced environment) ends 64 with its
  reason above the landing's line. Ended by a signal while it waits, its status is
  the landing's.
- A check that fails ends the landing with the check's own status, as before.
- The checks stand still while a timed run holds the emulator and go on after it,
  inside the landing lock.

In a clone with no umbrella, or an umbrella with no store named, every build and an
area's run take `-j` at half the host's processors. A change to documents alone
builds nothing and needs none of this.

A session's own `zig build`, `zig build test` and `zig build check` go the same way:
`../tools/wide sh -c 'zig build -j"$ZLKTR_BUILD_JOBS" test'` from this checkout in an
umbrella (the single quotes leave the figure to the inner shell), or the umbrella's
`tools/test xz`. Run `python3 tools/test-land-checks` to check the cap, the refusals
and a failing check locally; CI runs it with the lock's and the as-is cases.

The machine tests a landing adds run through `tools/test-deck`, and anything but a pass stops
the landing. Where nothing failed and a start was not made, since the emulator was held
([unit.md](unit.md#the-emulator)) or the disk was short, it ends 75, nothing landed: the run
says which. A failure ends it with
the build's own status, also where a start was refused beside it. A landing's starts are on the
emulator's counted clock, so none is void.

## One landing command

Steps 3 and 4 are the umbrella's `tools/land` (`../DEVELOPMENT.md`, "Isolated
changes" and row 7 of "Kernel work in a worktree"), run from the task's worktree
with this checkout on the branch:

    tools/land zlktr-xz COMMIT --review NAME [-- --area AREA ...]

It reads CI on the exact commit, calls this project's `tools/land` with the
arguments after `--`, then writes the pin; what it checks and refuses is that
row's to say.

It sets `ZLKTR_LAND_AS_IS=1`, and with exactly that value `tools/land` lands the
branch only as it is. Where main has moved since the branch was based, so that
the rebase would make commits CI has not read, it rebases nothing, builds
nothing, pushes nothing, leaves the branch on its commit and ends 68. Whoever
ran it rebases the branch onto the new main, pushes it, waits for CI on the new
commit and lands again. A branch with a merge of its own, which the rebase
would flatten, ends 68 the same way and says so. Any other value, or none,
rebases as before.
Run `python3 tools/test-land-as-is` to check both locally.
