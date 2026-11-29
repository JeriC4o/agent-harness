#!/usr/bin/env bash
#
# Exit 0 whatever it finds, printing the name or nothing: every caller reads
# empty output as the profile naming no default branch, and a hook must not fail
# on a profile it cannot read. A value that is no branch name, or that git would
# take for an option, prints nothing, because each caller hands the name to git.

set -u

top=$(git -C "${1:-.}" rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -r "${top}/AGENTS.md" ] || exit 0
# Only the row in the § VCS table counts: the section runs from its `## VCS`
# heading to the next heading of level one or two.
name=$(LC_ALL=C awk '
  /^[ \t]*```/ { f = !f; next }
  f { next }
  /^##?[ \t]/ { v = ($0 ~ /^##[ \t]+VCS[ \t]*$/); next }
  v && /^[ \t]*\|[ \t]*Default branch[ \t]*\|/ {
    s = $0
    sub(/^[ \t]*\|[ \t]*Default branch[ \t]*\|/, "", s)
    sub(/\|.*/, "", s)
    if (match(s, /`[^`]*`/)) print substr(s, RSTART + 1, RLENGTH - 2)
    exit
  }' "${top}/AGENTS.md" 2>/dev/null) || exit 0
case $name in ''|%*%|-*) exit 0 ;; esac
git check-ref-format "refs/heads/${name}" 2>/dev/null || exit 0
printf '%s\n' "$name"
