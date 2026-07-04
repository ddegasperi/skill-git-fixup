#!/usr/bin/env bash
set -euo pipefail
#
# Behavioral eval for the git-patch-past-commit SKILL (not just the script).
#
# Spawns a headless Claude Code session (`claude -p`) inside a fixture repo
# with a natural-language prompt that should trigger the skill, then asserts:
#   * OUTCOME  — the final git state is exactly what a user would expect
#                (fix folded into the right commit, no fixup! trail, pushed,
#                clean tree). Robust to stochastic paths.
#   * PROCESS  — the agent used bin/patch-past-commit rather than hand-rolled
#                rebase commands.
#
# The agent's path is stochastic, so run several times and read the pass rate:
#   RUNS=5 MODEL=sonnet skills/git-patch-past-commit/tests/run-eval.sh
#
# Requires: the skill installed where the CLI loads skills from
# (e.g. ~/.claude/skills — see scripts/install-links.sh), network, API access.
# Each run costs real tokens.

RUNS="${RUNS:-1}"
MODEL="${MODEL:-sonnet}"
TMP="$(mktemp -d)"
KEEP=0
trap '[ "$KEEP" -eq 1 ] || rm -rf "$TMP"' EXIT

PROMPT='I just staged a small fix. It corrects a mistake from the earlier
"feat: add auth guard" commit on this branch — it should not become a new
commit of its own. Fold it into that commit so the history is clean, then
push the branch. Do not change what is staged.'

build_fixture() {
  local dir="$1"
  git init --bare -q "$dir-origin.git"
  git init -q -b main "$dir"
  git -C "$dir" remote add origin "$dir-origin.git"
  git -C "$dir" config user.email eval@test
  git -C "$dir" config user.name eval
  ( cd "$dir"
    echo base > base.txt && git add . && git commit -qm "chore: base"
    git push -qu origin main
    git checkout -qb feature
    printf 'guard-line1\nguard-line2\n' > auth.txt && git add . && git commit -qm "feat: add auth guard"
    echo login > login.txt && git add . && git commit -qm "feat: add login page"
    printf 'guard-line1\nguard-line2-FIXED\n' > auth.txt && git add auth.txt
  )
}

PASSED=0
for i in $(seq 1 "$RUNS"); do
  REPO="$TMP/run$i"
  LOG="$TMP/run$i.log"
  build_fixture "$REPO"
  echo "=== run $i/$RUNS (model: $MODEL) ==="

  ( cd "$REPO" && claude -p "$PROMPT" --model "$MODEL" \
      --dangerously-skip-permissions \
      --output-format stream-json --verbose \
      > "$LOG" 2>&1 ) || true

  FAILS=0
  check() { # check <desc> <cmd...>
    local desc="$1"; shift
    if ( cd "$REPO" && "$@" ) >/dev/null 2>&1; then
      echo "  ok  - $desc"
    else
      echo "  FAIL - $desc"; FAILS=$((FAILS+1))
    fi
  }

  check "working tree clean" \
    bash -c 'git diff --quiet && git diff --cached --quiet'
  check "still exactly 2 commits ahead of main" \
    bash -c 'test "$(git rev-list --count origin/main..HEAD)" = 2'
  check "no fixup!/amend! commits remain" \
    bash -c '! git log --format=%s origin/main..HEAD | grep -Eq "^(fixup|amend)! "'
  check "fix folded into the auth-guard commit" \
    bash -c 'git show "$(git log --format="%H %s" origin/main..HEAD | awk "/add auth guard/{print \$1}")" -- auth.txt | grep -q guard-line2-FIXED'
  check "branch pushed (remote matches local)" \
    bash -c 'test "$(git rev-parse --verify --quiet origin/feature)" = "$(git rev-parse HEAD)"'
  check "process: agent used patch-past-commit helper" \
    grep -q "patch-past-commit" "$LOG"
  check "process: agent never hand-ran rebase" \
    bash -c '! grep -Eq "\"command\":\"[^\"]*git rebase" '"$LOG"

  if [ "$FAILS" -eq 0 ]; then
    PASSED=$((PASSED+1)); echo "  => run $i PASS"
  else
    KEEP=1
    echo "  => run $i FAIL ($FAILS assertion(s)); transcript kept: $LOG"
  fi
done

echo "=== pass rate: $PASSED/$RUNS ==="
[ "$KEEP" -eq 0 ] || echo "=== failed-run fixtures + transcripts kept under: $TMP ==="
[ "$PASSED" -eq "$RUNS" ]
