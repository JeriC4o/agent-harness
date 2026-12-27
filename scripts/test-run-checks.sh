#!/usr/bin/env bash
#
# Tests for run-checks.sh -- the single entry point for this repository's
# pre-commit check list.
#
# Run: bash scripts/test-run-checks.sh
#
# WHY THESE LEGS. The runner's whole job is to run every member of the check
# list and report a verdict per member, so each of its characteristic failures
# is a FALSE GREEN:
#
#   - a member fails and the runner still exits 0 -- the `for` loop that exits
#     with the LAST iteration's status, the exact hazard AGENTS.md check 4
#     records against three other spellings of the same gate;
#   - a member never ran, because its file is missing or because it is present
#     but untracked, and absence was read as success;
#   - the member LIST narrowed silently: a suite was added to the tree while the
#     runner derived from something stale, so the gate stopped covering it
#     without ever going red.
#
# So no leg here asserts "rc 0 on a clean tree" and stops. Each plants a defect
# whose correct answer is known independently and asserts BOTH the exit status
# AND which member is named: an rc-only assertion is satisfied by a runner that
# reddens on every member for an unrelated reason.
#
# THE FAKE TREE. Legs run against throwaway git repositories with stub members,
# never against this repository. Two hard constraints, not a preference: the
# real list takes ~290 s (one suite is ~240 s of it), and THIS FILE is itself a
# member of the real list, so executing the real list from inside it recurses.
# Only --list, which derives and checks but executes nothing, is ever pointed at
# the real root. The suites section runs this repository's suites that detect
# their own could-not-run, each by itself and never the list, so nothing recurses.

set -uo pipefail
HERE=$(cd -- "$(dirname -- "$0")" && pwd)
RUNNER="${HERE}/run-checks.sh"
ROOT=$(cd -- "${HERE}/.." && pwd)

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- expected [$3] in output" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1 -- did not expect [$3] in output" ;; *) ok "$1" ;; esac; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT INT TERM

run() { OUT=$(bash "$RUNNER" --root "$1" 2>&1); RC=$?; }

# Paths are staged explicitly because `git ls-files` reads the INDEX: staging is
# what makes a file visible to the runner at all, and no commit is needed, which
# also keeps every leg independent of git identity config.
make_tree() {
  local d=$1
  rm -rf "$d"; mkdir -p "$d/scripts" "$d/hooks/lib" "$d/.claude-plugin"
  printf '{}\n' > "$d/hooks/hooks.json"
  printf '{"name":"harness","version":"0.0.1"}\n' > "$d/.claude-plugin/plugin.json"
  printf '{"name":"agent-harness"}\n' > "$d/.claude-plugin/marketplace.json"
  local s
  for s in check-references check-readme-update check-propagation-patterns check-plan-invariants check-method-purity check-instruction-size check-vocabulary check-repl-pin check-release; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/$s.sh"
  done
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/test-alpha.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/hooks/lib/test-beta.sh"
  cat > "$d/AGENTS.md" <<'AGENTS_EOF'
## Build & Test

**Structural checks that stand in for a test suite** — run all of them:

1. `jq -e .` on every manifest.
2. `bash scripts/check-references.sh` — links resolve.
4. `bash -n` on every `*.sh`.
   Then every test suite green:
   `scripts/test-alpha.sh`, `hooks/lib/test-beta.sh`.
5. `bash scripts/check-readme-update.sh` — the README gate.
5a. `bash scripts/check-propagation-patterns.sh` — the path-pattern gate.
5b. `bash scripts/check-plan-invariants.sh` — the plan-invariants gate.
5c. `bash scripts/check-method-purity.sh` — the method-purity gate.
5d. `bash scripts/check-instruction-size.sh` — the instruction-size gate.
5e. `bash scripts/check-vocabulary.sh` — the vocabulary gate.
5f. `bash scripts/check-repl-pin.sh` — the REPL pin gate.

**Delivery gates** — below this heading, so the span must not reach them:
`bash scripts/check-release.sh`.
AGENTS_EOF
  git -C "$d" init -q
  git -C "$d" add AGENTS.md scripts hooks .claude-plugin
}

FAKE="$T/fake"

printf '\n== a clean tree: every member runs, and says so ==\n'
make_tree "$FAKE"
run "$FAKE"
check "clean tree -> rc 0" "$RC" "0"
has "  the manifests member reported"   "$OUT" "ok   manifests"
has "  the references member reported"  "$OUT" "ok   references"
has "  the shell-syntax member reported" "$OUT" "ok   shell-syntax"
has "  the readme member reported"      "$OUT" "ok   readme-update"
has "  the propagation member reported" "$OUT" "ok   propagation-patterns"
has "  the plan-invariants member reported" "$OUT" "ok   plan-invariants"
has "  the method-purity member reported" "$OUT" "ok   method-purity"
has "  the instruction-size member reported" "$OUT" "ok   instruction-size"
has "  the vocabulary member reported" "$OUT" "ok   vocabulary"
has "  the repl-pin member reported" "$OUT" "ok   repl-pin"
has "  the inventory member reported"   "$OUT" "ok   gate-inventory"
has "  the first derived suite ran"     "$OUT" "ok   hooks/lib/test-beta.sh"
has "  the second derived suite ran"    "$OUT" "ok   scripts/test-alpha.sh"
# The count is the anti-narrowing assertion AGENTS.md check 4 demands: nine
# structural stubs plus two stub suites are tracked, and a runner that processed
# fewer has silently reduced its own input set while exiting 0.
has "  and shell-syntax carries its file COUNT" "$OUT" "11 files"

