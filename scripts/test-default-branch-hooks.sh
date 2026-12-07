#!/usr/bin/env bash
#
# Behavioural tests for the two PreToolUse Bash hooks in hooks/hooks.json that
# read the default branch: branch protection and the diff-range guard. Each leg
# runs the hook's command in a fixture repository with its own profile, remote
# record and branches, and reads what it decides.
#
# Run: bash scripts/test-default-branch-hooks.sh
#
# The trigger table, the deletion-target legs and the degradation controls for
# the same two hooks stay in test-hook-behaviour.sh.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(cd -- "${HERE}/.." && pwd -P)
HOOKS="${ROOT}/hooks/hooks.json"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT INT TERM

cmd_of(){ # <event> <matcher> <index>
  jq -r --arg e "$1" --arg m "$2" --argjson i "$3" \
    '.hooks[$e][] | select((.matcher // "-") == $m) | .hooks[$i].command' "$HOOKS"
}

# Several messages open with a deliberate blank line so an advisory stands clear
# of the tool output above it; anchoring on byte 0 would make every marker a
# property of that blank line instead.
first_line(){ awk 'NF{print; exit}' "$1"; }

anchored(){ # <label> <file> <marker>
  got=$(first_line "$2")
  case "$got" in
    "$3"*) ok "$1" ;;
    *) bad "$1 (first line [${got}] does not start with [$3])" ;;
  esac
}

BP_NOTICE='[branch-protection] No default branch is known here'

printf '\n== the hooks this file runs, reached by ordinal ==\n'
# A hook removed or reordered in the Bash matcher would re-point an ordinal at
# the wrong command while every leg below stayed green.
check "Bash entry 0 is still the branch guard the BP_CMD legs run" \
  "$(cmd_of PreToolUse Bash 0 | grep -c 'BLOCKED: git commit/push on')" "1"
check "Bash entry 4 is still the diff-range guard the DR_CMD legs run" \
  "$(cmd_of PreToolUse Bash 4 | grep -c 'BLOCKED: `git diff <base>...HEAD`')" "1"
BP_CMD=$(cmd_of PreToolUse Bash 0)
[ -n "$BP_CMD" ] && ok "the branch-protection command extracted" \
                 || bad "could not extract branch-protection at PreToolUse|Bash index 0"

has(){ case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- expected [$3] in [$2]" ;; esac; }
gitc(){ git -C "$1" -c user.email=t@t -c user.name=t "${@:2}"; }
fx_repo(){ # <dir> <first branch> [Default branch value]
  git init -q -b "$2" "$1"
  mkdir -p "$1/ai-docs"
  [ -z "${3:-}" ] || printf '## VCS\n\n| Setting | Value |\n|---|---|\n| Default branch | %s |\n' "$3" > "$1/AGENTS.md"
  git -C "$1" add -A
  gitc "$1" commit -q --allow-empty -m x
}

printf '\n== branch protection: the profile'"'"'s default branch, and the remote'"'"'s record ==\n'
# CLAUDE_PROJECT_DIR is the fixture, so the guard judges the fixture rather than
# whatever project the suite itself runs in.
bp_in(){ # <dir> <command> -> BLOCK | pass; the hook's streams in bpn.out and bpn.err
  jq -nc --arg c "$2" '{tool_input:{command:$c}}' > "${WORK}/bpn.json"
  ( cd "$1" && CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$1" bash -c "$BP_CMD" ) \
    < "${WORK}/bpn.json" > "${WORK}/bpn.out" 2> "${WORK}/bpn.err"
  if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
}

fx_repo "${WORK}/bp-seed" trunk '`trunk`'
git init -q --bare "${WORK}/bp.git"
git -C "${WORK}/bp-seed" push -q "${WORK}/bp.git" trunk 2>/dev/null
BPC="${WORK}/bp-single"
git clone -q --single-branch -b trunk "file://${WORK}/bp.git" "$BPC" 2>/dev/null
git -C "$BPC" symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null
check "control: the single-branch clone holds no remote record" \
  "$(git -C "$BPC" symbolic-ref -q refs/remotes/origin/HEAD)" ""
check "a single-branch clone whose profile names trunk: a commit on trunk is refused" \
  "$(bp_in "$BPC" 'git commit -m x')" "BLOCK"
anchored "  naming trunk" "${WORK}/bpn.err" "BLOCKED: git commit/push on trunk "
check "  and so is a push" "$(bp_in "$BPC" 'git push')" "BLOCK"
git -C "$BPC" checkout -q -b feature
check "  on another branch, a commit goes through" "$(bp_in "$BPC" 'git commit -m x')" "pass"

BPR="${WORK}/bp-record"
fx_repo "$BPR" main '`main`'
git -C "$BPR" branch -q trunk
git -C "$BPR" update-ref refs/remotes/origin/trunk HEAD
git -C "$BPR" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
check "the profile at main, the record at trunk: a commit on main is refused" \
  "$(bp_in "$BPR" 'git commit -m x')" "BLOCK"
anchored "  naming main" "${WORK}/bpn.err" "BLOCKED: git commit/push on main "
check "  deleting the record's branch from main is refused" \
  "$(bp_in "$BPR" 'git push origin --delete trunk')" "BLOCK"
check "  deleting another branch from main is permitted" \
  "$(bp_in "$BPR" 'git push origin --delete feature-x')" "pass"
git -C "$BPR" checkout -q trunk
check "  a commit on trunk, the record's branch, is refused" "$(bp_in "$BPR" 'git commit -m x')" "BLOCK"
check "  deleting the profile's branch from trunk is refused" \
  "$(bp_in "$BPR" 'git push origin --delete main')" "BLOCK"
git -C "$BPR" checkout -q -b feature
check "  a commit on a third branch goes through" "$(bp_in "$BPR" 'git commit -m x')" "pass"
git -C "$BPR" checkout -q --detach
check "  and so does one on a detached head" "$(bp_in "$BPR" 'git commit -m x')" "pass"

BPN="${WORK}/bp-none"
fx_repo "$BPN" main
check "control: the profile names no default branch" "$(bash "${ROOT}/hooks/lib/default-branch.sh" "$BPN")" ""
check "neither names one: a commit on main goes through" "$(bp_in "$BPN" 'git commit -m x')" "pass"
ntc=$(jq -r '.systemMessage // empty' "${WORK}/bpn.out" 2>/dev/null)
case "$ntc" in
  "$BP_NOTICE"*) ok "  with a notice shown to the person" ;;
  *) bad "  with a notice shown to the person (got [${ntc}])" ;;
