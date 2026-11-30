#!/usr/bin/env bash
#
# Every could-not-compute case is asserted on its exit status AND on the absence
# of the word "unchanged": the one reading this helper exists to prevent is a
# failure to compute taken for a plan nobody edited.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
PF="${HERE}/plan-freeze.sh"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
same() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case $2 in *"$3"*) ok "$1" ;; *) bad "$1 (no [$3] in: $2)" ;; esac; }
hasnt() { case $2 in *"$3"*) bad "$1 (found [$3] in: $2)" ;; *) ok "$1" ;; esac; }

command -v git >/dev/null 2>&1 || { printf 'cannot run: git absent\n' >&2; exit 2; }

D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT

run() { OUT=$(bash "$PF" "$@" 2>&1); RC=$?; }
not_computed() { # <label>
  same "$1 -> exit 2" "$RC" 2
  has  "  says it could not compute" "$OUT" "verdict=could-not-compute"
  hasnt "  and never reads as unchanged" "$OUT" "verdict=unchanged"
}

R="$D/repo"
mkdir -p "$R/ai-docs/plans/done" "$R/src"
git -C "$R" init -q
git -C "$R" config user.email t@t
git -C "$R" config user.name t
S="$R/ai-docs/plans/2026-01-01-x.spec.md"
G="$R/ai-docs/plans/2026-01-01-x.design.md"
printf '# Spec\n\nCriterion one.\n' > "$S"
printf '# Design\n\nItem one.\n' > "$G"
printf 'a\n' > "$R/src/a"
git -C "$R" add -A
git -C "$R" commit -q -m base
BASE_SHA=$(git -C "$R" rev-parse HEAD)

printf '\n== no freeze yet ==\n'
run find "$S"; not_computed "a plan with no freeze"
has "  and names the trailer it looked for" "$OUT" "Plan-Freeze: 2026-01-01-x"
printf 'b\n' > "$R/src/a"
git -C "$R" commit -q -am 'GH-1: work' -m 'Plan-Freeze: 2026-01-01-x' -m 'A paragraph after it.'
run find "$S"; not_computed "the key on a line outside the trailer block"
git -C "$R" commit -q --allow-empty -m 'another plan' -m 'Plan-Freeze: 2026-01-01-x-more'
run find "$S"; not_computed "a longer plan name sharing this one as a prefix"

printf '\n== the freeze ==\n'
git -C "$R" commit -q --allow-empty -m 'GH-1: freeze' -m 'Plan-Freeze: 2026-01-01-x'
F1=$(git -C "$R" rev-parse HEAD)
run find "$S"
same "find exits 0" "$RC" 0
has  "  naming the freeze commit" "$OUT" "freeze=${F1}"
has  "  and the plan" "$OUT" "plan=2026-01-01-x"
run find "$G"
has  "the design names the same freeze" "$OUT" "freeze=${F1}"
bash "$PF" show "$G" > "$D/shown"
same "show exits 0" "$?" 0
same "show prints the document's committed bytes" "$(cmp -s "$D/shown" "$G" && echo same)" same
run diff "$S" "$G"
same "diff of an untouched plan exits 0" "$RC" 0
has  "  unchanged, both documents compared" "$OUT" "verdict=unchanged freeze=${F1} documents=2 changed=0"
hasnt "  and prints no hunk" "$OUT" "@@"

printf '\n== a change since the freeze, uncommitted ==\n'
printf '# Design\n\nItem one, as shipped.\n' > "$G"
run diff "$S" "$G"
same "diff of a corrected design exits 0, not the findings code" "$RC" 0
has  "  changed, one of two" "$OUT" "verdict=changed freeze=${F1} documents=2 changed=1"
has  "  with the removed line" "$OUT" "-Item one."
has  "  and the added line" "$OUT" "+Item one, as shipped."
bash "$PF" show "$G" > "$D/shown"
same "show still prints the text as frozen" "$(cat "$D/shown")" "$(printf '# Design\n\nItem one.')"

printf '\n== another plan frozen later on the same branch ==\n'
printf '# Spec\n' > "$R/ai-docs/plans/2026-02-02-y.spec.md"
git -C "$R" add ai-docs/plans/2026-02-02-y.spec.md
git -C "$R" commit -q -m 'GH-2: freeze' -m 'Plan-Freeze: 2026-02-02-y'
run find "$S"
has  "is never matched" "$OUT" "freeze=${F1}"

