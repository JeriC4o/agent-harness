#!/usr/bin/env bash
#
# check-release.sh takes its root from its own location, so each fixture is a
# repository carrying its own copy of the gate, its two helpers, the profile
# reader and a profile, invoked by path so the execute bit is exercised as
# shipped. A bare repository stands in for the remote, so no leg touches the
# network; the clones that must not share its objects are made over file://.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- expected [$3] in [$2]" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1 -- did not expect [$3]" ;; *) ok "$1" ;; esac; }

command -v jq >/dev/null 2>&1 || { printf 'cannot run: jq is not on PATH\n' >&2; exit 2; }

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
C="${W}/c"
D="${W}/d"

g() { git -C "$1" -c user.email=t@t -c user.name=t "${@:2}"; }
run() { OUT=$("${C}/scripts/check-release.sh" "$@" 2>&1); RC=$?; }
version() { printf '{ "name": "x", "version": "%s" }\n' "$2" > "$1/.claude-plugin/plugin.json"; }
profile() { printf '# Profile\n\n## VCS\n\n| Setting | Value |\n|---|---|\n| Default branch | %s |\n' "$2" > "$1/AGENTS.md"; }
snap() { git -C "${1:-$C}" for-each-ref; (cd "${1:-$C}/.git" && find . | sort); }
reset_c() { g "$C" reset -q; g "$C" checkout -q -- .; g "$C" clean -qfd; }
tip_with() {
  local blob tree
  blob=$(printf '%s\n' "$1" | git -C "$C" hash-object -w --stdin)
  GIT_INDEX_FILE="${W}/idx" git -C "$C" read-tree HEAD
  GIT_INDEX_FILE="${W}/idx" git -C "$C" update-index --cacheinfo "100644,${blob},.claude-plugin/plugin.json"
  tree=$(GIT_INDEX_FILE="${W}/idx" git -C "$C" write-tree)
  g "$C" commit-tree -p HEAD -m tip "$tree"
}
at_version() { tip_with "{ \"name\": \"x\", \"version\": \"$1\" }"; }

git init -q --bare -b main "${W}/b.git"
git -C "${W}/b.git" config uploadpack.allowFilter true
git init -q -b main "$C"
mkdir -p "${C}/scripts" "${C}/skills" "${C}/.claude-plugin" "${C}/hooks/lib"
cp "${HERE}/check-release.sh" "${HERE}/ref-current.sh" "${HERE}/full-history.sh" "${C}/scripts/"
cp "${HERE}/../hooks/lib/default-branch.sh" "${C}/hooks/lib/"
chmod +x "${C}/scripts/check-release.sh" "${C}/scripts/ref-current.sh"
printf 'one\n' > "${C}/skills/a.md"
version "$C" 1.0.0
profile "$C" '`main`'
g "$C" add -A; g "$C" commit -qm base
g "$C" remote add origin "${W}/b.git"
g "$C" push -q -u origin main 2>/dev/null
git clone -q "${W}/b.git" "$D" 2>/dev/null

printf '\n== the profile reader ==\n'
reader() { bash "${C}/hooks/lib/default-branch.sh" "$1" 2>&1; }
check "the Default branch row's first backticked span" "$(reader "$C")" "main"
check "  read from a folder inside the project" "$(reader "${C}/skills")" "main"
profile "$C" '`trunk` — the branch pull requests merge into'
check "  with the explanation after it left out" "$(reader "$C")" "trunk"
profile "$C" '`%DEFAULT_BRANCH%`'
check "a placeholder names none" "$(reader "$C")" ""
profile "$C" '`-x`'
check "a value git would take for an option names none" "$(reader "$C")" ""
printf '## VCS\n\n```\n| Default branch | `trunk` |\n```\n' > "${C}/AGENTS.md"
check "a row inside a code fence names none" "$(reader "$C")" ""
printf '## Build & Test\n\n| Default branch | `trunk` |\n\n## VCS\n\n| Default branch | `main` |\n' > "${C}/AGENTS.md"
check "the row in § VCS is read, not an earlier one outside it" "$(reader "$C")" "main"
printf '## Build & Test\n\n| Default branch | `trunk` |\n\n## VCS\n\n| Setting | Value |\n' > "${C}/AGENTS.md"
check "a row outside § VCS names none" "$(reader "$C")" ""
printf '## VCS\n\n| Setting | Value |\n\n## Later\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "  nor does one in a section after it" "$(reader "$C")" ""
printf '## VCS\n\n### Branches\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "a row under a subheading of § VCS is read" "$(reader "$C")" "trunk"
printf '```\n## VCS\n```\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "a § VCS heading inside a code fence opens no section" "$(reader "$C")" ""
printf '# Profile\r\n\r\n## VCS\r\n\r\n| Setting | Value |\r\n|---|---|\r\n| Default branch | `trunk` |\r\n' > "${C}/AGENTS.md"
check "a profile with CRLF line ends reads as its LF twin" "$(reader "$C")" "trunk"
printf '## VCS\n\n~~~\n## Example\n~~~\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "a heading inside a tilde fence in § VCS does not end it" "$(reader "$C")" "trunk"
printf '## VCS\n\n~~~\n| Default branch | `trunk` |\n~~~\n' > "${C}/AGENTS.md"
check "a row inside a tilde fence names none" "$(reader "$C")" ""
printf '## VCS\n\n~~~\n```\n~~~\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "a backtick line does not close a tilde fence" "$(reader "$C")" "trunk"
printf '## VCS\n\n````\n```\n## Example\n```\n````\n\n| Default branch | `trunk` |\n' > "${C}/AGENTS.md"
check "a fence closes only with a run of its marker as long as the one it opened with" "$(reader "$C")" "trunk"
printf '## VCS\n\n```\n```bash\n| Default branch | `trunk` |\n```\n\n| Default branch | `main` |\n' > "${C}/AGENTS.md"
check "a marker run followed by an info string does not close a fence" "$(reader "$C")" "main"
printf '# Profile\n' > "${C}/AGENTS.md"
check "no row names none" "$(reader "$C")" ""
rm "${C}/AGENTS.md"
check "no profile names none" "$(reader "$C")" ""
check "  nor does a folder outside any work tree" "$(reader "$W")" ""
reset_c

