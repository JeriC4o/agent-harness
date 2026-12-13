#!/usr/bin/env bash
#
# Tests for how check-fix-plan.sh reports a verdict file it cannot write. Run
# from anywhere:
#   bash skills/task/scripts/test-check-fix-plan-report.sh
#
# A suite of its own because test-check-fix-plan.sh is already past the file
# size limit. What is under test: the shared appender (hooks/lib/ledger-write.sh)
# QUEUES its failure report for a hook session's next tool call, because a
# hook's stderr at exit 0 reaches nobody. This script is no hook -- the agent
# runs it through Bash, so its stderr IS the agent's tool output -- and no hook
# session ever takes a notice queued under its key. So it replaces the report:
# one sentence on stderr, about the verdict file, once per run, nothing queued.
#
# The gate runs BY FULL PATH, as the skill invokes it.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
GATE="${HERE}/check-fix-plan.sh"
PASS=0; FAIL=0; CANNOT=0
ok()    { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()   { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
cannot(){ CANNOT=$((CANNOT+1)); printf '  COULD NOT RUN %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- expected [$3] in [$2]" ;; esac; }

WORK=$(mktemp -d)
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT INT TERM
# The loop dir is exported so no run of the gate can write the developer's real
# verdict file; the cases below point the verdict dir somewhere unwritable.
export HARNESS_LOOP_DIR="${WORK}/loops"; mkdir -p "$HARNESS_LOOP_DIR"

command -v jq >/dev/null 2>&1 \
  || { printf 'test-check-fix-plan-report: jq is absent, so no verdict row can be built\n' >&2; exit 2; }

# One repository whose progress file holds one open finding and a plan over the
# size threshold. `plan` escalates it and writes a verdict row -- the write
# under test -- without needing a round base.
FIX="${WORK}/repo"
mkdir -p "$FIX/docs" "$FIX/ai-docs/plans"
git -C "$FIX" init -q .
printf 'ai-docs/plans/*.progress.md\n' > "$FIX/.gitignore"
awk 'BEGIN { for (i = 1; i <= 40; i++) print "line " i }' > "$FIX/docs/workflow.md"
git -C "$FIX" add -A
git -C "$FIX" -c user.email=t@t -c user.name=t commit -qm init
PROG="$FIX/ai-docs/plans/t.progress.md"
{
  printf '# Progress\n\n## Self-Review (Round 1)\n\n**Verdict:** REJECT\n\n'
  printf '| # | File:line | Severity | Finding | Status |\n|---|---|---|---|---|\n'
  printf '| 1 | docs/workflow.md:10 | major | A thing | ⬜ Open |\n'
  printf '\n## Fix Plan (Round 1)\n\n**round_base:** x\n'
  printf '**verification:** the suite\n**declared_changed_lines:** 151\n\n'
  printf '| # | Disposition | Target file:line | Expected changed lines (max(added,removed)) | Arm A — artefact sentence at stake |\n'
  printf '|---|---|---|---|---|\n| 1 | fix | docs/workflow.md:10 | 151 | none |\n'
} > "$PROG"

printf '\n== control: a writable verdict file takes the row and nothing is said ==\n'
OK_DIR="${WORK}/verdicts-ok"
RC=0
HARNESS_VERDICT_DIR="$OK_DIR" TMPDIR="$WORK" "$GATE" plan "$PROG" > "${WORK}/out0" 2> "${WORK}/err0" || RC=$?
check "the plan escalates" "$RC" "1"
check "  and writes its verdict row" "$(grep -c . "${OK_DIR}/verdicts.jsonl" 2>/dev/null)" "1"
check "  with nothing on stderr" "$(wc -c < "${WORK}/err0" | tr -d ' ')" "0"

printf '\n== an unwritable verdict file is said on stderr, once, and nothing is queued ==\n'
RO="${WORK}/ro"; mkdir -p "$RO"; chmod 500 "$RO"
if [ -w "$RO" ]; then
  cannot "precondition: a chmod 500 directory is still writable here, so these legs cannot run"
else
  ok "precondition: the verdict directory really cannot be created"
  TQ="${WORK}/tq"; mkdir -p "$TQ"
  RC=0
  HARNESS_VERDICT_DIR="${RO}/nope" TMPDIR="$TQ" "$GATE" plan "$PROG" > "${WORK}/out1" 2> "${WORK}/err1" || RC=$?
  check "the verdict is unchanged by the failed write" "$RC" "1"
  has   "  as stdout reports" "$(cat "${WORK}/out1")" "decision=ESCALATE"
  has   "  and the agent is told on stderr, about the verdict file" "$(cat "${WORK}/err1")" \
        "the verdict file ${RO}/nope/verdicts.jsonl could not be written"
  check "  once" "$(grep -c 'could not be written' "${WORK}/err1")" "1"
  check "  with nothing queued for a hook session that will never take it" \
        "$(find "$TQ" -name 'harness-notices-*' | wc -l | tr -d ' ')" "0"
  RC=0
  HARNESS_VERDICT_DIR="${RO}/nope" TMPDIR="$TQ" "$GATE" plan "$PROG" > "${WORK}/out2" 2> "${WORK}/err2" || RC=$?
  check "a second run says it again -- once per RUN, since each run loses its own row" \
        "$(grep -c 'could not be written' "${WORK}/err2")" "1"
fi
chmod 700 "$RO"

printf '\n%s passed, %s failed, %s could not run\n' "$PASS" "$FAIL" "$CANNOT"
[ "$FAIL" -eq 0 ] || exit 1
[ "$CANNOT" -eq 0 ] || exit 2
