#!/usr/bin/env bash
#
# Run this repository's whole pre-commit check list, one member at a time, and
# report a verdict per member.
#
# Run:  run-checks.sh [--root <dir>] [--list | --only <member>[,<member>...]]
#       Members are named as --list prints them.
# Exit: 0 every member passed
#       1 at least one member failed, is missing, or the list drifted -- an
#         exit 2 from a member that does not parse, or that ends on bash's or
#         grep's report of its own error, is a failure (see own_error)
#       2 no member failed, but one could not run (it exited 2), or this script
#         could not run (a required tool absent, a root that is not this repo, a
#         usage error) -- which is NOT a pass
#
# WHY THIS EXISTS. The list in AGENTS.md § Build & Test is ~28 members, and the
# no-masking rule forbids piping a gate, so running the list by hand costs ~28
# bare tool calls. At the late-session context where a review round actually
# happens, the re-read term alone is roughly $0.20 per call -- so a full
# validation ran by hand costs several dollars in nothing but re-reading,
# several times per task. A checked-in script is the one place the rule
# explicitly permits the chain ("any chain inside a hook or checked-in .sh"), so
# the cost collapses to one call without weakening anything.
#
# WHAT IT MUST NOT DO. Every characteristic failure of a runner is a FALSE
# GREEN, so three properties are load-bearing and each has a leg in
# test-run-checks.sh:
#
#   - NO SHORT-CIRCUIT, NO LAST-STATUS. Every member runs, every member's status
#     is kept. A `for` loop over gates exits with the LAST iteration's status,
#     which erases an earlier failure -- the hazard AGENTS.md check 4 records.
#   - THE MEMBER LIST IS DERIVED, NEVER DECLARED. Suites come from the tree
#     (`git ls-files`), so a suite added to the tree is covered the day it lands.
#     A hardcoded list is how a gate stops covering something while staying
#     green -- the same drift check-propagation-patterns.sh exists to catch between
#     the hook's path patterns and the propagation table.
#   - ABSENCE IS NEVER SUCCESS. A member whose file is gone is MISSING (red), a
#     tracked-file set of zero is red, an untracked `*.sh` is red because
#     `git ls-files` cannot see it, and a gate that exits 0 having processed
#     fewer files than are tracked is red: a gate that silently narrows its own
#     input set is the quietest false green there is.
#
# --only NARROWS, AND SAYS SO. It was refused while narrowing could be silent: an
# opt-out is the hazard above wearing a convenience's clothes. What replaced that
# concern is twofold. The narrowing is explicit and reported -- the selected names
# are printed, every selected member still gives one verdict, and the run states
# that the full list was not run -- and the loops run the full list once, unnarrowed,
# after review approves, which is the safety net a scoped run inside the loop leans
# on. An unknown name is a cannot-run, never an empty selection. There is still no
# --skip, and the suite list is still derived from the tree.
#
# NOT IN SCOPE: the three delivery gates (install smoke, release check, upgrade
# smoke). They answer "does this reach a consumer", run once before a PR rather
# than before every commit, and need the `claude` CLI.

set -uo pipefail

die() { printf '%s\n' "$2" >&2; exit "$1"; }

# Every external tool this script invokes, checked by name BEFORE the first one
# is used: `dirname` is on the list because the ROOT default below calls it, and
# a preflight that ran after its own dependency would be theatre. The list is
# not cosmetic — `mktemp` was once used by the inventory member and missing from
# here, so on a machine without it that member returned empty, which this script
# reads as agreement, and the runner exited 0 over a tree that really had
# drifted. test-run-checks.sh derives the tools the body invokes and requires
# each to appear here, but it reads a CLOSED vocabulary of tool names: that leg
# is a net for the tools it knows, never a proof about every possible command.
#
# `perl` is the one entry this script does not itself invoke, and it is here on
# purpose. Five MEMBERS of the list below build their mutant fixtures with it —
# the loop-index and loop-verdict verifications, and the bin-of, loop-grid and
# loop-metrics suites — so on a host without it those positive controls cannot
# run, and a could-not-run is not a pass. Demanding it here makes that failure
# loud and early instead of surfacing mid-suite, where a missing interpreter
# reads as a member defect. The containment leg in test-run-checks.sh compares
# in one direction only (every tool the body invokes must appear here), so an
# entry no call site in this file reaches does not redden it.
for t in bash git jq sed grep sort comm xargs wc tr dirname perl; do
  command -v "$t" >/dev/null 2>&1 || die 2 "cannot run: $t is not on PATH. A missing tool is not a pass."