printf '\n== a current remote-tracking base: verdicts as before ==\n'
run
check "no shipped change against the default base: fine" "$RC" "0"
has   "  says no bump needed" "$OUT" "no bump needed"

printf 'two\n' > "${C}/skills/a.md"
run origin/main
check "shipped change, version unchanged: refused" "$RC" "1"
has   "  with the refusal" "$OUT" "REFUSED"

version "$C" 1.0.1
run origin/main
check "shipped change, version bumped: fine" "$RC" "0"
has   "  naming both versions" "$OUT" "1.0.0 -> 1.0.1"
reset_c

mkdir -p "${C}/repl"; printf '#!/bin/sh\n' > "${C}/repl/launch.sh"
run origin/main
check "a change under repl/, version unchanged: refused, the REPL ships with the plugin" "$RC" "1"
has   "  naming the file" "$OUT" "repl/launch.sh"
rm -rf "${C}/repl"
mkdir -p "${C}/repl-notes"; printf 'x\n' > "${C}/repl-notes/a.md"
run origin/main
check "  a folder whose name only starts with repl does not ship" "$RC" "0"
rm -rf "${C}/repl-notes"
reset_c

printf '\n== a file git does not track yet counts, unless git ignores it ==\n'
mkdir -p "${C}/skills/new"; printf 'new\n' > "${C}/skills/new/SKILL.md"
check "control: the only change is a new file, neither added nor ignored" "$(git -C "$C" status --porcelain --ignored)" \
  "?? skills/new/"
run origin/main
check "an untracked new shipped file, version unchanged: refused" "$RC" "1"
has   "  naming the file" "$OUT" "skills/new/SKILL.md"
version "$C" 1.0.1
run origin/main
check "  bumped: fine" "$RC" "0"
has   "  naming both versions" "$OUT" "1.0.0 -> 1.0.1"
reset_c
mkdir -p "${C}/skills/new" "${C}/.git/info"; printf 'new\n' > "${C}/skills/new/SKILL.md"
printf 'skills/new/\n' >> "${C}/.git/info/exclude"
check "control: the same file, ignored" "$(git -C "$C" status --porcelain --ignored)" "!! skills/new/"
run origin/main
check "  ignored, under a shipped path: does not count" "$RC" "0"
has   "  saying no bump needed" "$OUT" "no bump needed"
rm -rf "${C}/skills/new"

printf '\n== a name git prints quoted counts as it is ==\n'
# Pinned, so a reader's own core.quotePath cannot turn the café legs green.
git -C "$C" config core.quotePath true
CAFE="skills/caf$(printf '\303\251').md"
printf 'new\n' > "${C}/${CAFE}"
check "control: git prints the name quoted" "$(git -C "$C" ls-files --others --exclude-standard)" \
  '"skills/caf\303\251.md"'