printf '\n== the move into the archive ==\n'
git -C "$R" add "$G"
git -C "$R" commit -q -m 'GH-1: work'
git -C "$R" mv ai-docs/plans/2026-01-01-x.spec.md ai-docs/plans/done/
git -C "$R" mv ai-docs/plans/2026-01-01-x.design.md ai-docs/plans/done/
git -C "$R" commit -q -m 'GH-1: archive'
AS="$R/ai-docs/plans/done/2026-01-01-x.spec.md"
AG="$R/ai-docs/plans/done/2026-01-01-x.design.md"
run diff "$AS"
has  "the archived spec reads as no change" "$OUT" "verdict=unchanged freeze=${F1} documents=1 changed=0"
run diff "$AG"
has  "the archived design still shows only the correction" "$OUT" "documents=1 changed=1"
has  "  against its path at the freeze" "$OUT" "ai-docs/plans/2026-01-01-x.design.md (freeze ${F1})"

printf '\n== a new freeze of the same plan ==\n'
git -C "$R" commit -q --allow-empty -m 'GH-1: re-freeze' -m 'Plan-Freeze: 2026-01-01-x'
F2=$(git -C "$R" rev-parse HEAD)
run diff "$AS" "$AG"
has  "the latest freeze is the one read" "$OUT" "verdict=unchanged freeze=${F2} documents=2 changed=0"

printf '\n== a rebase ==\n'
git -C "$R" checkout -q -b side "$BASE_SHA"
printf 'side\n' > "$R/side"
git -C "$R" add side
git -C "$R" commit -q -m side
git -C "$R" checkout -q -
BEFORE=$(bash "$PF" show "$AG")
git -C "$R" rebase -q side
run find "$AS"
same "after a rebase find still exits 0" "$RC" 0
hasnt "  on a rewritten commit" "$OUT" "freeze=${F2}"
same "  whose document text is unchanged" "$(bash "$PF" show "$AG")" "$BEFORE"
run diff "$AS" "$AG"
has  "  and the plan still reads as unchanged" "$OUT" "verdict=unchanged"

printf '\n== the latest freeze by ancestry, not by commit time ==\n'
A="$D/ancestry"
mkdir -p "$A/ai-docs/plans"
git -C "$A" init -q
git -C "$A" config user.email t@t
git -C "$A" config user.name t
W="$A/ai-docs/plans/2026-04-04-w.spec.md"
printf '# Spec\n' > "$W"
git -C "$A" add -A
at() { GIT_AUTHOR_DATE=$1 GIT_COMMITTER_DATE=$1 git -C "$A" "${@:2}"; }
at 2030-01-01T00:00:00Z commit -q -m base
BASE_A=$(git -C "$A" rev-parse HEAD)
at 2030-01-02T00:00:00Z commit -q --allow-empty -m freeze -m 'Plan-Freeze: 2026-04-04-w'
OLD=$(git -C "$A" rev-parse HEAD)
git -C "$A" checkout -q -b later
at 2001-01-01T00:00:00Z commit -q --allow-empty -m 're-freeze, its clock behind' -m 'Plan-Freeze: 2026-04-04-w'
NEW=$(git -C "$A" rev-parse HEAD)
git -C "$A" checkout -q -b other "$OLD"
at 2030-01-03T00:00:00Z commit -q --allow-empty -m 'other work'
at 2030-01-04T00:00:00Z merge -q --no-ff -m merge later
run find "$W"
same "a freeze another freeze descends from is passed over, whatever the commit times" "$RC" 0
has  "  for the one descending from it" "$OUT" "freeze=${NEW}"

git -C "$A" checkout -q -b one-side "$BASE_A"
at 2030-02-01T00:00:00Z commit -q --allow-empty -m 'freeze on one side' -m 'Plan-Freeze: 2026-04-04-w'
P=$(git -C "$A" rev-parse HEAD)
git -C "$A" checkout -q -b other-side "$BASE_A"
at 2030-02-02T00:00:00Z commit -q --allow-empty -m 'freeze on the other' -m 'Plan-Freeze: 2026-04-04-w'
Q=$(git -C "$A" rev-parse HEAD)
at 2030-02-03T00:00:00Z merge -q --no-ff -m merge one-side
run find "$W"; not_computed "two freezes neither of which descends from the other"
hasnt "  and neither is found" "$OUT" "verdict=found"
has  "  naming the one" "$OUT" "$P"
has  "  and the other" "$OUT" "$Q"

