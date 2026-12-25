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
the 60 second wait, or use zero to fail immediately. Exit 75 reports contention
for that lock.
Use `lsof` on the reported path to check holders. Keep the lock file in place
even if the recorded PID has exited. The kernel releases it on the last close.
Run `python3 tools/test-land-lock` to check contention and crash recovery locally.

The machine tests a landing adds are run by the build directly, and anything but a pass
stops the landing: a start that was not run or is void ([unit.md](unit.md#the-emulator))
is run again before landing.

## Proposed: one landing command

This project agrees to row 7 of the umbrella's contract for kernel work in a
worktree (`../DEVELOPMENT.md`, "Kernel work in a worktree"), which is proposed
and not built. For this project the umbrella's command calls `tools/land`
and then writes the pin; what it checks and refuses is that row's to say.
Until it is built, steps 3 and 4 above are done by hand.
