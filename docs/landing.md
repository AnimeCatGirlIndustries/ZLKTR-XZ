# Integrating XZ

Work on a branch in an isolated checkout. For a change spanning components,
use the umbrella's worktree procedure. Keep the component branch in its own clone.

1. Bring the branch up to date with the intended base. Inspect the staged diff
   for private data and check that the spec and tests match the implementation.
2. Run the [checks for the affected boundaries](../AGENTS.md#test-selection).
   Commit by path and push the branch. Keep proposals separate from release work.
3. Verify CI against the exact revision. Resolve conflicts on the branch and
   recheck affected behavior. Published dependencies must be available before
   consumers reference them, including the Core and tools commits
   in `build.zig.zon`.
4. Record the integrated revision in the umbrella and run the workspace checks.
   Report the commit, checks performed and unresolved validation.

Steps 3 and 4 are the umbrella's `tools/land` (its `docs/development/landing.md`),
run from the task's worktree with this checkout on the branch:

    tools/land zlktr-xz COMMIT --review NAME

It builds nothing. It lands a commit that holds the published main and whose checks are
green on that exact commit, then writes the pin. A branch main has moved past is rebased,
pushed and checked again first.

## Builds and areas before a landing

`zig build` and `zig build test` each start as many compilers as the host has processors
(the ARM test roots, seven at once), so in an umbrella they run with a job cap,
at once, whatever else builds. The rule is the umbrella's (`docs/development/builds.md`, "Wide
builds", and `tools/wide`); this project holds no cap of its own beside it:

    ../tools/wide sh -c 'zig build -j"$ZLKTR_BUILD_JOBS" test'

The single quotes leave the figure to the inner shell. The umbrella's `tools/test xz` does
the same. In a clone with no umbrella, give `-j` at half the host's processors.

Run the affected machine areas on the branch's commit before the landing
([unit.md](unit.md#the-emulator)).