printf '\n== could not compute ==\n'
printf '# Design\n' > "$R/ai-docs/plans/2026-03-03-z.design.md"
git -C "$R" add ai-docs/plans/2026-03-03-z.design.md
git -C "$R" commit -q -m 'GH-3: freeze, with the design left out' -m 'Plan-Freeze: 2026-03-03-z'
git -C "$R" rm -q --cached ai-docs/plans/2026-03-03-z.design.md
git -C "$R" commit -q -m 'GH-3: drop'
git -C "$R" commit -q --allow-empty -m 'GH-3: freeze again' -m 'Plan-Freeze: 2026-03-03-z'
run diff "$R/ai-docs/plans/2026-03-03-z.design.md"; not_computed "a freeze whose tree lacks the document"
run show "$R/ai-docs/plans/2026-03-03-z.design.md"
same "show of it exits 2" "$RC" 2
run diff "$R/src/a"; not_computed "a path that is no plan document"
run diff "$R/ai-docs/plans/2026-01-01-gone.spec.md"; not_computed "a document that does not exist"
run diff "$AS" "$R/ai-docs/plans/2026-02-02-y.spec.md"; not_computed "two plans in one call"
N="$D/nogit"; mkdir -p "$N"; printf '# Spec\n' > "$N/a.spec.md"
run diff "$N/a.spec.md"; not_computed "a document outside any git work tree"
FAKE="$D/fakebin"; mkdir -p "$FAKE"
REALGIT=$(command -v git)
cat > "$FAKE/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  case \$a in log) printf '\036abc\n%%(trailers:key=Plan-Freeze,unfold)\n'; exit 0 ;; esac
done
exec "$REALGIT" "\$@"
EOF
chmod +x "$FAKE/git"
OUT=$(PATH="$FAKE:$PATH" bash "$PF" diff "$AS" 2>&1); RC=$?
not_computed "a git that prints the trailer placeholder back"
has  "  naming the missing placeholder" "$OUT" "no trailer placeholder"
EMPTY="$D/empty"; mkdir -p "$EMPTY"
OUT=$(PATH="$EMPTY" "$(command -v bash)" "$PF" diff "$AS" 2>&1); RC=$?
not_computed "no git on PATH"

printf '\n== a shallow clone: refused before anything is read ==\n'
SH="$D/shallow"
git clone -q --depth 1 "file://$R" "$SH" 2>/dev/null
SX="$SH/ai-docs/plans/done/2026-01-01-x.spec.md"
run find "$SX"; not_computed "a freeze beyond the clone's depth"
has  "  saying the clone is shallow" "$OUT" "is a shallow clone"
has  "  naming the fetch of full history" "$OUT" "git fetch --unshallow"
hasnt "  and never that no freeze exists" "$OUT" "no commit reachable"
printf '# Design\n' > "$SH/ai-docs/plans/2026-03-03-z.design.md"
run find "$SH/ai-docs/plans/2026-03-03-z.design.md"; not_computed "a freeze inside the clone's depth"
has  "  as the shallow refusal" "$OUT" "is a shallow clone"
OUT=$(bash "$PF" show "$SX" 2>/dev/null); RC=$?
same "show in a shallow clone exits 2" "$RC" 2
same "  printing no document" "$OUT" ""
run find "$AS"
same "control: the full-history repository still answers" "$RC" 0
hasnt "  with no word of the refusal" "$OUT" "shallow"

printf '\n== the repository judged is the documents'"'"', never the script'"'"'s ==\n'
mkdir -p "$SH/plugin/scripts" "$D/copy/scripts"
cp "$PF" "$HERE/full-history.sh" "$SH/plugin/scripts/"
cp "$PF" "$HERE/full-history.sh" "$D/copy/scripts/"
OUT=$(bash "$SH/plugin/scripts/plan-freeze.sh" find "$AS" 2>&1); RC=$?
same "a copy sitting in a shallow clone answers for a full-history project" "$RC" 0
has  "  with its freeze" "$OUT" "verdict=found"
OUT=$(bash "$D/copy/scripts/plan-freeze.sh" find "$SX" 2>&1); RC=$?
not_computed "a copy with no history of its own, on a shallow project"
has  "  as the shallow refusal" "$OUT" "is a shallow clone"

