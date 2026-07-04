# Abort, Analyze & Split — why conflicts are resolved this way

The mechanical loop lives in `SKILL.md` Phase C. This file explains the
strategy behind it — read it when the loop behaves unexpectedly or you are
tempted to hand-run rebase commands instead.

## Why a batch autosquash is dangerous to leave half-done

When `git rebase --autosquash` replays many commits and one of them conflicts,
Git stops **mid-rebase in a detached-HEAD state**, with conflict markers in the
working tree and a partially-rewritten history. For an automated agent this is
the worst place to be:

- `git status` / `git log` show a state that doesn't match either the old or the
  new history, so the agent's model of "where am I" breaks.
- Multiple commits may still be queued, so resolving one conflict can surface
  the next — a cascade the agent has to track across turns.
- The temptation to "just reset" is high, and that destroys work.

## The strategy: get back to safety first, then isolate

`patch-past-commit squash` therefore **never leaves a failed batch in progress**.
On the first conflict it runs `git rebase --abort` automatically, returning the
branch to exactly its pre-squash state — every `fixup!` commit still present,
nothing rewritten, working tree clean. The agent is back on solid ground before
it has to reason about anything.

Resolution then happens deliberately, **one isolated commit at a time**, via
`patch-past-commit resolve`:

```
resolve  ──▶  starts the autosquash, but PAUSES (does not abort) on each conflict
   │
   ├─ exit 4 ─▶  prints the conflicted files; you edit them with normal tools,
   │             save, and call `resolve` again (it stages + continues for you)
   │
   └─ exit 0 ─▶  all fixups folded in, history clean, branch force-pushed
```

Each pause corresponds to **exactly one commit being replayed**. That is the
"split": instead of one giant tangled conflict, you get a sequence of small,
local ones, each scoped to a single change. You resolve them the way you'd edit
any file — there are no rebase incantations to run by hand.

`resolve` also guards against the loop's one remaining failure mode: if it is
re-run while a conflicted file still contains `<<<<<<<` markers, it refuses
(exit `4` again) instead of committing the markers into history.

## Why not just hand the agent the raw rebase?

Because the three failure modes above (broken "where am I", cascading conflicts,
panic resets) all stem from leaving the agent inside the half-finished rebase.
Auto-abort + an idempotent `resolve` loop converts an open-ended, stateful,
editor-driven operation into a simple, repeatable contract: *run a command; if it
says "conflict", fix the named files and run it again.* That is something an
agent can do reliably.