run origin/main
check "an untracked shipped file whose name is not ASCII, version unchanged: refused" "$RC" "1"
has   "  naming the file as it is" "$OUT" "$CAFE"
hasnt "  not in git's quoted form" "$OUT" '\303'
version "$C" 1.0.1
run origin/main
check "  bumped: fine" "$RC" "0"
reset_c
printf 'new\n' > "${C}/${CAFE}"; g "$C" add -- "$CAFE"
check "control: added, git prints it quoted" "$(git -C "$C" diff --name-only --cached)" '"skills/caf\303\251.md"'
run origin/main
check "  added, version unchanged: refused" "$RC" "1"
has   "  naming the file" "$OUT" "$CAFE"
version "$C" 1.0.1
run origin/main
check "  added, bumped: fine" "$RC" "0"
reset_c
git -C "$C" config core.quotePath false
printf 'new\n' > "${C}/skills/a\"b.md"
check "control: with core.quotePath off, git still quotes a name holding a double quote" \
  "$(git -C "$C" ls-files --others --exclude-standard)" '"skills/a\"b.md"'
run origin/main
check "a shipped name holding a double quote, version unchanged: refused" "$RC" "1"
has   "  naming the file" "$OUT" 'skills/a"b.md'
reset_c
git -C "$C" config core.quotePath true
printf 'new\n' > "${C}/${CAFE}"; printf '%s\n' "$CAFE" >> "${C}/.git/info/exclude"
check "control: the café file, ignored" "$(git -C "$C" status --porcelain --ignored)" '!! "skills/caf\303\251.md"'
run origin/main
check "  ignored, under a shipped path: does not count" "$RC" "0"
has   "  saying no bump needed" "$OUT" "no bump needed"
rm -f "${C}/${CAFE}"
mkdir -p "${C}/notes"; printf 'new\n' > "${C}/notes/caf$(printf '\303\251').md"
run origin/main
check "a quoted name outside what ships does not count" "$RC" "0"
has   "  saying no bump needed" "$OUT" "no bump needed"
reset_c
git -C "$C" config --unset core.quotePath

printf '\n== a stale remote-tracking base: cannot-run, whatever the branch holds ==\n'
printf 'three\n' > "${D}/skills/a.md"; version "$D" 1.0.1
g "$D" commit -qam moved; g "$D" push -q 2>/dev/null

BEFORE=$(snap)
run
check "stale default base, no change of the branch's own: exit 2, not 'no bump needed'" "$RC" "2"
hasnt "  and no verdict is claimed" "$OUT" "no bump needed"
has   "  names the ref" "$OUT" "origin/main"
has   "  names the remote" "$OUT" "remote origin"
has   "  names the fetch that fixes it" "$OUT" "git fetch origin"
check "  and no ref or .git entry moved" "$(snap)" "$BEFORE"

printf 'four\n' > "${C}/skills/a.md"
run origin/main
check "stale base, shipped change without a bump: exit 2, not refused" "$RC" "2"
hasnt "  and no refusal is claimed" "$OUT" "REFUSED"

version "$C" 1.0.1
run origin/main
check "stale base, the remote's own bump read as this branch's: exit 2, not OK" "$RC" "2"
hasnt "  and no OK is claimed" "$OUT" "OK."
reset_c

g "$C" fetch -q
SAVED=$(git -C "$C" rev-parse origin/main)
AHEAD=$(g "$C" commit-tree -p "$SAVED" -m ahead "$(git -C "$C" rev-parse "${SAVED}^{tree}")")
git -C "$C" update-ref refs/remotes/origin/main "$AHEAD"
run origin/main
check "a base AHEAD of its remote is exit 2 too" "$RC" "2"
has   "  naming the fetch" "$OUT" "git fetch origin"
git -C "$C" update-ref refs/remotes/origin/main "$SAVED"

git -C "$C" update-ref refs/remotes/zz/main "$SAVED"
run zz/main
check "a tracking base no configured remote maps is exit 2" "$RC" "2"
has   "  names the ref" "$OUT" "zz/main"
has   "  says no configured remote maps it" "$OUT" "no configured remote maps"
has   "  remedy: configure the remote, or pass a commit id" "$OUT" "configure the remote, or pass a commit id"
has   "  one this clone holds" "$OUT" "pass a commit id this clone holds"
hasnt "  and names no fetch, there being no remote" "$OUT" "git fetch"
git -C "$C" update-ref -d refs/remotes/zz/main

printf '\n== an unreachable remote: no fallback for a tracking base, none needed otherwise ==\n'
BASE_ID=$(git -C "$C" rev-parse HEAD)
git -C "$C" branch -q local-base "$BASE_ID"
g "$C" remote set-url origin "${W}/no-such-remote.git"
printf 'five\n' > "${C}/skills/a.md"
BEFORE=$(snap)
run origin/main
check "unreachable remote: exit 2, not read from the local copy" "$RC" "2"
hasnt "  no refusal from the local copy" "$OUT" "REFUSED"
has   "  says the remote could not be reached" "$OUT" "could not be reached"
has   "  names the ref" "$OUT" "origin/main"
has   "  names the remote and the fetch" "$OUT" "git fetch origin"
check "  and no ref or .git entry moved" "$(snap)" "$BEFORE"