done

ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
LIST_ONLY=0
IGNORED_ARG=''
ONLY=''

while [ $# -gt 0 ]; do
  case $1 in
    --root)
      [ $# -ge 2 ] || die 2 "usage: --root needs a directory"
      [ -d "$2" ] || die 2 "usage: --root: no such directory: $2"
      ROOT=$(cd -- "$2" && pwd); shift 2 ;;
    --list) LIST_ONLY=1; shift ;;
    --only)
      [ $# -ge 2 ] && [ -n "$2" ] || die 2 "usage: --only needs a comma-separated member list"
      ONLY="${ONLY}${ONLY:+,}$2"; shift 2 ;;
    --only=?*) ONLY="${ONLY}${ONLY:+,}${1#--only=}"; shift ;;
    -h|--help)
      sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die 2 "usage: run-checks.sh [--root <dir>] [--list | --only <member>[,<member>...]]" ;;
    *)
      # A skill may still append a module path to %TEST_CMD%. Refusing would read as
      # a broken project profile, and treating the path as a selection would be a
      # narrowing nobody asked for by name. So it is ignored and SAID to be ignored --
      # the selection is --only's alone.
      IGNORED_ARG="${IGNORED_ARG}${IGNORED_ARG:+ }$1"; shift ;;
  esac
done

[ "$LIST_ONLY" -eq 0 ] || [ -z "$ONLY" ] || die 2 "usage: --list describes the whole list; it does not take --only"

for f in AGENTS.md hooks/hooks.json .claude-plugin/plugin.json .claude-plugin/marketplace.json; do
  [ -f "$ROOT/$f" ] || die 2 "cannot run: $ROOT is not this repository ($f is absent)."
done
git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 \
  || die 2 "cannot run: $ROOT is not a git working tree, so the tracked-file set cannot be derived."

# One list, read by the run sequence, by --list, and by the stray-script check,
# so adding an entry adds a run rather than silencing a finding. Format:
# `name|kind:target`, in run order, where kind is `fn` (target is a shell
# function) or `sh` (target is a script run through script_member).
#
# The kind prefix closes the ACCIDENTAL version of a silencer: when every entry
# carried a bare script field and four of them were dispatched by name, those
# four fields were never run and yet the stray-script check still read them as
# exemptions, so a field could silence a finding while costing nothing. A
# function entry now has no script field to abuse, and `member_scripts` sees
# only `sh:` targets.
#
# It does NOT close the deliberate version, and nothing at runtime can: repoint
# a member at another script and its own gate stops running while the member
# name still claims otherwise. Measured, not assumed — a mutation leg in
# test-run-checks.sh shows that run exiting 0. What covers it is the pinned
# member table in that same suite: this list is asserted verbatim, so changing
# it on purpose means changing the assertion.
MEMBERS='manifests|fn:manifests_member
references|sh:scripts/check-references.sh
shell-syntax|fn:syntax_member
untracked-shell|fn:untracked_member
gate-inventory|fn:inventory_member
readme-update|sh:scripts/check-readme-update.sh
propagation-patterns|sh:scripts/check-propagation-patterns.sh
plan-invariants|sh:scripts/check-plan-invariants.sh
method-purity|sh:scripts/check-method-purity.sh
instruction-size|sh:scripts/check-instruction-size.sh
vocabulary|sh:scripts/check-vocabulary.sh'

member_names()   { printf '%s\n' "$MEMBERS" | sed 's/|.*//'; }
member_scripts() { printf '%s\n' "$MEMBERS" | sed -n 's/^[^|]*|sh:\(..*\)$/\1/p'; }

