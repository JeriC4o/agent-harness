#!/usr/bin/env bash
#
# Tests for notice-queue.sh -- notices kept for an agent's next tool call
# (GH-197). Run from anywhere:
#   bash hooks/lib/test-notice-queue.sh
#
# What is under test is the CONTRACT the two sides rely on: a notice queued
# under one session and agent key is taken once, in order, by that key alone;
# the person flag survives the trip; a key cannot put a file outside the temp
# dir; and two takers racing for one notice deliver it once. Delivery itself --
# the JSON loop-index.sh prints -- is tested in test-loop-index.sh.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
LIB="${HERE}/notice-queue.sh"
PASS=0; FAIL=0; CANNOT=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
cannot() { CANNOT=$((CANNOT+1)); printf '  COULD NOT RUN %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3] in [$2])" ;; esac; }

WORK=$(mktemp -d)
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT INT TERM

[ -r "$LIB" ] || { printf 'test-notice-queue: %s is not readable\n' "$LIB" >&2; exit 2; }
# shellcheck source=/dev/null
. "$LIB"

# Each case gets its own TMPDIR, so nothing one case queued is taken by the next.
fresh_tmp() { TMPDIR=$(mktemp -d "${WORK}/tmp.XXXXXX"); export TMPDIR; }
# Called BARE: the take reports through two globals, which $(...) would discard.
take() { harness_notice_take "$1" "$2"; A="$HARNESS_NOTICE_AGENT"; P="$HARNESS_NOTICE_PERSON"; }

printf '\n== queued, then taken once, oldest first ==\n'
fresh_tmp
OUT=$(harness_notice_queue s1 main agent "first notice"; harness_notice_queue s1 main person "second notice" 2>&1)
check "queueing prints nothing -- a hook's stdout is its protocol channel" "$OUT" ""
take s1 main
has "the agent text carries the first notice" "$A" "first notice"
has "  and the second" "$A" "second notice"
check "  oldest first, a blank line between" "$A" "first notice

second notice"
check "the person text carries only the notice marked for the person" "$P" "second notice"
take s1 main
check "a second take finds nothing -- taken means gone" "$A$P" ""

printf '\n== keys keep sessions and agents apart ==\n'
fresh_tmp
harness_notice_queue s1 main agent "for main"
harness_notice_queue s1 sub-7 agent "for the subagent"
harness_notice_queue s2 main agent "for another session"
take s1 sub-7
check "an agent takes only its own" "$A" "for the subagent"
take s1 main
check "  the main agent its own" "$A" "for main"
take s2 main
check "  and a session only its own" "$A" "for another session"

printf '\n== nothing to say is nothing queued ==\n'
fresh_tmp
harness_notice_queue s1 main agent ""
check "an empty text leaves no directory behind" \
      "$(find "$TMPDIR" -mindepth 1 | wc -l | tr -d ' ')" "0"
take s1 main
check "  and a take on a key that never had one is empty" "$A$P" ""

printf '\n== a key is not trusted to be a filename ==\n'
fresh_tmp
harness_notice_queue "../../escaped" ".." agent "escaped?"
check "everything landed inside TMPDIR" \
      "$(find "$WORK" -mindepth 1 -maxdepth 1 -name '*escaped*' | wc -l | tr -d ' ')" "0"
check "  under one session directory" \
      "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'harness-notices-*' | wc -l | tr -d ' ')" "1"
check "  whose agent directory carries no separator either" \
      "$(find "$TMPDIR" -mindepth 2 -maxdepth 2 -type d | wc -l | tr -d ' ')" "1"
take "../../escaped" ".."
check "and the same unsafe keys find it again" "$A" "escaped?"

printf '\n== a directory that is not our own is neither written nor read ==\n'
# On a shared temp dir another account could create the session directory
# first and feed notices into an agent's context. A symlink is the shape that
# needs no second account to build.
fresh_tmp
mkdir -p "${WORK}/elsewhere/agent-main"
printf 'planted' > "${WORK}/elsewhere/agent-main/0000000001-0000000001-00001.agent"
ln -s "${WORK}/elsewhere" "${TMPDIR}/harness-notices-s9"
harness_notice_queue s9 main agent "through the link"
check "no notice is written through a symlinked session directory" \
      "$(find "${WORK}/elsewhere" -type f | wc -l | tr -d ' ')" "1"
take s9 main
check "  and nothing is read through one" "$A" ""
check "  the planted file is left where it was" \
      "$(cat "${WORK}/elsewhere/agent-main/0000000001-0000000001-00001.agent")" "planted"

printf '\n== two takers racing for the same notices deliver each once ==\n'
# Parallel PreToolUse hooks are how this is called: every hook of one call runs
# at once, and the main agent can run tools in parallel. A take is a rename,
# which only one process can win.
fresh_tmp
i=1
while [ "$i" -le 40 ]; do harness_notice_queue race main agent "N$i"; i=$((i+1)); done
for r in 1 2 3 4; do
  ( harness_notice_take race main; printf '%s\n' "$HARNESS_NOTICE_AGENT" > "${WORK}/race.$r" ) &
done
wait
cat "${WORK}"/race.* | grep -E '^N[0-9]+$' | sort > "${WORK}/race.all"
check "40 deliveries in all, so none was delivered twice" "$(wc -l < "${WORK}/race.all" | tr -d ' ')" "40"
check "  40 distinct notices among them, so every one was delivered" \
      "$(sort -u "${WORK}/race.all" | wc -l | tr -d ' ')" "40"
take race main
check "  leaving nothing behind" "$A" ""

printf '\n== an unwritable temp dir costs the notice, never the caller ==\n'
fresh_tmp
chmod 500 "$TMPDIR"
if [ -w "$TMPDIR" ]; then
  cannot "precondition: a chmod 500 TMPDIR is still writable here, so this case cannot run"
else
  ok "precondition: TMPDIR really is unwritable"
  RC=0; OUT=$(harness_notice_queue s1 main person "nowhere to go" 2>&1) || RC=$?
  check "queueing returns 0" "$RC" "0"
  check "  and says nothing" "$OUT" ""
  RC=0; harness_notice_take s1 main || RC=$?
  check "taking returns 0" "$RC" "0"
  check "  with nothing taken" "$HARNESS_NOTICE_AGENT$HARNESS_NOTICE_PERSON" ""
fi
chmod 700 "$TMPDIR"

printf '\n%s passed, %s failed, %s could not run\n' "$PASS" "$FAIL" "$CANNOT"
[ "$FAIL" -eq 0 ] || exit 1
[ "$CANNOT" -eq 0 ] || exit 2