printf '\n== a failing suite: red, named, and the rest still run ==\n'
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/scripts/test-alpha.sh"
run "$FAKE"
check "a suite exiting 1 -> rc 1" "$RC" "1"
has "  the failing suite is named"  "$OUT" "FAIL scripts/test-alpha.sh"
# The loop-status hazard, asserted positively: a runner that stopped at the
# first failure, or that kept only the last member's status, cannot show this.
has "  a LATER member still ran"    "$OUT" "ok   hooks/lib/test-beta.sh"
has "  and the summary counts it"   "$OUT" "1 failed"

printf '\n== a suite failing LAST does not get its status overwritten ==\n'
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/hooks/lib/test-beta.sh"
run "$FAKE"
check "the last-but-one member failing -> rc 1" "$RC" "1"
has "  it is named"                 "$OUT" "FAIL hooks/lib/test-beta.sh"
has "  and an earlier member passed" "$OUT" "ok   scripts/test-alpha.sh"

printf '\n== a tracked shell file that does not parse ==\n'
# This is the leg that proves the runner uses a form which PROPAGATES the
# failure. Three natural spellings of this gate report success here.
#
# The fixture is an unterminated `if`, and that spelling is load-bearing: the
# first draft of this leg planted `if [ 1 = 1 ; then echo no; fi`, which `bash
# -n` accepts (rc 0) because an unclosed `[` is a RUNTIME failure of the `[`
# command, not a parse error. The leg passed against a runner that could not
# have caught anything. So the plant is verified below rather than assumed: a
# defect nobody confirmed is a green that measures nothing.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nif true; then\n  echo unterminated\n' > "$FAKE/scripts/broken.sh"
if bash -n "$FAKE/scripts/broken.sh" 2>/dev/null; then
  bad "the planted defect does not actually fail bash -n"
else
  ok "the planted defect fails bash -n on its own"
fi
git -C "$FAKE" add scripts/broken.sh
run "$FAKE"
check "a syntax error -> rc 1" "$RC" "1"
has "  the shell-syntax member is red" "$OUT" "FAIL shell-syntax"

printf '\n== a shell file present but UNTRACKED ==\n'
# `git ls-files` lists tracked files only, so an unstaged script is invisible to
# the syntax gate. Staying quiet about it is how the gate narrows itself on
# exactly the task that adds scripts.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/test-gamma.sh"
run "$FAKE"
check "an untracked suite -> rc 1" "$RC" "1"
has "  the untracked member is red" "$OUT" "FAIL untracked-shell"
has "  and the file is named"       "$OUT" "scripts/test-gamma.sh"

printf '\n== a member whose file is missing ==\n'
make_tree "$FAKE"
rm -f "$FAKE/scripts/check-readme-update.sh"
git -C "$FAKE" rm -q --cached scripts/check-readme-update.sh
run "$FAKE"
check "a missing member -> rc 1, never 0" "$RC" "1"
has "  it is reported missing, not passed" "$OUT" "MISSING readme-update"

printf '\n== a structural member that fails ==\n'
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/scripts/check-references.sh"
run "$FAKE"
check "the references gate failing -> rc 1" "$RC" "1"
has "  it is named"                  "$OUT" "FAIL references"
has "  and later members still ran"  "$OUT" "ok   propagation-patterns"

printf '\n== a member that could not run is counted apart from failures ==\n'
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 2\n' > "$FAKE/scripts/test-alpha.sh"
run "$FAKE"
check "a suite exiting 2, nothing failing -> rc 2" "$RC" "2"
has   "  it is named as could not run" "$OUT" "COULD NOT RUN scripts/test-alpha.sh"
hasnt "  and not as a failure" "$OUT" "FAIL scripts/test-alpha.sh"
has   "  the summary counts it apart" "$OUT" "0 failed, 1 could not run"
has   "  and later members still ran" "$OUT" "ok   hooks/lib/test-beta.sh"
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 2\n' > "$FAKE/scripts/check-references.sh"
run "$FAKE"
check "a structural member exiting 2 -> rc 2" "$RC" "2"
has   "  it is named as could not run" "$OUT" "COULD NOT RUN references"
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 2\n' > "$FAKE/scripts/test-alpha.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/hooks/lib/test-beta.sh"
run "$FAKE"
check "one member failing and one that could not run -> rc 1, findings first" "$RC" "1"
has   "  the summary counts both" "$OUT" "1 failed, 1 could not run"
has   "  the failure is named" "$OUT" "FAIL hooks/lib/test-beta.sh"
has   "  and so is the one that could not run" "$OUT" "COULD NOT RUN scripts/test-alpha.sh"
make_tree "$FAKE"
run "$FAKE"
has   "a clean run prints the count too" "$OUT" "0 failed, 0 could not run"

