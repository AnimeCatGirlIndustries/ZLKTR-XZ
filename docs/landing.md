# Landing: how finished work reaches `main`

How the coordinator gets work onto `main`, written down so the umbrella's session can take it
over. The rules are [AGENTS.md](../AGENTS.md), "Landing work"; this is the procedure that
carries them out.

## The lander

Finished branches land one at a time. Inside the umbrella every clone of this project (the
umbrella's `zlktr-xz`, and the clone in each worktree of the umbrella) takes one lock, in the
umbrella's own repository of this project, and `tools/land` brings `main` up to `origin`'s
before it rebases, so a landing made from one clone is under the next one made from another.
A clone that holds the branch itself lands in place: it pushes the checked branch to
`origin`'s `main`, never forcing, and a push refused because `origin` moved meanwhile is
landed again. The standalone checkout beside the umbrella is retired and lands nothing: its
lock is its own.

Each pass, every two minutes:

1. `git fetch origin --prune`.
2. For each branch on `origin`, skip it if it is `main`, `wip/…`, `held/…`, `review/…`, one of
   the parked TDM branches, or a head already tried (a file of tried heads, one SHA a line).
3. Skip it if `git cherry origin/main origin/B` shows no `+` (nothing new).
4. Land it only if `gh run list --branch B` shows `completed success` on that exact head.
5. Make a throwaway worktree on `origin/B`, run `tools/land` there (with `ZLKTR_HOLDER` set and
   `ZLKTR_BUILD_DIR` in the environment: a long-running lander started before the variable
   existed fails every build), and on success delete `origin/B`.
6. On failure, abort the rebase, log the first lines of the error, and record the head as
   tried. A failed rebase goes back to the branch's line to rebase onto `main` and push under a
   new name (`B-2`), since nothing is force pushed. A conflict in documents only (the board, a
   spec's Open) the lander's owner may resolve itself and push as `B-2`.

A branch is held from landing by recording its head as tried. A new head pushed to the same
branch is not held until it is recorded too.

After each landing the lander's owner tells the owner what landed, and tells zlktr-core the
new `main` commit so the umbrella's pointer moves.

## What waits to land, in order

| Branch | Where | State |
|---|---|---|
| `links-no-vault` (`283aee1`), `no-vault-engine` (`c542514`) | `origin` | the evidence sweep's links and engine parts, held for the owner's word on the evidence rules (below) |