run "$BASE_ID"
check "unreachable remote: a commit id base is read as given" "$RC" "1"
has   "  with the old verdict" "$OUT" "REFUSED"
run local-base
check "unreachable remote: a local branch base is read as given" "$RC" "1"
has   "  with the old verdict" "$OUT" "REFUSED"
reset_c
g "$C" remote set-url origin "${W}/b.git"

git -C "${W}/b.git" update-ref -d refs/heads/main
run origin/main
check "a branch the remote no longer has is exit 2" "$RC" "2"
has   "  says so" "$OUT" "no longer has"
has   "  and names the fetch" "$OUT" "git fetch origin"
git -C "${W}/b.git" update-ref refs/heads/main "$SAVED"

printf '\n== no argument: the profile'"'"'s default branch, else origin/HEAD'"'"'s, else main ==\n'
g "$C" push -q origin main:trunk 2>/dev/null; g "$C" fetch -q origin 2>/dev/null
git -C "$C" symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null
printf 'six\n' > "${C}/skills/a.md"; version "$C" 1.0.1
run origin/main;  AT_MAIN=$OUT
run origin/trunk; AT_TRUNK=$OUT
if [ "$AT_MAIN" != "$AT_TRUNK" ]; then ok "control: the two bases give different verdicts"
else bad "control: origin/main and origin/trunk give one verdict, so the cases below measure nothing"; fi
run
check "profile at main, no origin/HEAD: no argument reads origin/main" "$OUT" "$AT_MAIN"
git -C "$C" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
profile "$C" '`trunk`'
run
check "profile and origin/HEAD at trunk: no argument reads origin/trunk" "$OUT" "$AT_TRUNK"
profile "$C" '`%DEFAULT_BRANCH%`'
run
check "no profile default, origin/HEAD at trunk: origin/trunk" "$OUT" "$AT_TRUNK"
git -C "$C" symbolic-ref --delete refs/remotes/origin/HEAD
run
check "neither: origin/main" "$OUT" "$AT_MAIN"
reset_c

printf '\n== measured from the fork point ==\n'
run origin/main
check "nothing changed since the fork point: fine, however far the base moved" "$RC" "0"
has   "  saying no shipped content changed" "$OUT" "no shipped content changed"
hasnt "  never the base's own changes as the branch's" "$OUT" "OK."
printf 'new\n' > "${C}/skills/new.md"; g "$C" add skills/new.md
run origin/main
check "a newly added tracked file before the first commit, version below the tip's: refused" "$RC" "1"
has   "  naming the file" "$OUT" "skills/new.md"
hasnt "  and not the base's own change" "$OUT" "skills/a.md"
has   "  naming the tip's version" "$OUT" "1.0.1"
has   "  and saying to raise above it" "$OUT" "raise its version above"
version "$C" 1.0.1
run origin/main
check "  at the tip's version: refused" "$RC" "1"
has   "  as unchanged" "$OUT" "still 1.0.1"
version "$C" 1.0.2
run origin/main
check "  above it: fine" "$RC" "0"
has   "  naming both versions" "$OUT" "1.0.1 -> 1.0.2"
reset_c
mkdir -p "${C}/notes"; g "$C" mv skills/a.md notes/a.md
run origin/main
check "a shipped file moved out of what ships, no raise: refused" "$RC" "1"
has   "  naming the path it left" "$OUT" "skills/a.md"
reset_c
g "$C" checkout -q -b work
printf 'committed\n' > "${C}/skills/committed.md"; g "$C" add skills/committed.md; g "$C" commit -qm shipped
if [ "$(git -C "$C" merge-base origin/main HEAD)" != "$(git -C "$C" rev-parse origin/main)" ]; then
  ok "control: the base has moved on past the fork point"
else bad "control: origin/main is the fork point, so the legs below measure nothing"; fi
check "  control: nothing uncommitted" "$(git -C "$C" status --porcelain)" ""
run origin/main
check "a shipped change COMMITTED since the fork point, version below the tip's: refused" "$RC" "1"
has   "  naming the file" "$OUT" "skills/committed.md"
hasnt "  and not the base's own change" "$OUT" "skills/a.md"
version "$C" 1.0.1; g "$C" commit -qam equal
run origin/main
check "  at the tip's version, committed: refused" "$RC" "1"
has   "  as unchanged" "$OUT" "still 1.0.1"
version "$C" 1.0.2; g "$C" commit -qam above
run origin/main
check "  above it, committed: fine" "$RC" "0"
has   "  naming both versions" "$OUT" "1.0.1 -> 1.0.2"
g "$C" checkout -q main; g "$C" branch -q -D work