# An entry naming a kind nobody dispatches, or a function that does not exist,
# is a member that cannot run. It is reported as a finding rather than skipped.
members_findings() {
  local name spec kind target
  while IFS='|' read -r name spec; do
    [ -n "$name" ] || continue
    kind=${spec%%:*}; target=${spec#*:}
    case $kind in
      fn)
        # `declare -F`, not `command -v`: the latter resolves external commands
        # too, so `fn:true` passed the check and then ran `true` — the member
        # printed no verdict at all and the run exited 0 one member short.
        declare -F "$target" >/dev/null 2>&1 \
          || printf 'member %s names function %s, which is not a shell function here\n' "$name" "$target" ;;
      sh)
        [ -n "$target" ] || printf 'member %s names no script\n' "$name" ;;
      *)
        printf 'member %s has kind [%s], which the dispatch does not know\n' "$name" "$kind" ;;
    esac
  done <<MEMBERS_EOF
$MEMBERS
MEMBERS_EOF
}

# Delivery gates, and the plain-words check's measurement against the real model,
# run at a different moment and have a different rc contract, so they are exempt
# BY NAME: adding another is then a decision, not an omission that nothing reports.
EXEMPT_SUITES='scripts/test-install-smoke.sh scripts/test-upgrade-smoke.sh scripts/test-plain-words-model.sh'
# A delivery gate; the promotion gate a skill calls on its own; the fix-plan
# gate a skill calls per review round; and the three plan-document gates a skill
# or a plan's author calls with path arguments. The last four cannot instead be
# made documented members, and for two DIFFERENT reasons -- collapsing them into
# one would leave the later entries looking like copied exemptions rather than
# reasoned ones.
# documented_checks recognises only the `bash scripts/<name>.sh` spelling inside
# AGENTS.md's structural-checks span, and a skill-local path cannot take it.
# scripts/check-spec-criteria.sh, scripts/check-plan-convergence.sh and
# scripts/check-plan-links.sh COULD take that spelling and still must not: a
# member is invoked with no arguments, and all three require at least one --
# every verb of the first, and both document paths of the other two -- so a
# documented member would report `cannot run` on every run.
# Either way the two directions of the comparison could never agree, and each
# gate's own test-*.sh suite is its entire mechanical coverage.
# scripts/check-repl-pin.sh is exempt only until repl/release.pin names a build
# made from the REPL's sources here: before that it is red by design, and the
# change that writes such a pin makes it a member and takes it off this list.
# [exempt-checks]
EXEMPT_CHECKS='scripts/check-release.sh scripts/check-candidate.sh skills/task/scripts/check-fix-plan.sh scripts/check-spec-criteria.sh scripts/check-plan-convergence.sh scripts/check-plan-links.sh scripts/check-repl-pin.sh'