esac
has   "  naming the profile row it read" "$ntc" "Default branch"
has   "  saying the command was not checked against one" "$ntc" \
  "so this commit or push was not checked against one."
has   "  and how to name the branch" "$ntc" \
  "Name the branch on that row, or point origin/HEAD at it: git remote set-head origin <branch>."
check "  and no permission decision" "$(jq -c '.hookSpecificOutput // empty' "${WORK}/bpn.out" 2>/dev/null)" ""
check "  and nothing on stderr" "$(cat "${WORK}/bpn.err")" ""
check "  a push goes through the same way" "$(bp_in "$BPN" 'git push')" "pass"
check "  with the same notice" "$(jq -r '.systemMessage // empty' "${WORK}/bpn.out" 2>/dev/null)" "$ntc"
check "a command that is no commit or push gets no notice" "$(bp_in "$BPN" 'git status')" "pass"
check "  and prints nothing" "$(cat "${WORK}/bpn.out" "${WORK}/bpn.err")" ""

printf '\n== the diff-range guard: its base, and only a read that succeeded ==\n'
DR_CMD=$(cmd_of PreToolUse Bash 4)
dr_in(){ # <dir> <command> -> BLOCK | pass; the hook's stderr in dr.err
  jq -nc --arg c "$2" '{tool_input:{command:$c}}' > "${WORK}/dr.json"
  ( cd "$1" && CLAUDE_PLUGIN_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$1" bash -c "$DR_CMD" ) \
    < "${WORK}/dr.json" > "${WORK}/dr.out" 2> "${WORK}/dr.err"
  if [ "$?" -eq 0 ]; then printf 'pass'; else printf 'BLOCK'; fi
}

fx_repo "${WORK}/dr-seed" main '`main`'
git init -q --bare "${WORK}/dr.git"
git -C "${WORK}/dr-seed" push -q "${WORK}/dr.git" main 2>/dev/null
DRC="${WORK}/dr-clone"
git clone -q "file://${WORK}/dr.git" "$DRC" 2>/dev/null
gitc "$DRC" checkout -q -b feature
gitc "$DRC" commit -q --allow-empty -m ahead
git -C "$DRC" branch -q -D main
check "control: the clone has origin/main and no local main" \
  "$(git -C "$DRC" rev-parse -q --verify refs/heads/main)$(git -C "$DRC" rev-parse -q --verify refs/remotes/origin/main >/dev/null && printf here)" "here"
check "only origin/main: a three-dot diff of a branch with commits ahead passes" \
  "$(dr_in "$DRC" 'git diff origin/main...HEAD')" "pass"
git -C "$DRC" checkout -q --no-track -b level origin/main
check "  a branch with none ahead is refused" "$(dr_in "$DRC" 'git diff origin/main...HEAD')" "BLOCK"
has   "  naming the base as it resolved" "$(cat "${WORK}/dr.err")" "no commits ahead of origin/main"

# The remote-tracking ref is read before the local branch: a stale local main would
# count origin/main's newer commits as this branch's own.
DRS="${WORK}/dr-stale"
fx_repo "${WORK}/dr-seed2" main '`main`'
gitc "${WORK}/dr-seed2" commit -q --allow-empty -m newer
git init -q --bare "${WORK}/dr2.git"
git -C "${WORK}/dr-seed2" push -q "${WORK}/dr2.git" main 2>/dev/null
git clone -q "file://${WORK}/dr2.git" "$DRS" 2>/dev/null
git -C "$DRS" checkout -q --no-track -b level origin/main
git -C "$DRS" update-ref refs/heads/main origin/main~1
check "control: the local main is one commit behind origin/main" \
  "$(git -C "$DRS" rev-list --count refs/heads/main..refs/remotes/origin/main)" "1"
check "a stale local main, a branch level with origin/main: refused" \
  "$(dr_in "$DRS" 'git diff origin/main...HEAD')" "BLOCK"
has   "  naming origin/main" "$(cat "${WORK}/dr.err")" "no commits ahead of origin/main"

DRK="${WORK}/dr-copy"
fx_repo "${WORK}/dr-wc" main '`main`'
gitc "${WORK}/dr-wc" checkout -q -b feature
gitc "${WORK}/dr-wc" commit -q --allow-empty -m ahead
git clone -q "${WORK}/dr-wc" "$DRK" 2>/dev/null
check "control: a clone of a working copy records that copy's branch" \
  "$(git -C "$DRK" symbolic-ref -q --short refs/remotes/origin/HEAD)" "origin/feature"
check "  there, the profile's main is the base: a branch ahead of it passes" \
  "$(dr_in "$DRK" 'git diff origin/main...HEAD')" "pass"

DRT="${WORK}/dr-trunk"
fx_repo "$DRT" trunk '`trunk`'
gitc "$DRT" checkout -q -b feature
gitc "$DRT" commit -q --allow-empty -m ahead
check "the profile names trunk and no main exists: a branch ahead of trunk passes" \
  "$(dr_in "$DRT" 'git diff trunk...HEAD')" "pass"
git -C "$DRT" checkout -q -b level trunk
check "  one level with trunk is refused" "$(dr_in "$DRT" 'git diff trunk...HEAD')" "BLOCK"

DRN="${WORK}/dr-none"
fx_repo "$DRN" trunk
check "a base that resolves nowhere: silent, never 'no commits ahead'" "$(dr_in "$DRN" 'git diff main...HEAD')" "pass"
check "  and says nothing" "$(cat "${WORK}/dr.err")" ""

DRU="${WORK}/dr-unborn"
fx_repo "$DRU" main '`main`'
git -C "$DRU" checkout -q --orphan fresh
check "a read of history that fails, on a branch with no commit: silent, never 'no commits ahead'" \
  "$(dr_in "$DRU" 'git diff main...HEAD')" "pass"
check "  and says nothing" "$(cat "${WORK}/dr.err")" ""

printf '\n== a command neither hook judges reads no default branch ==\n'
# Both hooks run on every Bash call. A plugin root whose reader is a stub leaving
# a marker, and a git on PATH logging each call, show whether the profile reader
# ran and whether the remote record was read.
STUB="${WORK}/stub-root"
mkdir -p "${STUB}/hooks/lib" "${WORK}/shim"
cp "${ROOT}/hooks/lib/harness-managed.sh" "${STUB}/hooks/lib/"
printf '#!/bin/sh\n: > "$0.ran"\n' > "${STUB}/hooks/lib/default-branch.sh"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$0.log"\nexec '"'%s'"' "$@"\n' "$(command -v git)" > "${WORK}/shim/git"
chmod +x "${STUB}/hooks/lib/default-branch.sh" "${WORK}/shim/git"
stub_in(){ # <hook command> <dir> <command>
  rm -f "${STUB}/hooks/lib/default-branch.sh.ran" "${WORK}/shim/git.log"
  jq -nc --arg c "$3" '{tool_input:{command:$c}}' > "${WORK}/stub.json"
  ( cd "$2" && PATH="${WORK}/shim:${PATH}" CLAUDE_PLUGIN_ROOT="$STUB" CLAUDE_PROJECT_DIR="$2" bash -c "$1" ) \
    < "${WORK}/stub.json" > "${WORK}/stub.out" 2> "${WORK}/stub.err"
}
reads(){ # -> what the last stub_in read: reader, record, reader+record or none
  r=; [ -e "${STUB}/hooks/lib/default-branch.sh.ran" ] && r=reader
  grep -q 'symbolic-ref' "${WORK}/shim/git.log" 2>/dev/null && r="${r:+${r}+}record"
  printf '%s' "${r:-none}"
}
stub_in "$BP_CMD" "$BPN" 'ls'
check "branch protection on [ls]: no reader run, no remote record read" "$(reads)" "none"
stub_in "$BP_CMD" "$BPN" 'git commit -m x'
check "  control: on a commit it reads both" "$(reads)" "reader+record"
stub_in "$DR_CMD" "$BPN" 'ls'
check "the diff-range guard on [ls]: no reader run, no remote record read" "$(reads)" "none"
stub_in "$DR_CMD" "$BPN" 'git diff main...HEAD'
check "  control: on a three-dot diff it reads both" "$(reads)" "reader+record"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