printf '\n== versions compare field by field, as numbers ==\n'
printf 'seven\n' > "${C}/skills/a.md"
TIP=$(at_version 1.0.10); version "$C" 1.0.9
run "$TIP"
check "1.0.9 against a tip at 1.0.10: refused, not ranked above it as text" "$RC" "1"
TIP=$(at_version 1.0.1); version "$C" 1.0.01
run "$TIP"
check "1.0.01 against 1.0.1: the same number, refused" "$RC" "1"
version "$C" 1.0.1.0
run "$TIP"
check "a missing field reads as zero: 1.0.1.0 against 1.0.1 is refused" "$RC" "1"
version "$C" 1.1
run "$TIP"
check "  and 1.1 against 1.0.1 is fine" "$RC" "0"
version "$C" 1.0.x
run "$TIP"
check "a field that is not a number cannot run" "$RC" "2"
hasnt "  claiming no verdict" "$OUT" "OK."
TIP=$(at_version 1.0.beta); version "$C" 1.0.2
run "$TIP"
check "  on the tip's side as well" "$RC" "2"
reset_c

printf '\n== no shared history ==\n'
LONE=$(g "$C" commit-tree -m lone "$(git -C "$C" rev-parse 'HEAD^{tree}')")
run "$LONE"
check "a base sharing no history with the branch cannot run" "$RC" "2"
has   "  naming the cause" "$OUT" "share no history"
has   "  and saying no fetch cures it" "$OUT" "no fetch cures"
hasnt "  never no bump needed" "$OUT" "no bump needed"

printf '\n== a base the clone does not hold ==\n'
printf 'side\n' > "${D}/skills/side.md"; g "$D" add skills/side.md; g "$D" commit -qm side
g "$D" push -q origin HEAD:refs/heads/side 2>/dev/null
SIDE=$(git -C "$D" rev-parse HEAD)
BEFORE=$(snap)
run "$SIDE"
check "a full commit id the clone lacks cannot run" "$RC" "2"
has   "  naming the commit and the fetch that brings it" "$OUT" "git fetch origin ${SIDE}"
hasnt "  never no bump needed" "$OUT" "no bump needed"
hasnt "  nor a first release" "$OUT" "first release"
check "  and nothing was fetched" "$(snap)" "$BEFORE"
run deadbeef
check "an abbreviated id the clone lacks cannot run" "$RC" "2"
check "  saying to pass a branch, or a commit id this clone holds" "$OUT" \
  "check-release: base deadbeef is not a commit in this clone -- pass a branch, or a commit id this clone holds"
run no-such-branch
check "a name that is no commit cannot run" "$RC" "2"
check "  with the same hint" "$OUT" \
  "check-release: base no-such-branch is not a commit in this clone -- pass a branch, or a commit id this clone holds"
OUT=$("${C}/scripts/ref-current.sh" "$C" "$SIDE"); RC=$?
check "the currency helper refuses that commit too, instead of reading it as given" "$RC" "2"
has   "  saying it is not in this clone" "$OUT" "not a commit in this clone"
has   "  and naming the fetch that brings it" "$OUT" "git fetch origin ${SIDE}"
git init -q -b main "${W}/lone"; g "${W}/lone" commit -q --allow-empty -m lone
OUT=$("${C}/scripts/ref-current.sh" "${W}/lone" "$SIDE"); RC=$?
check "  in a clone with no remote: refused" "$RC" "2"
hasnt "  naming no fetch, there being none to run" "$OUT" "git fetch"
NR="${W}/nr"; cp -R "$C" "$NR"; git -C "$NR" remote remove origin
OUT=$("${NR}/scripts/check-release.sh" "$SIDE" 2>&1); RC=$?
check "the gate, a full commit id the clone lacks and no remote: cannot run" "$RC" "2"
hasnt "  naming no fetch, there being no remote to fetch from" "$OUT" "git fetch"
has   "  saying to pass a branch or a commit id the clone holds" "$OUT" "pass a branch, or a commit id this clone holds"
UP="${W}/up"; cp -R "$C" "$UP"; git -C "$UP" remote rename origin upstream
OUT=$("${UP}/scripts/check-release.sh" "$SIDE" 2>&1); RC=$?
check "  its only remote upstream: cannot run" "$RC" "2"
has   "  naming the fetch from upstream" "$OUT" "git fetch upstream ${SIDE}"
hasnt "  never one from an origin the clone does not have" "$OUT" "git fetch origin"
OUT=$("${UP}/scripts/ref-current.sh" "$UP" "$SIDE"); RC=$?
check "the currency helper, its only remote upstream: refused" "$RC" "2"
has   "  naming the fetch from that remote" "$OUT" "git fetch upstream ${SIDE}"
git -C "$UP" remote add fork "${W}/b.git"
OUT=$("${UP}/scripts/ref-current.sh" "$UP" "$SIDE"); RC=$?
check "  several remotes, none of them origin: refused" "$RC" "2"
has   "  naming the fetch with a placeholder for the remote" "$OUT" "git fetch <remote> ${SIDE}"
OUT=$("${UP}/scripts/check-release.sh" "$SIDE" 2>&1); RC=$?
check "the gate, several remotes, none of them origin: cannot run" "$RC" "2"
has   "  naming the fetch with a placeholder for the remote" "$OUT" "git fetch <remote> ${SIDE}"
g "$C" fetch -q origin "$SIDE" 2>/dev/null
run "$SIDE"
check "  after the named fetch, a verdict" "$RC" "0"