in_list() { case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

tracked_sh() { git -C "$ROOT" ls-files -z '*.sh' | tr '\0' '\n'; }

derived_suites() {
  local p
  tracked_sh | grep -E '(^|/)test-[A-Za-z0-9._-]*\.sh$' | sort -u | while IFS= read -r p; do
    in_list "$p" "$EXEMPT_SUITES" || printf '%s\n' "$p"
  done
}

# The suite list as AGENTS.md § Build & Test states it: the span from the line
# that introduces it to the next numbered item. Parsed rather than trusted --
# a list and the tree beside it are exactly what drifts, and nothing else in the
# gate set can see that. The range end excludes anything a later item names;
# today's items below 4 happen to spell their scripts as `bash scripts/…`, which
# this token pattern cannot match anyway, so the end is defensive rather than
# load-bearing.
documented_suites() {
  sed -n '/Then every test suite green:/,/^5\./p' "$ROOT/AGENTS.md" \
    | grep -o '`[A-Za-z0-9._/-]*test-[A-Za-z0-9._-]*\.sh`' \
    | tr -d '`' | sort -u
}

# The structural checks AGENTS.md names, as it names them: the span from the
# list's own heading to the delivery-gates heading, so the three delivery gates
# below that heading are excluded by construction. The runner itself appears in
# that span as the way to RUN the list, and is excluded — it is not one of its
# own members. This closes the hole that a structural check can be DOCUMENTED
# and never wired in: the inventory compares this against the member table in
# both directions.
documented_checks() {
  sed -n '/^\*\*Structural checks/,/^\*\*Delivery gates/p' "$ROOT/AGENTS.md" \
    | grep -o '`bash scripts/[A-Za-z0-9._-]*\.sh`' \
    | sed 's/`bash //; s/`$//' \
    | grep -v '^scripts/run-checks\.sh$' \
    | sort -u
}

stray_checks() {
  local p members
  members=$(member_scripts | tr '\n' ' ')
  tracked_sh | grep -E '(^|/)check-[A-Za-z0-9._-]*\.sh$' | sort -u | while IFS= read -r p; do
    in_list "$p" "$EXEMPT_CHECKS" && continue
    in_list "$p" "$members" && continue
    printf '%s\n' "$p"
  done
}

# Empty output means agreement, so every way of producing nothing has to be
# ruled out before the comparison rather than after it.
inventory_findings() {
  local doc der dchk mchk
  members_findings

  dchk=$(documented_checks)
  mchk=$(member_scripts | sort -u)
  if [ -z "$dchk" ]; then
    printf 'AGENTS.md names no structural check script between its list heading and the delivery-gates heading, and an empty parse must not read as agreement.\n'
  else
    comm -23 <(printf '%s\n' "$mchk") <(printf '%s\n' "$dchk") \
      | sed 's|^|a runner member that AGENTS.md does not name as a structural check: |'
    comm -13 <(printf '%s\n' "$mchk") <(printf '%s\n' "$dchk") \
      | sed 's|^|named as a structural check in AGENTS.md but not a runner member: |'
  fi

  der=$(derived_suites | sed '/^$/d')
  doc=$(documented_suites | sed '/^$/d')
  if [ -z "$doc" ]; then
    printf 'AGENTS.md carries no suite list: the span introduced by "Then every test suite green:" was not found, and an empty list must not read as agreement.\n'
    return 0
  fi
  if [ -z "$der" ]; then
    printf 'no test suite was derived from the tree, and an empty derivation must not read as agreement.\n'
    return 0
  fi
  comm -23 <(printf '%s\n' "$der") <(printf '%s\n' "$doc") \
    | sed 's|^|in the tree but not named in AGENTS.md: |'
  comm -13 <(printf '%s\n' "$der") <(printf '%s\n' "$doc") \
    | sed 's|^|named in AGENTS.md but not in the tree: |'
  stray_checks | sed 's|^|a tracked check script that is neither a member nor exempt: |'
}

PASSED=0; FAILED=0; FAILED_NAMES=''; CANNOT=0; CANNOT_NAMES=''
# Which names reported a verdict, in order. Read after the member loop: the
# totals cannot show a member that never ran if another ran twice in its place.
REPORTED=''

report_ok() {
  PASSED=$((PASSED+1))
  REPORTED="${REPORTED}${REPORTED:+ }$1"
  printf 'ok   %s%s\n' "$1" "${2:+ — $2}"
  return 0
}
report_fail() {
  FAILED=$((FAILED+1))
  FAILED_NAMES="${FAILED_NAMES}${FAILED_NAMES:+, }$1"
  REPORTED="${REPORTED}${REPORTED:+ }$1"
  printf 'FAIL %s%s\n' "$1" "${2:+ — $2}"
  if [ -n "${3:-}" ]; then printf '%s\n' "$3" | sed 's/^/     | /'; fi
  return 0
}
report_cannot() {
  CANNOT=$((CANNOT+1))
  CANNOT_NAMES="${CANNOT_NAMES}${CANNOT_NAMES:+, }$1"
  REPORTED="${REPORTED}${REPORTED:+ }$1"
  printf 'COULD NOT RUN %s%s\n' "$1" "${2:+ — $2}"
  if [ -n "${3:-}" ]; then printf '%s\n' "$3" | sed 's/^/     | /'; fi
  return 0
}
report_missing() {
  FAILED=$((FAILED+1))
  FAILED_NAMES="${FAILED_NAMES}${FAILED_NAMES:+, }$1"
  REPORTED="${REPORTED}${REPORTED:+ }$1"
  printf 'MISSING %s — %s\n' "$1" "$2"
  return 0
}

# Every member function is invoked BARE, never as `out=$(member)`: a command
# substitution is a subshell, so the counters the report helpers increment would
# be discarded there while the exit status still looked right.

manifests_member() {
  local out rc t0=$SECONDS
  out=$(cd "$ROOT" && jq -e . hooks/hooks.json .claude-plugin/plugin.json .claude-plugin/marketplace.json 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then report_ok manifests "$((SECONDS-t0))s"
  else report_fail manifests "rc $rc, $((SECONDS-t0))s" "$out"; fi
}

syntax_member() {
  local out errs rc parsed tracked t0=$SECONDS
  tracked=$(tracked_sh | sed '/^$/d' | wc -l | tr -d ' ')
  if [ "${tracked:-0}" -eq 0 ]; then
    report_fail shell-syntax "no tracked *.sh files — the gate narrowed its own input set to nothing"
    return 0
  fi
  # `-t` makes xargs echo each invocation, so the processed count comes from the
  # gate's OWN execution rather than from a second `git ls-files` that merely
  # shares its pathspec. Comparing it against the tracked count is what turns
  # "exit 0" into "exit 0 having actually parsed every file".
  out=$(cd "$ROOT" && git ls-files -z '*.sh' | xargs -0 -n1 -t bash -n 2>&1); rc=$?
  parsed=$(printf '%s\n' "$out" | grep -c '^bash -n ' | tr -d ' ')
  errs=$(printf '%s\n' "$out" | grep -v '^bash -n ')
  if [ "$rc" -ne 0 ]; then
    report_fail shell-syntax "rc $rc, $parsed of $tracked files parsed" "$errs"
  elif [ "$parsed" != "$tracked" ]; then
    report_fail shell-syntax "exit 0 but only $parsed of $tracked tracked files were parsed" "$errs"
  else
    report_ok shell-syntax "$parsed files parsed, $((SECONDS-t0))s"
  fi
}

untracked_member() {
  local out
  out=$(git -C "$ROOT" ls-files -o --exclude-standard '*.sh')
  if [ -z "$out" ]; then report_ok untracked-shell
  else report_fail untracked-shell "the syntax gate reads the INDEX, so these were never parsed; run git add -N on them" "$out"; fi
}

inventory_member() {
  local out
  out=$(inventory_findings)
  if [ -z "$out" ]; then report_ok gate-inventory
  else report_fail gate-inventory "the derived list and AGENTS.md disagree" "$out"; fi
}

# bash exits 2 on a parse error, and a member under `set -e` aborts with the 2
# that `[` or grep returns for an error of its own -- the status a member gives
# when it could not run. So a member that does not parse is a failure, and so is
# one whose output ENDS on bash's report of a `[` or `test` error on one of its
# own lines, or on grep's (`grep: …`, BSD grep's `usage: grep …`, GNU grep's
# `Try 'grep --help' …`), because that is how an abort ends. The ending is the
# last line not indented: BSD grep's usage continues on indented lines. The same
# reports mid-run are not an ending -- a leg reading a file a missing tool never
# wrote prints them -- and neither is a builtin's report before an `exit 2` the
# member chose (`<member>: line N: cd: …`).
own_error() { # <rel> <output>
  local line end=''
  bash -n "$ROOT/$1" 2>/dev/null || return 0
  while IFS= read -r line; do
    case $line in [[:space:]]*|'') ;; *) end=$line ;; esac
  done <<OUT_EOF
$2
OUT_EOF
  case $end in
    "$1: line "*": [: "*|"$1: line "*": test: "*|'grep: '*|'usage: grep'*|'Try '?"grep --help' "*) return 0 ;;
  esac
  return 1
}