printf '\n== a partial clone that cannot fetch what the freeze holds ==\n'
QS="$D/partial-src"
mkdir -p "$QS/ai-docs/plans"
git -C "$QS" init -q
git -C "$QS" config user.email t@t
git -C "$QS" config user.name t
git -C "$QS" config uploadpack.allowFilter true
printf '# Spec\n' > "$QS/ai-docs/plans/2026-05-05-v.spec.md"
printf '# Design\n\nItem one.\n' > "$QS/ai-docs/plans/2026-05-05-v.design.md"
git -C "$QS" add -A
git -C "$QS" commit -q -m base
git -C "$QS" commit -q --allow-empty -m freeze -m 'Plan-Freeze: 2026-05-05-v'
QF=$(git -C "$QS" rev-parse HEAD)
printf '# Design\n\nItem one, as shipped.\n' > "$QS/ai-docs/plans/2026-05-05-v.design.md"
git -C "$QS" commit -q -am 'correct the design'
QB="$D/partial-blob"; QT="$D/partial-tree"; QN="$D/not-partial"
git clone -q --filter=blob:none "file://$QS" "$QB" 2>/dev/null
git clone -q --filter=tree:0 "file://$QS" "$QT" 2>/dev/null
git clone -q "file://$QS" "$QN" 2>/dev/null
mv "$QS" "$D/partial-away"
QBG="$QB/ai-docs/plans/2026-05-05-v.design.md"
run diff "$QBG"; not_computed "a frozen text the partial clone lacks and cannot fetch"
has  "  naming the fetch that brings the freeze" "$OUT" "git fetch --refetch --no-filter origin ${QF}"
OUT=$(bash "$PF" show "$QBG" 2>&1 > "$D/shown"); RC=$?
same "show of it exits 2" "$RC" 2
has  "  naming the same fetch" "$OUT" "git fetch --refetch --no-filter origin ${QF}"
run diff "$QT/ai-docs/plans/2026-05-05-v.design.md"; not_computed "a frozen tree the partial clone lacks and cannot fetch"
hasnt "  never that the freeze holds no such document" "$OUT" "holds no"
has  "  naming the same fetch" "$OUT" "git fetch --refetch --no-filter origin ${QF}"
mv "$D/partial-away" "$QS"
git -C "$QB" fetch -q --refetch --no-filter origin "$QF" 2>/dev/null
mv "$QS" "$D/partial-away"
run diff "$QBG"
same "after the named fetch, a verdict from the clone's own objects" "$RC" 0
has  "  reading the correction as a change" "$OUT" "verdict=changed freeze=${QF} documents=1 changed=1"
MISSING=0123456789abcdef0123456789abcdef01234567
QP=$(printf '100644 blob %s\t2026-05-05-v.design.md\n' "$MISSING" | git -C "$QN" mktree --missing)
QA=$(printf '040000 tree %s\tplans\n' "$QP" | git -C "$QN" mktree)
QR=$(printf '040000 tree %s\tai-docs\n' "$QA" | git -C "$QN" mktree)
QM=$(git -C "$QN" -c user.email=t@t -c user.name=t commit-tree -p HEAD -m freeze -m 'Plan-Freeze: 2026-05-05-v' "$QR")
git -C "$QN" update-ref HEAD "$QM"
run diff "$QN/ai-docs/plans/2026-05-05-v.design.md"; not_computed "a clone that is not partial, missing the frozen text"
has  "  naming the text it could not read" "$OUT" "cannot read ai-docs/plans/2026-05-05-v.design.md at ${QM}"
hasnt "  and no fetch, which would not bring it" "$OUT" "git fetch"

printf '\n== usage ==\n'
run; same "no verb exits 2" "$RC" 2
run frob "$AS"; same "an unknown verb exits 2" "$RC" 2
run show; same "show with no document exits 2" "$RC" 2
run show "$AS" "$AG"; same "show with two documents exits 2" "$RC" 2

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