printf '\n== a read that fails is a cannot-run ==\n'
FAKE=0123456789abcdef0123456789abcdef01234567
printf 'eight\n' > "${C}/skills/a.md"; version "$C" 1.0.5
PT=$(printf '100644 blob %s\tplugin.json\n' "$FAKE" | git -C "$C" mktree --missing)
NOBLOB=$({ git -C "$C" ls-tree HEAD | awk '$4 != ".claude-plugin"'; printf '040000 tree %s\t.claude-plugin\n' "$PT"; } \
  | git -C "$C" mktree --missing)
NOBLOB=$(g "$C" commit-tree -p HEAD -m noblob "$NOBLOB")
run "$NOBLOB"
check "a manifest at the base that cannot be read cannot run" "$RC" "2"
hasnt "  never a first release" "$OUT" "first release"
has   "  naming it" "$OUT" ".claude-plugin/plugin.json"
NOTREE=$(printf 'tree %s\nparent %s\nauthor t <t@t> 1700000000 +0000\ncommitter t <t@t> 1700000000 +0000\n\nnotree\n' \
  "$FAKE" "$(git -C "$C" rev-parse HEAD)" | git -C "$C" hash-object -t commit -w --literally --stdin)
run "$NOTREE"
check "a base whose tree cannot be read cannot run" "$RC" "2"
hasnt "  never no bump needed" "$OUT" "no bump needed"
hasnt "  nor a first release" "$OUT" "first release"
TIP=$(tip_with '{ "name": "x" }')
run "$TIP"
check "a manifest at the base with no version cannot run" "$RC" "2"
hasnt "  never a first release" "$OUT" "first release"
TIP=$(tip_with 'not json')
run "$TIP"
check "a manifest at the base that is not JSON cannot run" "$RC" "2"
has   "  saying so" "$OUT" ".claude-plugin/plugin.json at ${TIP} is not JSON"
hasnt "  never a first release" "$OUT" "first release"
FIRST=$(git -C "$C" ls-tree HEAD | awk '$4 != ".claude-plugin"' | git -C "$C" mktree)
FIRST=$(g "$C" commit-tree -p HEAD -m first "$FIRST")
run "$FIRST"
check "a manifest genuinely absent at the base is a first release" "$RC" "0"
has   "  said as such" "$OUT" "first release"
C2="${W}/c2"
cp -R "$C" "$C2"
BROKEN=$(git -C "$C2" ls-tree HEAD \
  | awk -v f="$FAKE" '$4 == "skills" { printf "%s %s %s\t%s\n", $1, $2, f, $4; next } { print }' \
  | git -C "$C2" mktree --missing)
BROKEN=$(g "$C2" commit-tree -m broken "$BROKEN")
g "$C2" reset -q --soft "$BROKEN"
OUT=$("${C2}/scripts/check-release.sh" "$BROKEN" 2>&1); RC=$?
check "a change set that cannot be read cannot run" "$RC" "2"
hasnt "  never no bump needed" "$OUT" "no bump needed"
rm -rf "$C2"
reset_c

printf '\n== the profile and the remote'"'"'s record name different default branches ==\n'
git -C "$C" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
BEFORE=$(snap)
run
check "no argument: cannot run" "$RC" "2"
has   "  naming the profile's branch" "$OUT" "names main"
has   "  and the record's" "$OUT" "names trunk"
has   "  with the command that points the record at the profile's branch" "$OUT" "git remote set-head origin main"
hasnt "  needing no fetch while origin/main is here" "$OUT" "set-branches"
run "$BASE_ID"
check "an explicit base: cannot run all the same" "$RC" "2"
check "  and nothing moved" "$(snap)" "$BEFORE"
git -C "$C" remote set-head origin main >/dev/null 2>&1
run "$BASE_ID"
check "  after the named command, a verdict" "$RC" "0"

