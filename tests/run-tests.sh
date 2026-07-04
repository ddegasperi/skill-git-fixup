#!/usr/bin/env bash
set -euo pipefail
#
# Contract tests for bin/git-fixup.
#
# Asserts every behavior SKILL.md promises — exit codes, guards, and state
# transitions — against throwaway fixture repos. Deterministic, no network,
# no agent involved. TAP-style output; exits non-zero if any test fails.
#
# Run:  skills/git-git-fixup/tests/run-tests.sh

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXUP="$SKILL_DIR/bin/git-fixup"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok $((PASS+FAIL)) - $1"; }
fail() { FAIL=$((FAIL+1)); echo "not ok $((PASS+FAIL)) - $1"; }

# assert_exit <want> <desc> <cmd...>   (runs cmd in $REPO)
assert_exit() {
  local want="$1" desc="$2"; shift 2
  local rc=0
  (cd "$REPO" && "$@") >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then ok "$desc"; else fail "$desc (exit $rc, want $want)"; fi
}

assert_true() {  # assert_true <desc> <cmd...>
  local desc="$1"; shift
  if (cd "$REPO" && "$@") >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi
}

assert_false() {
  local desc="$1"; shift
  if (cd "$REPO" && "$@") >/dev/null 2>&1; then fail "$desc"; else ok "$desc"; fi
}

in_repo() { (cd "$REPO" && "$@"); }

# new_repo <name>: bare origin + work clone, main pushed, cwd-independent.
new_repo() {
  local dir="$TMP/$1"
  git init --bare -q "$dir-origin.git"
  git init -q -b main "$dir"
  git -C "$dir" remote add origin "$dir-origin.git"
  git -C "$dir" config user.email test@test
  git -C "$dir" config user.name test
  REPO="$dir"
}

c() { in_repo git commit -qm "$1"; }   # commit staged/added as-is

# ---------------------------------------------------------------------------
echo "# repo A — happy path"
new_repo a
in_repo bash -c 'echo base > base.txt && git add .'; c "chore: base"
in_repo git push -qu origin main
in_repo git checkout -qb feature
in_repo bash -c 'printf "line1\nline2\n" > auth.txt && git add .'; c "feat: add auth guard"
in_repo bash -c 'echo login > login.txt && git add .'; c "feat: add login page"

assert_exit 0  "find matches unique keyword"            "$FIXUP" find auth
assert_true    "find prints sha + subject"               bash -c "\"$FIXUP\" find auth | grep -q 'feat: add auth guard'"
assert_exit 11 "find with no match exits 11"             "$FIXUP" find zzz-no-such
assert_exit 12 "ambiguous keyword exits 12"              "$FIXUP" find "feat:"
assert_exit 13 "fixup with nothing staged exits 13"      "$FIXUP" fixup auth

in_repo bash -c 'printf "line1\nline2-fixed\n" > auth.txt && git add auth.txt'
assert_exit 0  "fixup with staged change succeeds"       "$FIXUP" fixup auth
assert_true    "fixup created fixup! commit"             bash -c 'git log -1 --format=%s | grep -q "^fixup! feat: add auth guard$"'

PRE="$(in_repo git rev-parse HEAD)"
assert_exit 0  "preview succeeds"                        "$FIXUP" preview
assert_true    "preview shows the fixup line"            bash -c "\"$FIXUP\" preview 2>/dev/null | grep -q '^fixup '"
assert_true    "preview rewrites nothing"                test "$(in_repo git rev-parse HEAD)" = "$PRE"

in_repo bash -c 'echo dirty >> base.txt'
assert_true    "preview works on a dirty tree"           bash -c "\"$FIXUP\" preview 2>/dev/null | grep -q '^pick '"
assert_true    "dirty edit restored after preview"       bash -c '! git diff --quiet -- base.txt'
in_repo git checkout -q base.txt