printf '\n== an exit 2 that bash or grep chose is a failure, not a could-not-run ==\n'
# bash exits 2 on a parse error, and a `set -e` member aborts with the 2 that `[`
# or grep returns for its own error, so the status alone cannot tell a broken
# member from one that could not run. Each plant is run by itself first, so the
# leg is known to measure a 2 and the report beside it. --only keeps
# shell-syntax, which reddens a parse error by itself, out of the run.
broken_member() { # <title> <body>
  make_tree "$FAKE"
  printf '#!/usr/bin/env bash\n%b' "$2" > "$FAKE/scripts/test-alpha.sh"
  bash "$FAKE/scripts/test-alpha.sh" >/dev/null 2>&1
  check "$1: the plant exits 2 by itself" "$?" "2"
  OUT=$(bash "$RUNNER" --root "$FAKE" --only scripts/test-alpha.sh 2>&1); RC=$?
  check "$1 -> rc 1" "$RC" "1"
  has   "  it is named as failed" "$OUT" "FAIL scripts/test-alpha.sh"
  hasnt "  and not as could not run" "$OUT" "COULD NOT RUN"
}
broken_member "a member that does not parse" 'if true; then\n  echo unterminated\n'
# bash ends this report on the offending text, not on "syntax error".
broken_member "a member with an unexpected token" 'echo before\nfi\n'
broken_member "a set -e member aborting on a [ misuse" 'set -e\nx=abc\n[ "$x" -eq 0 ]\necho unreached\n'
# The same misuse spelt `test` ends on bash's `test:` report, not its `[:` one.
broken_member "a set -e member aborting on a test misuse" 'set -e\nx=abc\ntest "$x" -eq 0\necho unreached\n'
broken_member "a set -e member aborting on a grep usage error" 'set -e\ngrep --no-such-flag x /dev/null\necho unreached\n'
# The grep on PATH is one of them at most, so a function of that name prints each
# one's words. BSD grep ends its usage report on an unindented `usage: grep` line
# followed by tab-indented ones; GNU grep on an unindented `Try 'grep --help'` line.
broken_member "a set -e member aborting on BSD grep's usage error" "set -e\ngrep() {\n  cat >&2 <<'USAGE'\ngrep: unrecognized option \`--no-such-flag'\nusage: grep [-abcdDEFGHhIiJLlMmnOopqRSsUVvwXxZz] [-A num] [-B num] [-C[num]]\n\t[-e pattern] [-f file] [--binary-files=value] [--color=when]\n\t[--context[=num]] [--directories=action] [--label] [--line-buffered]\n\t[--null] [pattern] [file ...]\nUSAGE\n  return 2\n}\ngrep --no-such-flag x /dev/null\necho unreached\n"
broken_member "a set -e member aborting on GNU grep's usage error" "set -e\ngrep() {\n  echo \"grep: unrecognized option '--no-such-flag'\" >&2\n  echo 'Usage: grep [OPTION]... PATTERNS [FILE]...' >&2\n  echo \"Try 'grep --help' for more information.\" >&2\n  return 2\n}\ngrep --no-such-flag x /dev/null\necho unreached\n"
# A file grep cannot read ends the abort on its plain `grep: …` report alone, with
# no usage lines after it.
broken_member "a set -e member aborting on grep's report of a missing file" "set -e\ngrep() {\n  echo 'grep: no-such-file: No such file or directory' >&2\n  return 2\n}\ngrep x no-such-file\necho unreached\n"
# The other side: the member chose its 2 after the reports. bash's report of a
# builtin failing on the member's own line, and `[` and grep reports mid-run --
# the shape a leg reading a file a missing tool never wrote prints -- followed by
# the member's own statement, all stay could not run.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\ncd "%s" || exit 2\n' "$T/no-such-dir" > "$FAKE/scripts/test-alpha.sh"
OUT=$(bash "$RUNNER" --root "$FAKE" --only scripts/test-alpha.sh 2>&1); RC=$?
check "a member exiting 2 after a failed cd -> rc 2" "$RC" "2"
has   "  bash reported the cd on the member's line" "$OUT" "scripts/test-alpha.sh: line 2: cd: "
has   "  and it is named as could not run" "$OUT" "COULD NOT RUN scripts/test-alpha.sh"
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nx=\n[ "$x" -eq 0 ]\ngrep x "%s"\necho "cannot run: jq is not on PATH"\nexit 2\n' "$T/no-such-file" \
  > "$FAKE/scripts/test-alpha.sh"
OUT=$(bash "$RUNNER" --root "$FAKE" --only scripts/test-alpha.sh 2>&1); RC=$?
check "a member stating it could not run after [ and grep reports mid-run -> rc 2" "$RC" "2"
has   "  bash reported the [ on the member's line" "$OUT" "scripts/test-alpha.sh: line 3: [: "
has   "  grep reported the missing file" "$OUT" "grep: "
has   "  and it is named as could not run" "$OUT" "COULD NOT RUN scripts/test-alpha.sh"

printf '\n== drift between the tree and the documented list ==\n'
# The inventory member is the one check here that no link check, syntax check or
# suite can see: a list and the tree beside it disagreeing.
make_tree "$FAKE"
sed 's|, `hooks/lib/test-beta.sh`||' "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
run "$FAKE"
check "a suite in the tree the rules do not name -> rc 1" "$RC" "1"
has "  the inventory member is red" "$OUT" "FAIL gate-inventory"
has "  and the unnamed suite is named" "$OUT" "hooks/lib/test-beta.sh"