printf '\n== a single-branch clone that lacks the default branch'"'"'s ref ==\n'
E="${W}/e"
git clone -q --single-branch -b trunk "file://${W}/b.git" "$E" 2>/dev/null
git -C "$E" symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null
BEFORE=$(snap "$E")
OUT=$("${E}/scripts/check-release.sh" 2>&1); RC=$?
check "no argument: cannot run" "$RC" "2"
has   "  naming the missing base" "$OUT" "origin/main"
has   "  and the fetch that actually brings it" "$OUT" "git remote set-branches --add origin main && git fetch origin main"
check "  and nothing was fetched" "$(snap "$E")" "$BEFORE"
git -C "$E" remote set-branches --add origin main
git -C "$E" fetch -q origin main 2>/dev/null
OUT=$("${E}/scripts/check-release.sh" 2>&1); RC=$?
check "  after the named remedy, a verdict" "$RC" "0"
E2="${W}/e2"
git clone -q --single-branch -b trunk "file://${W}/b.git" "$E2" 2>/dev/null
git -C "$E2" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
OUT=$("${E2}/scripts/check-release.sh" "$BASE_ID" 2>&1); RC=$?
check "the record at trunk and the profile's main absent: cannot run" "$RC" "2"
has   "  fetching the profile's branch before pointing the record at it" "$OUT" \
  "git remote set-branches --add origin main && git fetch origin main && git remote set-head origin main"
git -C "$E2" remote set-branches --add origin main
git -C "$E2" fetch -q origin main 2>/dev/null
git -C "$E2" remote set-head origin main >/dev/null 2>&1
OUT=$("${E2}/scripts/check-release.sh" "$BASE_ID" 2>&1); RC=$?
check "  after the named remedy, a verdict" "$RC" "0"

printf '\n== a shallow clone ==\n'
SH="${W}/sh"
git clone -q --depth 1 "file://${W}/b.git" "$SH" 2>/dev/null
OUT=$("${SH}/scripts/check-release.sh" 2>&1); RC=$?
check "cannot run" "$RC" "2"
has   "  saying the clone is shallow" "$OUT" "is a shallow clone"
has   "  naming the fetch of full history" "$OUT" "git fetch --unshallow"
hasnt "  never no bump needed" "$OUT" "no bump needed"

printf '\n== a partial clone whose source is out of reach ==\n'
P="${W}/p"
git clone -q --filter=blob:none -b trunk "file://${W}/b.git" "$P" 2>/dev/null
TIPID=$(git -C "$P" rev-parse origin/main)
BLOB=$(git -C "$P" rev-parse "${TIPID}:.claude-plugin/plugin.json")
printf 'nine\n' > "${P}/skills/a.md"
PU="${W}/pu"
git clone -q --filter=blob:none -b trunk "file://${W}/b.git" "$PU" 2>/dev/null
git -C "$PU" remote rename origin upstream
printf 'nine\n' > "${PU}/skills/a.md"
PS="${W}/ps"
git clone -q --filter=blob:none -b trunk "file://${W}/b.git" "$PS" 2>/dev/null
git -C "$PS" remote rename origin upstream
git -C "$PS" remote add fork "file://${W}/b.git"
printf 'nine\n' > "${PS}/skills/a.md"
mv "${W}/b.git" "${W}/b.away"
OUT=$("${P}/scripts/check-release.sh" "$TIPID" 2>&1); RC=$?
check "a base whose manifest the clone cannot fetch cannot run" "$RC" "2"
has   "  naming the missing object" "$OUT" "$BLOB"
has   "  and the fetch that brings it" "$OUT" "git fetch --refetch --no-filter origin ${TIPID}"
hasnt "  never a first release" "$OUT" "first release"
OUT=$("${PU}/scripts/check-release.sh" "$TIPID" 2>&1); RC=$?
check "  its only remote upstream: cannot run" "$RC" "2"
has   "  naming the fetch from upstream" "$OUT" "git fetch --refetch --no-filter upstream ${TIPID}"
OUT=$("${PS}/scripts/check-release.sh" "$TIPID" 2>&1); RC=$?
check "  several remotes, none of them origin: cannot run" "$RC" "2"
has   "  naming the fetch with a placeholder for the remote" "$OUT" "git fetch --refetch --no-filter <remote> ${TIPID}"
mv "${W}/b.away" "${W}/b.git"
# A remote that advertises the branch and holds none of its objects: the
# currency read is answered, and the object the clone lacks cannot be fetched.
HOL="${W}/hollow.git"
git init -q --bare -b main "$HOL"
printf '%s\n' "$TIPID" > "${HOL}/refs/heads/main"
check "  control: the hollow remote advertises main at the clone's origin/main" \
  "$(git ls-remote "file://${HOL}" refs/heads/main | awk '{ print $1 }')" "$TIPID"
