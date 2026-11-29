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
# heading to the next heading of level one or two outside a fence. A fence opens
# on three or more backticks or tildes and closes only on a run of the same
# character at least as long with nothing but blanks after it, so a line such as
# ```bash inside a fence does not close it. A trailing CR is dropped first, so a
# CRLF profile reads as its LF twin.
name=$(LC_ALL=C awk '
  function fence(s,   c, k) {
    bare = 0
    sub(/^[ \t]*/, "", s)
    c = substr(s, 1, 1)
    if (c != "`" && c != "~") return ""
    for (k = 1; substr(s, k + 1, 1) == c; k++) ;
    if (k < 3) return ""
    bare = (substr(s, k + 1) ~ /^[ \t]*$/)
    return substr(s, 1, k)
  }
  { sub(/\r$/, ""); r = fence($0) }
  f { if (r != "" && bare && substr(r, 1, 1) == fc && length(r) >= fl) f = 0; next }
  r != "" { f = 1; fc = substr(r, 1, 1); fl = length(r); next }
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