script_member() {
  local name=$1 rel=$2 out rc t0=$SECONDS
  if [ ! -f "$ROOT/$rel" ]; then report_missing "$name" "$rel is absent, and absence is not a pass"; return 0; fi
  out=$(cd "$ROOT" && bash "$rel" 2>&1); rc=$?
  case $rc in
    0) report_ok "$name" "$((SECONDS-t0))s" ;;
    2) if own_error "$rel" "$out"; then
         report_fail "$name" "rc 2 from bash or grep reporting the member's own error, $((SECONDS-t0))s" "$out"
       else
         report_cannot "$name" "rc 2, $((SECONDS-t0))s" "$out"
       fi ;;
    *) report_fail "$name" "rc $rc, $((SECONDS-t0))s" "$out" ;;
  esac
}

SELECTED=''
if [ -n "$ONLY" ]; then
  known=" $(member_names | tr '\n' ' ')$(derived_suites | tr '\n' ' ')"
  for want in $(printf '%s' "$ONLY" | tr ',' ' '); do
    in_list "$want" "$known" \
      || die 2 "cannot run: --only names [$want], which is no member; name members as --list prints them."
    in_list "$want" "$SELECTED" || SELECTED="${SELECTED}${SELECTED:+ }$want"
  done
  [ -n "$SELECTED" ] || die 2 "usage: --only selected nothing"