git -C "$P" remote set-url origin "file://${HOL}"
BEFORE=$(snap "$P")
OUT=$("${P}/scripts/check-release.sh" 2>&1); RC=$?
check "the default base origin/main, its manifest one the remote cannot hand over: cannot run" "$RC" "2"
has   "  naming the missing object" "$OUT" "$BLOB"
has   "  and the fetch that brings it, naming the branch, not the ref" "$OUT" \
  "git fetch --refetch --no-filter origin main"
hasnt "  never a first release" "$OUT" "first release"
OUT=$("${P}/scripts/check-release.sh" origin/main 2>&1); RC=$?
check "  origin/main passed as the base: cannot run" "$RC" "2"
has   "  naming the same fetch" "$OUT" "git fetch --refetch --no-filter origin main"
check "  and nothing was fetched" "$(snap "$P")" "$BEFORE"
git -C "$P" remote set-url origin "file://${W}/b.git"
PB="${W}/pb"; cp -R "$P" "$PB"
git -C "$PB" fetch -q --refetch --no-filter origin main 2>/dev/null
git -C "$PB" remote set-url origin "file://${HOL}"
OUT=$("${PB}/scripts/check-release.sh" 2>&1); RC=$?
check "  after the named fetch, a verdict from the clone's own objects" "$RC" "1"
git -C "$P" fetch -q --refetch --no-filter origin "$TIPID" 2>/dev/null
OUT=$("${P}/scripts/check-release.sh" "$TIPID" 2>&1); RC=$?
check "  after the named fetch, a verdict" "$RC" "1"

printf '\n== the helper is a dependency: its absence or failure is a cannot-run ==\n'
run "$BASE_ID"
check "control: the commit-id base passes with the helper in place" "$RC" "0"

mv "${C}/scripts/ref-current.sh" "${W}/ref-current.sh"
run "$BASE_ID"
check "a missing helper is exit 2, never a pass" "$RC" "2"
has   "  and names the helper" "$OUT" "ref-current.sh is missing or not executable"

cp "${W}/ref-current.sh" "${C}/scripts/ref-current.sh"; chmod -x "${C}/scripts/ref-current.sh"
run "$BASE_ID"
check "a non-executable helper is exit 2" "$RC" "2"

printf '#!/bin/sh\nexit 1\n' > "${C}/scripts/ref-current.sh"; chmod +x "${C}/scripts/ref-current.sh"
run "$BASE_ID"
check "a helper status of 1 is mapped to exit 2, never read as a missing bump" "$RC" "2"
has   "  and the status is named when the helper gave no reason" "$OUT" "returned status 1"
hasnt "  and no refusal is claimed" "$OUT" "REFUSED"

printf '\n== a profile reader that does not run: the record never stands in for it ==\n'
cp "${W}/ref-current.sh" "${C}/scripts/ref-current.sh"; chmod +x "${C}/scripts/ref-current.sh"
cp "${C}/hooks/lib/default-branch.sh" "${W}/default-branch.sh"; printf 'if then\n' > "${C}/hooks/lib/default-branch.sh"
git -C "$C" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
run
check "the profile at main, origin/HEAD at trunk, the reader broken: cannot run" "$RC" "2"
has   "  naming the reader that did not run" "$OUT" "profile reader ${C}/hooks/lib/default-branch.sh did not run"
hasnt "  no verdict: not no bump needed" "$OUT" "no bump needed"
hasnt "  not refused" "$OUT" "REFUSED"
hasnt "  not OK" "$OUT" "OK."
cp "${W}/default-branch.sh" "${C}/hooks/lib/default-branch.sh"
git -C "$C" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main

printf '\n== jq is a dependency: its absence is a cannot-run, never a manifest that is not JSON ==\n'
NOJQ="${W}/nojq"; mkdir "$NOJQ"
for t in bash git awk grep sed mktemp rm dirname; do ln -s "$(command -v "$t")" "${NOJQ}/${t}"; done
check "control: the narrowed PATH holds no jq" "$(env PATH="$NOJQ" /bin/sh -c 'command -v jq')" ""
OUT=$(PATH="$NOJQ" "${C}/scripts/check-release.sh" "$BASE_ID" 2>&1); RC=$?
check "control: it holds every other tool, so nothing shipped is answered without jq" "$RC" "0"
has   "  saying no bump needed" "$OUT" "no bump needed"
printf 'ten\n' > "${C}/skills/a.md"
OUT=$(PATH="$NOJQ" "${C}/scripts/check-release.sh" "$BASE_ID" 2>&1); RC=$?
check "jq absent, shipped content changed: cannot run" "$RC" "2"
has   "  naming jq" "$OUT" "jq is not on PATH"
hasnt "  never a manifest that is not JSON" "$OUT" "not JSON"
run "$BASE_ID"
check "  control: with jq, the same input has a verdict" "$RC" "1"
reset_c

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