make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/test-alpha.sh"
rm -f "$FAKE/hooks/lib/test-beta.sh"
git -C "$FAKE" rm -q --cached hooks/lib/test-beta.sh
run "$FAKE"
check "a suite the rules name but the tree lacks -> rc 1" "$RC" "1"
has "  the inventory member is red" "$OUT" "FAIL gate-inventory"
has "  and the phantom suite is named" "$OUT" "hooks/lib/test-beta.sh"

make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/check-newthing.sh"
git -C "$FAKE" add scripts/check-newthing.sh
run "$FAKE"
check "a new check-*.sh that is neither member nor exempt -> rc 1" "$RC" "1"
has "  the inventory member is red" "$OUT" "FAIL gate-inventory"
has "  and it is named"             "$OUT" "scripts/check-newthing.sh"

make_tree "$FAKE"
grep -v 'Then every test suite green:' "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
run "$FAKE"
check "the documented list gone entirely -> rc 1" "$RC" "1"
has "  not treated as an empty-and-therefore-matching list" "$OUT" "FAIL gate-inventory"

printf '\n== the delivery gate stays exempt, asserted positively ==\n'
# This leg is reachable rather than vacuous -- un-exempting check-release.sh
# turns it red -- but note WHICH direction it covers: it fires because the
# inventory's finding text names the file, so it catches the exemption list
# NARROWING. A list that widens to swallow a real member is behaviourally
# inert here and no leg can see it; that is a known gap, not a covered one.
make_tree "$FAKE"
run "$FAKE"
check "an unmutated tree is clean" "$RC" "0"
hasnt "  and the delivery gate was not run as a member" "$OUT" "check-release"