fi
selected() { [ -z "$ONLY" ] || in_list "$1" "$SELECTED"; }

if [ "$LIST_ONLY" -eq 1 ]; then
  if [ -n "$IGNORED_ARG" ]; then
    printf 'note: [%s] ignored — a positional argument selects nothing, so --list describes all of it.\n' "$IGNORED_ARG" >&2
  fi
  member_names
  derived_suites
  # An untracked suite is reported here too, and that is not decoration: the
  # derivation reads the INDEX, so a suite that exists but was never staged is
  # absent from both sides of the comparison and the two sides AGREE. Without
  # this, --list returns 0 on precisely the task that adds a suite.
  findings=$(
    inventory_findings
    git -C "$ROOT" ls-files -o --exclude-standard '*.sh' \
      | sed 's|^|untracked, so invisible to the derivation (run git add -N): |'
  )
  if [ -n "$findings" ]; then
    printf '\nthe derived list and AGENTS.md disagree:\n%s\n' "$findings" >&2
    exit 1
  fi
  exit 0
fi

printf 'check list for %s\n' "$ROOT"
if [ -n "$IGNORED_ARG" ]; then
  printf 'note: [%s] ignored — a positional argument selects nothing; select with --only.\n' "$IGNORED_ARG"
fi
if [ -n "$ONLY" ]; then
  printf 'selected by --only: %s — the full list was NOT run.\n' "$SELECTED"
fi
printf '\n'

while IFS='|' read -r name spec; do
  [ -n "$name" ] || continue
  selected "$name" || continue
  printf '.. %s\n' "$name"
  kind=${spec%%:*}; target=${spec#*:}
  case $kind in
    fn)
      if declare -F "$target" >/dev/null 2>&1; then "$target"
      else report_fail "$name" "names function $target, which is not a shell function here"; fi ;;
    sh) script_member "$name" "$target" ;;
    *)  report_fail "$name" "has kind [$kind], which the dispatch does not know" ;;
  esac
done <<MEMBERS_EOF
$MEMBERS
MEMBERS_EOF

# Exactly one verdict per member, in the table's order. The case this exists
# for: a member repointed at ANOTHER member's function prints two verdicts under
# one name and none under the other, while both the ok and the failed totals
# stay exactly as they were — so neither count can show it, and the member whose
# gate silently stopped running is the one nobody hears from.
expected_verdicts=$(member_names | while IFS= read -r n; do selected "$n" && printf '%s ' "$n"; done | sed 's/ *$//')
if [ "$REPORTED" != "$expected_verdicts" ]; then
  report_fail member-verdicts "one verdict per member expected, in order" \
    "expected: $expected_verdicts
got:      $REPORTED"
fi

# Suites run in sorted order with a progress line each, because one of them
# takes about four minutes and silence there reads as a hang.
while IFS= read -r suite; do
  [ -n "$suite" ] || continue
  selected "$suite" || continue
  printf '.. %s\n' "$suite"
  script_member "$suite" "$suite"
done <<SUITES_EOF
$(derived_suites)
SUITES_EOF

# The counts are part of the verdict, not decoration: "0 failed" over a member
# set that quietly shrank is the false green this whole script is built against.
suite_count=$(derived_suites | sed '/^$/d' | wc -l | tr -d ' ')
printf '\n%s ok, %s failed, %s could not run — %s suites derived from the tree%s\n' \
  "$PASSED" "$FAILED" "$CANNOT" "$suite_count" \
  "${ONLY:+; --only selected $(printf '%s\n' $SELECTED | wc -l | tr -d ' ') names, so the full list was NOT run}"
[ "$FAILED" -eq 0 ] || printf 'failed: %s\n' "$FAILED_NAMES"
[ "$CANNOT" -eq 0 ] || printf 'could not run: %s\n' "$CANNOT_NAMES"
[ "$FAILED" -eq 0 ] || exit 1
[ "$CANNOT" -eq 0 ] || exit 2
exit 0
