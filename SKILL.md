---
name: git-fixup
description: >
  Fixup a past commit: fold a staged fix into an EARLIER commit on the current
  feature branch using git commit --fixup + a headless git rebase --autosquash.
  Use when a staged fix or change belongs to an older commit, when the user
  wants to amend an earlier/past commit (not just HEAD) instead of adding a
  trailing "fix"/"review feedback" commit, when rewording a past commit's
  message, or when squashing accumulated fixup!/amend! commits to clean up the
  branch before opening a PR. Feature branches only — never main/master.
compatibility: Requires git
metadata:
  author: Daniel Degasperi
  version: "1.2"
allowed-tools: Bash(git:*)
---

# git-fixup

Fold a fix into the commit it really belongs to, so the branch reads as if the
mistake never happened.
## Mental model: additive while working, squash at the end

1. **While working** you only ever *add* `fixup!`/`amend!` commits — this never
   rewrites history, so the working tree and the human's context stay safe.
2. **Before the PR** you run one squash step that melts every `fixup!` into its
   target, producing a clean, linear history, and force-pushes the branch.

## Guardrails (enforced by the script)

- **Feature branch only.** History-rewriting commands refuse (exit `10`) on
  `main`, `master`, or the repo's default branch.
- **Shared history untouched.** The squash base is the merge-base with the
  default branch — nothing at or below the branch point is ever rewritten.
- **Headless.** `GIT_SEQUENCE_EDITOR` is injected so Git never opens an
  interactive editor.
- **Recoverable.** A batch squash that hits a conflict auto-aborts back to the
  pre-squash state.
- **Push is `--force-with-lease`**, so a teammate's new commits are never
  clobbered.

## The helper script

All git mechanics live in `bin/git-fixup` inside this skill's
directory. Resolve its absolute path once and call its subcommands — never
hand-run `git rebase -i` yourself:

```bash
FIXUP="<absolute path to this skill's directory>/bin/git-fixup"
```

| Command | What it does |
|---|---|
| `find <keyword>` | Show the branch commit whose message matches `<keyword>`. Read-only. |
| `fixup <keyword\|sha>` | Commit the **staged** changes as a `fixup!` for that commit. Additive, always safe. |
| `reword <keyword\|sha> (-m\|-F\|--stdin)` | Replace that commit's **message** via an `amend!` commit; any **staged** changes fold in too. Additive, always safe. |
| `preview` | Print the autosquash plan **without executing** (dry run). Read-only. |
| `squash [--no-push]` | Headless batch autosquash of all `fixup!`/`amend!`s, then push. `--no-push` stops after the rewrite. Auto-aborts on conflict. |
| `resolve [--no-push]` | One-by-one autosquash that **pauses on each conflict**. Fix the listed files, re-run. Pushes when done unless `--no-push`. |
| `abort` | Abort an in-progress rebase, back to a safe state. |
| `push` | Push the current branch with `--force-with-lease`. |
| `status` | Branch, default branch, base, pending `fixup!`/`amend!`s, rebase state, rewrite-safety. |

Exit codes and what to do about them:

- `3` — batch squash hit a conflict and auto-aborted → switch to Phase C.
- `4` — `resolve` paused on a conflict → fix the listed files, re-run `resolve`.
- `10` — refused, protected branch → checkout a feature branch first.
- `11` / `12` — keyword matched none / many (candidates are printed) → adjust
  the keyword or pass the SHA.
- `13` — nothing staged → stage the fix first.

---

## Phase A — patch a past commit (do this freely, anytime)

1. Identify the commit the fix belongs to. If you don't have its SHA, search by
   keyword:
   ```bash
   "$FIXUP" find auth          # -> <sha> feat: add auth guard
   ```
2. Make and **stage** the fix with your normal tools (`git add ...`). This skill
   does not stage for you — use `git-stage-correlated` if you need to split work.
3. Create the fixup:
   ```bash
   "$FIXUP" fixup auth          # or: "$FIXUP" fixup <sha>
   ```
   This adds a `fixup! <original subject>` commit. Repeat as often as needed.

### Patching a past commit's *message* (rename, typo, reworded scope)

When the fix is to the **message** — not (or not only) the code — use `reword`.
It creates an `amend!` commit, which `squash` folds in headlessly:

```bash
"$FIXUP" reword auth -m "feat: add auth guard" -m "Body paragraph, optional."
```

- The first `-m` becomes the commit's new subject; further `-m`/`-F`/`--stdin`
  add body paragraphs. Use `-F file` or `--stdin` for long messages.
- If you **also** stage changes before `reword`, they fold into the same target
  in one pass — content + message rewritten together.
- Author the new message with `git-commit-message-generator` if it should match
  the repo's commit conventions, then pass it here.

## Phase B — clean up before the PR

1. Preflight:
   ```bash
   "$FIXUP" status              # confirm: feature branch, pending fixups listed
   "$FIXUP" preview             # eyeball the exact rewrite plan — nothing executed
   ```
2. Squash everything in one shot:
   ```bash
   "$FIXUP" squash              # add --no-push to review the rewrite before it leaves your machine
   ```
   - Exit `0` → history is rewritten, the branch is force-pushed, done. (With
     `--no-push` it stops here; run `"$FIXUP" push` once you're happy.)
   - Exit `3` → the batch auto-aborted; the branch is untouched and safe. Go to
     Phase C.

## Phase C — resolve conflicts (only if `squash` exited `3`)

Fold the fixups in one isolated commit at a time, using your ordinary
file-editing tools — never by hand-running rebase commands:

1. Run `"$FIXUP" resolve`.
2. Exit `4` → it paused and printed the conflicted file(s). Open each file,
   resolve the `<<<<<<<` / `=======` / `>>>>>>>` markers to the intended
   result, and **save** — do *not* `git add`; the next `resolve` stages for
   you (and refuses to continue while any markers remain). Go to step 1.
3. Exit `0` → all fixups are folded in, history is clean, and the branch is
   force-pushed. Done.

Each pause isolates a single commit being replayed, so every conflict is small
and local. To back all the way out mid-resolution: `"$FIXUP" abort`.

Before resolving your first conflict — or if the loop behaves unexpectedly —
read [references/conflict-resolution.md](references/conflict-resolution.md)
for the strategy behind auto-abort + isolated resolution.

## Edge cases

- **Dirty working tree at squash time** → handled automatically via
  `--autostash`; your uncommitted work is restored afterward.
- **Nothing to squash** → `squash`/`resolve` no-op with a message.
- **Branch not yet pushed** → the push sets the upstream (`-u`) instead of
  force-pushing.
- **Fixup targets a commit already on the default branch** → that commit is
  below the squash base and is intentionally left alone; the `fixup!` stays
  pending. Rework the fix as a normal commit instead.