printf '\n== cannot run is not a pass ==\n'
# A thin PATH, built from a named tool list, is the only way to make a tool
# genuinely absent. The control leg below is what makes the jq leg mean
# anything: without it, rc 2 could be the thin PATH breaking something else.
BIN="$T/thin-bin"; mkdir -p "$BIN"
for b in bash git sed grep sort uniq comm mktemp rm cat dirname xargs tr wc env awk head perl; do
  p=$(command -v "$b") && case "$p" in /*) ln -s "$p" "$BIN/$b" ;; esac
done
make_tree "$FAKE"
jq_path=$(command -v jq) && ln -s "$jq_path" "$BIN/jq"
ctl=$(env -i PATH="$BIN" HOME="$HOME" bash "$RUNNER" --root "$FAKE" 2>&1); ctl_rc=$?
check "control: the thin PATH itself reaches a verdict" "$ctl_rc" "0"
rm -f "$BIN/jq"
nojq=$(env -i PATH="$BIN" HOME="$HOME" bash "$RUNNER" --root "$FAKE" 2>&1); nojq_rc=$?
check "jq absent -> 2, not a pass" "$nojq_rc" "2"
has "  and it names what is missing" "$nojq" "jq"

# The inventory member's own machinery, which is the part that went wrong once:
# `mktemp` was used there and absent from the runner's required-tool list, so on
# a machine without it the member returned empty -- and empty is how the runner
# spells agreement. It reported ok and the whole run exited 0 over a tree that
# had really drifted. The comparison no longer needs mktemp, and this leg pins
# the general property: a tool the inventory depends on, taken away, must reach
# rc 2 rather than a green verdict.
ln -s "$jq_path" "$BIN/jq"
rm -f "$BIN/comm"
nocomm=$(env -i PATH="$BIN" HOME="$HOME" bash "$RUNNER" --root "$FAKE" 2>&1); nocomm_rc=$?
check "comm absent -> 2, not a green inventory" "$nocomm_rc" "2"
has "  and it names what is missing" "$nocomm" "comm"
hasnt "  and no member reported a verdict" "$nocomm" "ok   gate-inventory"

# `perl` is the one required tool the runner does not itself invoke: five
# MEMBERS build their mutant fixtures with it, so on a host without it those
# positive controls cannot run and a could-not-run is not a pass. Without this
# leg that entry is a comment rather than a declaration -- and the containment
# leg below cannot cover it by construction, since it derives from call sites in
# the runner and perl has none there.
comm_path=$(command -v comm) && ln -s "$comm_path" "$BIN/comm"
rm -f "$BIN/perl"
noperl=$(env -i PATH="$BIN" HOME="$HOME" bash "$RUNNER" --root "$FAKE" 2>&1); noperl_rc=$?
check "perl absent -> 2, not a pass" "$noperl_rc" "2"
has "  and it names what is missing" "$noperl" "perl"

printf '\n== the required-tool list covers every tool the body invokes ==\n'
# The mktemp defect was a LIST drifting from the code beside it, so the check is
# the same shape as gate-inventory itself: derive what the body uses, compare it
# against what the preflight demands. Comment lines are stripped first -- a tool
# named in prose is not an invocation.
body=$(grep -v '^[[:space:]]*#' "$RUNNER")
required=$(printf '%s\n' "$body" | sed -n 's/^for t in \(.*\); do$/\1/p')
# The declaration line is REMOVED from the text the invocations are derived
# from. Leaving it in put every required tool into `used` by construction, so
# the containment check could not fail on a required tool and the positive
# control below could not tell "found real invocations" from "found the
# declaration". With it stripped, the derivation sees only genuine call sites --
# which is how `dirname`, invoked by the ROOT default and absent from both the
# list and this vocabulary, stayed hidden through a whole review round.
invocations=$(printf '%s\n' "$body" | grep -v '^for t in ')
if [ -z "$required" ]; then
  bad "the required-tool list could not be located, so this leg measures nothing"
else
  ok "the required-tool list is where this leg expects it"
  used=$(printf '%s\n' "$invocations" \
    | grep -owE 'mktemp|comm|sort|sed|grep|tr|wc|xargs|jq|git|uniq|awk|head|tail|cut|date|find|rm|cp|mv|cmp|tee|realpath|dirname|basename|bash|env|chmod|diff' \
    | sort -u)
  unlisted=''
  for tool in $used; do
    listed=0
    for r in $required; do [ "$r" = "$tool" ] && listed=1; done
    [ "$listed" -eq 1 ] || unlisted="${unlisted}${unlisted:+ }$tool"
  done
  check "every invoked tool is demanded up front" "$unlisted" ""
  # Without this, an empty `used` would satisfy the line above while measuring
  # nothing -- the same vacuous-green shape this file exists to refuse. It is a
  # real control only because the declaration line was stripped above: `dirname`
  # is reachable ONLY from a call site, so requiring it here proves the
  # derivation read call sites rather than the list it is compared against.
  case "$used" in *dirname*) ok "  and the derivation read call sites, not the list" ;;
                  *) bad "  the tool derivation did not reach the ROOT default's dirname" ;; esac
fi

# The legs below run a MUTATED COPY of the runner, because expressing these
# defects needs a source edit -- which is also why their severity is lower than
# an environment-triggered one. Note which line each mutation targets: the
# FIRST member sits on the `MEMBERS='` line, so a pattern anchored at `^manifests`
# matches nothing. Two earlier attempts died there, mine and the reviewer's, and
# the apply-proof below is what turned both into a red leg instead of a green one.
MUT="$T/mutant.sh"

# Apply-proof, and the reason it is this strict: the first version of these legs
# used `|` as sed's delimiter inside a pattern that contains `|`, so sed errored
# and wrote a truncated file -- and a guard that only asked "does the output
# differ from the original?" called that a successfully applied mutation. The
# proof has to be of the INTENDED change: the new text present in the mutant,
# absent from the original, and the mutant still parsing.
mutate_runner() {
  local why changed
  why=$(sed "s#^$2\$#$3#" "$RUNNER" 2>&1 >"$1")
  [ -z "$why" ] || { printf '       sed said: %s\n' "$why"; return 1; }
  grep -qF "$3" "$1" || return 1
  grep -qF "$3" "$RUNNER" && return 1
  bash -n "$1" || return 1
  # A one-line substitution changes exactly one line, which diff reports as one
  # removal plus one addition. Without this clause a mutant that lands the new
  # text and then loses its tail at a statement boundary satisfies every other
  # clause -- `bash -n` is happy with a truncated-but-valid script.
  changed=$(diff "$RUNNER" "$1" | grep -c '^[<>]')
  [ "$changed" = "2" ] || { printf '       %s lines changed, expected 2\n' "$changed"; return 1; }
  return 0
}

printf '\n== the dispatch refuses an entry it cannot run ==\n'
if mutate_runner "$MUT" 'gate-inventory|fn:inventory_member' 'gate-inventory|fn:no_such_function'; then
  ok "the missing-function mutation applied and the mutant parses"
  make_tree "$FAKE"
  OUT=$(bash "$MUT" --root "$FAKE" 2>&1); RC=$?
  check "a member naming a function that does not exist -> rc 1" "$RC" "1"
  has "  and the member is named, not skipped" "$OUT" "no_such_function"
else
  bad "the missing-function mutation did not apply, so its leg would measure nothing"
fi

# The predicate matters here, not just the branch: `command -v` resolves external
# commands, so `fn:true` passed the earlier check, ran `true`, printed no
# verdict line at all, and the run exited 0 one member short of its own list.
# `declare -F` is the discriminating one -- verified under bash 3.2 directly:
# `true` and `ls` answer yes to `command -v` and no to `declare -F`.
if mutate_runner "$MUT" 'untracked-shell|fn:untracked_member' 'untracked-shell|fn:true'; then
  ok "the external-command mutation applied and the mutant parses"
  make_tree "$FAKE"
  OUT=$(bash "$MUT" --root "$FAKE" 2>&1); RC=$?
  check "a member naming an external command, not a function -> rc 1" "$RC" "1"
  has "  and it is named rather than silently skipped" "$OUT" "untracked-shell"
else
  bad "the external-command mutation did not apply, so its leg would measure nothing"
fi

if mutate_runner "$MUT" 'shell-syntax|fn:syntax_member' 'shell-syntax|xx:syntax_member'; then
  ok "the unknown-kind mutation applied and the mutant parses"
  make_tree "$FAKE"
  OUT=$(bash "$MUT" --root "$FAKE" 2>&1); RC=$?
  check "a member with a kind the dispatch does not know -> rc 1" "$RC" "1"
  has "  and the kind is named" "$OUT" "xx"
else
  bad "the unknown-kind mutation did not apply, so its leg would measure nothing"
fi

printf '\n== one verdict per member, which the totals cannot show ==\n'
# Repointing a member at ANOTHER member's function: two verdicts under one name,
# none under the other, and both totals unchanged. The counts are blind to it by
# construction, so the check is on the names that reported.
if mutate_runner "$MUT" 'untracked-shell|fn:untracked_member' 'untracked-shell|fn:manifests_member'; then
  ok "the cross-wiring mutation applied and the mutant parses"
  make_tree "$FAKE"
  OUT=$(bash "$MUT" --root "$FAKE" 2>&1); RC=$?
  check "a member wired to another member's function -> rc 1" "$RC" "1"
  has "  the verdict roll-call is what catches it" "$OUT" "FAIL member-verdicts"
  has "  and the silent member is named in the expectation" "$OUT" "untracked-shell"
else
  bad "the cross-wiring mutation did not apply, so its leg would measure nothing"
fi

printf '\n== a structural check can be documented and never wired in ==\n'
# The reverse direction of the suite-list check: AGENTS.md naming a gate the
# runner does not run. Nothing else in the gate set can see that — the script
# exists, parses, and is simply never invoked.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/check-newgate.sh"
git -C "$FAKE" add scripts/check-newgate.sh
sed 's|^5a\. `bash scripts/check-propagation-patterns.sh` — the path-pattern gate.|&\n5b. `bash scripts/check-newgate.sh` — a gate nobody runs.|' \
  "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
if grep -q 'check-newgate' "$FAKE/AGENTS.md"; then
  ok "the fixture now documents a gate that is not a member"
else
  bad "the fixture edit did not land, so the leg below measures nothing"
fi
run "$FAKE"
check "a documented structural check that is not a member -> rc 1" "$RC" "1"
has "  and it is named as documented-but-not-wired" "$OUT" "not a runner member: scripts/check-newgate.sh"

make_tree "$FAKE"
grep -v 'check-readme-update.sh` — the README gate' "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
run "$FAKE"
check "a member AGENTS.md stops naming -> rc 1" "$RC" "1"
has "  and the member is named" "$OUT" "does not name as a structural check: scripts/check-readme-update.sh"

make_tree "$FAKE"
grep -v '^\*\*Structural checks' "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
run "$FAKE"
check "the structural heading gone -> rc 1, not an empty-and-matching parse" "$RC" "1"
has "  and the empty parse is named as such" "$OUT" "names no structural check script"

printf '\n== the member table is pinned, because repointing cannot be caught at runtime ==\n'
# What the runtime checks now cover, and what is left. Repointing a member at an
# UNDOCUMENTED script reddens on the documented-checks comparison -- and NOT on
# the stray-script finding, which that same repointing SILENCES: `stray_checks`
# exempts any path that has become a member script, which was the whole content
# of the round-2 finding. The two findings swap, they do not stack, so neither is
# a backstop for the other. Repointing at another member's FUNCTION reddens on
# the verdict roll-call instead. Both cases were silent before those two checks
# existed.
#
# This is the case none of them can see: a member repointed at another script
# that AGENTS.md DOES name as a structural check. Every list still agrees, every
# member name still reports exactly once, and the repointed member's own gate
# simply never runs. The member's NAME is the only thing that says what it was
# supposed to check, so the table itself is pinned below.
# A paired control on ONE tree: it carries an unstaged script, which only the
# untracked member can see. Unmutated, that member reddens. Repointed at a
# documented check, the same tree passes -- so the gate stopped running and
# every list still agrees.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/unstaged-helper.sh"
run "$FAKE"
check "control: the untracked member catches an unstaged script" "$RC" "1"
has "  and it is the untracked member that reddens" "$OUT" "FAIL untracked-shell"
if mutate_runner "$MUT" 'untracked-shell|fn:untracked_member' 'untracked-shell|sh:scripts/check-references.sh'; then
  ok "the documented-target repointing applied and the mutant parses"
  OUT=$(bash "$MUT" --root "$FAKE" 2>&1); RC=$?
  check "the same tree now PASSES — the gate silently stopped running" "$RC" "0"
  has "  and the member name still reports, so only the pin can see it" "$OUT" "ok   untracked-shell"
else
  bad "the documented-target mutation did not apply, so the claim above is unmeasured"
fi

table=$(sed -n "/^MEMBERS='/,/'\$/p" "$RUNNER" | sed "s/^MEMBERS='//; s/'\$//")
expected='manifests|fn:manifests_member
references|sh:scripts/check-references.sh
shell-syntax|fn:syntax_member
untracked-shell|fn:untracked_member
gate-inventory|fn:inventory_member
readme-update|sh:scripts/check-readme-update.sh
propagation-patterns|sh:scripts/check-propagation-patterns.sh
plan-invariants|sh:scripts/check-plan-invariants.sh
method-purity|sh:scripts/check-method-purity.sh
instruction-size|sh:scripts/check-instruction-size.sh
vocabulary|sh:scripts/check-vocabulary.sh
repl-pin|sh:scripts/check-repl-pin.sh'
check "the member table is exactly the pinned twelve, in order" "$table" "$expected"

printf '\n== a module path is accepted, ignored, and SAID to be ignored ==\n'
# AGENTS.md resolves %TEST_CMD% to this runner, and skills invoke that as
# `%TEST_CMD% <module-path>`. Refusing would read as a broken project profile;
# narrowing to the path would be the opt-out this gate refuses to have. The
# third option is the one asserted here, and the "said so" half is the point:
# accepting-and-ignoring in silence is indistinguishable from narrowing.
make_tree "$FAKE"
OUT=$(bash "$RUNNER" --root "$FAKE" skills/ 2>&1); RC=$?
check "a bare module path -> still rc 0" "$RC" "0"
has "  the ignored argument is named" "$OUT" "skills/"
has "  and the whole list still ran"  "$OUT" "ok   hooks/lib/test-beta.sh"
has "  with the derived suite count beside the verdict" "$OUT" "2 suites derived"

# --list took the same path and said nothing at all about it, which is the
# quiet-acceptance the run branch's own comment rules out.
OUT=$(bash "$RUNNER" --root "$FAKE" --list skills/ 2>&1); RC=$?
check "a bare module path with --list -> still rc 0" "$RC" "0"
has "  and --list names the ignored argument too" "$OUT" "skills/"

printf '\n== --only runs the named members, and says the full list did not run ==\n'
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/scripts/test-alpha.sh"
OUT=$(bash "$RUNNER" --root "$FAKE" --only references,hooks/lib/test-beta.sh 2>&1); RC=$?
check "a selection that leaves out the failing suite -> rc 0" "$RC" "0"
has "  the selected member ran"            "$OUT" "ok   references"
has "  the selected suite ran"             "$OUT" "ok   hooks/lib/test-beta.sh"
hasnt "  an unselected member did not"     "$OUT" "manifests"
hasnt "  nor did the unselected suite"     "$OUT" "scripts/test-alpha.sh"
has "  the selection is printed"           "$OUT" "selected by --only: references hooks/lib/test-beta.sh"
has "  and the verdict says the full list was not run" "$OUT" "so the full list was NOT run"
hasnt "  one verdict per selected member, no false drift" "$OUT" "member-verdicts"
OUT=$(bash "$RUNNER" --root "$FAKE" --only=scripts/test-alpha.sh 2>&1); RC=$?
check "the joined spelling selects the failing suite -> rc 1" "$RC" "1"
has "  and names it" "$OUT" "FAIL scripts/test-alpha.sh"
OUT=$(bash "$RUNNER" --root "$FAKE" --only references --only shell-syntax 2>&1); RC=$?
has "  a repeated --only adds to the selection" "$OUT" "ok   shell-syntax"
make_tree "$FAKE"
OUT=$(bash "$RUNNER" --root "$FAKE" --only references,no-such-member 2>&1); RC=$?
check "an unknown member name -> 2, never an empty selection" "$RC" "2"
has "  and the name is given" "$OUT" "no-such-member"
bash "$RUNNER" --root "$FAKE" --only >/dev/null 2>&1; check "a valueless --only -> 2" "$?" "2"
bash "$RUNNER" --root "$FAKE" --list --only references >/dev/null 2>&1; check "--list with --only -> 2" "$?" "2"
OUT=$(bash "$RUNNER" --root "$FAKE" 2>&1)
hasnt "a run without the flag says nothing about a selection" "$OUT" "NOT run"

printf '\n== usage ==\n'
bash "$RUNNER" --root /nonexistent >/dev/null 2>&1; check "missing root -> 2" "$?" "2"
mkdir -p "$T/empty"
bash "$RUNNER" --root "$T/empty" >/dev/null 2>&1; check "a root that is not this repo -> 2" "$?" "2"
bash "$RUNNER" --nonsense >/dev/null 2>&1; check "unknown flag -> 2" "$?" "2"
bash "$RUNNER" --root >/dev/null 2>&1; check "valueless --root -> 2" "$?" "2"

printf '\n== --list derives and checks, and executes nothing ==\n'
make_tree "$FAKE"
list=$(bash "$RUNNER" --root "$FAKE" --list 2>&1); list_rc=$?
check "--list on a clean tree -> 0" "$list_rc" "0"
has "  it prints a derived suite"  "$list" "scripts/test-alpha.sh"
has "  and the structural members" "$list" "manifests"
hasnt "  and it ran nothing"       "$list" "ok   "
# A canary on the stub: if --list ever starts executing, this records it.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\ntouch "%s/ran"\nexit 0\n' "$FAKE" > "$FAKE/scripts/test-alpha.sh"
bash "$RUNNER" --root "$FAKE" --list >/dev/null 2>&1
if [ -e "$FAKE/ran" ]; then bad "--list executed a suite"; else ok "--list executed no suite"; fi
make_tree "$FAKE"
sed 's|, `hooks/lib/test-beta.sh`||' "$FAKE/AGENTS.md" > "$FAKE/AGENTS.md.new"
mv "$FAKE/AGENTS.md.new" "$FAKE/AGENTS.md"
bash "$RUNNER" --root "$FAKE" --list >/dev/null 2>&1
check "--list reddens on drift too" "$?" "1"

# The case that made --list return 0 on the very branch that adds a suite: an
# unstaged file is missing from BOTH sides of the comparison, so the two sides
# agree and nothing is reported. Found by this suite's own real-root leg below.
make_tree "$FAKE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/scripts/test-delta.sh"
list=$(bash "$RUNNER" --root "$FAKE" --list 2>&1); list_rc=$?
check "--list reddens on an UNTRACKED suite" "$list_rc" "1"
has "  and names it"                 "$list" "scripts/test-delta.sh"

printf '\n== a suite that detects its own could-not-run exits 2, not 1 ==\n'
# Each runs as itself where one of its legs cannot run and nothing else is wrong:
# on a root host, stood in for by a chmod that takes no access away and an id
# that answers 0, as root's own access checks would; with no installed harness
# under the home directory; with /tmp read in its physical spelling.
AS_ROOT="$T/as-root"; mkdir -p "$AS_ROOT"
printf '#!/bin/sh\ncase $1 in 000|444|500|555) exit 0 ;; esac\nexec %s "$@"\n' "$(command -v chmod)" > "$AS_ROOT/chmod"
printf '#!/bin/sh\n[ "$*" = -u ] && { echo 0; exit 0; }\nexec %s "$@"\n' "$(command -v id)" > "$AS_ROOT/id"
chmod +x "$AS_ROOT/chmod" "$AS_ROOT/id"
as_root() { # <suite>
  OUT=$(PATH="$AS_ROOT:$PATH" bash "$ROOT/$1" 2>&1); RC=$?
  check "$1, as root: rc 2" "$RC" "2"
  has   "  with no leg failing" "$OUT" ", 0 failed, "
}
as_root hooks/lib/test-gate-record.sh
as_root hooks/lib/test-ledger-write.sh
as_root hooks/lib/test-loop-agent-mark.sh
as_root hooks/lib/test-loop-index.sh
as_root hooks/lib/test-loop-verdict.sh
as_root scripts/test-plan-archive.sh
as_root scripts/test-hook-behaviour.sh
as_root scripts/test-check-plan-convergence.sh
# A shell the vocabulary legs read that is not installed is a leg it cannot run.
OUT=$(HB_SHELLS='bash sh no-such-shell' bash "$ROOT/scripts/test-hook-behaviour.sh" 2>&1); RC=$?
check "scripts/test-hook-behaviour.sh, a shell that is not installed: rc 2" "$RC" "2"
has   "  with no leg failing" "$OUT" ", 0 failed, "
has   "  and the shell named as could not run" "$OUT" "COULD NOT RUN no-such-shell"
# Swapped, a suite with a failing leg and a leg it could not run exits 2, and the
# runner would show a real finding as could not run.
TAIL2=$(printf '%s\n%s' '[ "$FAIL" -eq 0 ] || exit 1' '[ "$CANNOT" -eq 0 ] || exit 2')
for s in hooks/lib/test-gate-record.sh hooks/lib/test-ledger-write.sh hooks/lib/test-loop-agent-mark.sh \
         hooks/lib/test-loop-index.sh hooks/lib/test-loop-verdict.sh scripts/test-plan-archive.sh \
         scripts/test-hook-behaviour.sh scripts/test-check-plan-convergence.sh \
         skills/task/scripts/test-check-fix-plan.sh; do
  check "$s ends on exit 1 for a finding, then exit 2" "$(tail -n 2 "$ROOT/$s")" "$TAIL2"
done
PHYS="$T/tmp-physical"; mkdir -p "$PHYS" "$T/home"
printf '#!/usr/bin/env bash\np=$(cd /tmp && pwd -P); a=()\nfor x in "$@"; do case $x in /tmp/*) x="${p}/${x#/tmp/}" ;; esac; a+=("$x"); done\nexec %s "${a[@]}"\n' \
  "$(command -v mktemp)" > "$PHYS/mktemp"
chmod +x "$PHYS/mktemp"
OUT=$(HOME="$T/home" PATH="$PHYS:$PATH" bash "$ROOT/scripts/test-hook-behaviour.sh" 2>&1); RC=$?
check "scripts/test-hook-behaviour.sh, no installed harness, /tmp physical: rc 2" "$RC" "2"
has   "  with no leg failing" "$OUT" ", 0 failed, "
has   "  the installed-root leg could not run" "$OUT" "COULD NOT RUN AC7"
has   "  and neither could the /tmp leg" "$OUT" "COULD NOT RUN AC11b"

printf '\n== this repository agrees with its own documented list ==\n'
# The real-root leg. --list executes nothing, so this costs nothing and is safe
# to run from inside a file that is itself a member.
real=$(bash "$RUNNER" --list 2>&1); real_rc=$?
check "the live tree and AGENTS.md agree" "$real_rc" "0"
[ "$real_rc" = "0" ] || printf '%s\n' "$real"
has "  the four-minute suite is a member" "$real" "scripts/test-loop-corpus.sh"
has "  this file is a member"             "$real" "scripts/test-run-checks.sh"
has "  and so is the runner's own check list head" "$real" "manifests"
# Delivery gates and the model measurement run at a different moment (before
# opening a PR, not before every commit) and exit 2 when the claude CLI is
# absent, which this runner would have to translate. They are exempt BY NAME,
# so assert that.
hasnt "  the install smoke test is not a member" "$real" "test-install-smoke.sh"
hasnt "  the upgrade smoke test is not a member" "$real" "test-upgrade-smoke.sh"
hasnt "  the model measurement is not a member" "$real" "test-plain-words-model.sh"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
