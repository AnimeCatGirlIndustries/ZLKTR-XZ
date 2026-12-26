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
for that lock. Exit 68 is a landing asked for as it is whose main had moved (below).
Use `lsof` on the reported path to check holders. Keep the lock file in place
even if the recorded PID has exited. The kernel releases it on the last close.
Run `python3 tools/test-land-lock` to check contention and crash recovery locally.

The machine tests a landing adds are run by the build directly, and anything but a pass
stops the landing: a start that was not run or is void ([unit.md](unit.md#the-emulator))
is run again before landing.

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