assert_exit 0  "squash --no-push succeeds"               "$FIXUP" squash --no-push
assert_false   "no fixup! commits remain"                bash -c 'git log --format=%s origin/main..HEAD | grep -q "^fixup!"'
assert_true    "fix folded into the auth commit"         bash -c 'git show "$(git log --format="%H %s" origin/main..HEAD | awk "/add auth guard/{print \$1}")" -- auth.txt | grep -q line2-fixed'
assert_false   "--no-push really did not push"           git rev-parse --verify --quiet origin/feature
assert_exit 0  "push sets upstream on first push"        "$FIXUP" push
assert_true    "remote matches local after push"         bash -c 'test "$(git rev-parse origin/feature)" = "$(git rev-parse HEAD)"'
assert_exit 0  "squash with nothing pending is a no-op"  "$FIXUP" squash

echo "# repo A — reword"
assert_exit 0  "reword replaces a past message"          "$FIXUP" reword login -m "feat: add login form" -m "Body."
assert_true    "reword created amend! commit"            bash -c 'git log -1 --format=%s | grep -q "^amend! feat: add login page$"'
assert_exit 0  "squash folds the amend! in"              "$FIXUP" squash
assert_true    "new subject is live after squash"        bash -c 'git log --format=%s origin/main..HEAD | grep -q "^feat: add login form$"'

echo "# repo B — conflict path"
new_repo b
in_repo bash -c 'echo base > base.txt && git add .'; c "chore: base"
in_repo git push -qu origin main
in_repo git checkout -qb feature
in_repo bash -c 'printf "one\ntail\n" > c.txt && git add .'; c "feat: add c"
in_repo bash -c 'printf "one-c\ntail\n" > c.txt && git add .'; c "feat: change c"
in_repo bash -c 'printf "one-FIX\ntail\n" > c.txt && git add c.txt'
assert_exit 0  "conflicting fixup created"               "$FIXUP" fixup "add c"

PRE="$(in_repo git rev-parse HEAD)"
assert_exit 3  "squash conflict exits 3"                 "$FIXUP" squash
assert_true    "squash auto-aborted (branch untouched)"  test "$(in_repo git rev-parse HEAD)" = "$PRE"
assert_false   "no rebase left in progress"              test -d "$REPO/.git/rebase-merge"

assert_exit 4  "resolve pauses on conflict (exit 4)"     "$FIXUP" resolve
assert_true    "conflict markers present"                grep -q '^<<<<<<< ' c.txt
assert_exit 4  "resolve REFUSES unedited markers"        "$FIXUP" resolve
assert_true    "guard did not advance the rebase"        bash -c 'git diff --name-only --diff-filter=U | grep -q c.txt'

in_repo bash -c 'printf "one-FIX\ntail\n" > c.txt'
assert_exit 4  "resolve advances to second conflict"     "$FIXUP" resolve
in_repo bash -c 'printf "one-c\ntail\n" > c.txt'
assert_exit 0  "resolve completes and pushes"            "$FIXUP" resolve
assert_false   "no fixup! commits remain"                bash -c 'git log --format=%s origin/main..HEAD | grep -q "^fixup!"'
assert_false   "no conflict markers in any commit"       bash -c 'git log -p origin/main..HEAD | grep -q "^+<<<<<<<"'
assert_true    "branch pushed with upstream"             bash -c 'test "$(git rev-parse origin/feature)" = "$(git rev-parse HEAD)"'

echo "# repo B — abort + sentinel"
in_repo bash -c ': > "$(git rev-parse --git-path git-fixup.no-push)"'
assert_exit 0  "abort outside a rebase is safe"          "$FIXUP" abort
assert_false   "abort cleared the --no-push sentinel"    test -f "$REPO/.git/git-fixup.no-push"

echo "# repo C — protected-branch guards"
new_repo c
in_repo bash -c 'echo base > base.txt && git add .'; c "chore: base"
in_repo git push -qu origin main
assert_exit 10 "squash on main refused (exit 10)"        "$FIXUP" squash
assert_exit 10 "resolve on main refused (exit 10)"       "$FIXUP" resolve
assert_exit 10 "preview on main refused (exit 10)"       "$FIXUP" preview
assert_exit 10 "push on main refused (exit 10)"          "$FIXUP" push

# ---------------------------------------------------------------------------
echo "1..$((PASS+FAIL))"
echo "# $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
