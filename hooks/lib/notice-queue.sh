#!/usr/bin/env bash
# Notices kept for an agent's next tool call. GH-197.
#
# SOURCED, NEVER EXECUTED. A hook that exits 0 reaches the model only through
# the ONE JSON object it prints on stdout -- Claude Code discards its stderr --
# and some messages arise where no field of that object can carry them: a Stop
# hook's additionalContext CONTINUES the turn and its systemMessage reaches the
# person alone, and the ledger alarm can arise inside a hook whose stdout is
# already another hook's protocol. So the text is queued here, and
# loop-index.sh, which runs before every tool call, hands it to the agent as
# additionalContext.
#
# THE QUEUE LIVES IN THE SYSTEM TEMP DIR, beside ledger-write.sh's
# once-per-session marker and for the same reason: one of its senders is the
# report that the ledger directory cannot be written.
#
# ONE FILE PER NOTICE, so two writers never interleave. It is written under a
# dot name and renamed into place, so a reader never sees half of one. It is
# TAKEN by renaming it to a dot name of the taker's own: parallel PreToolUse
# hooks are the normal case, a rename is atomic, and only one of two racing
# takers can win it -- so a notice is delivered once and never twice.
#
# The name orders the notices: seconds, process id, then a per-process sequence,
# so one hook's notices keep the order it queued them in. Its suffix says who
# sees it on delivery: `.person` -- the agent AND the person -- or `.agent`.
#
# A DIRECTORY THAT IS NOT OUR OWN IS NEITHER WRITTEN NOR READ. On a shared temp
# dir another account could create a session's directory first and put text
# into an agent's context; a symlink is the same attack with no second account.

_HN_SEQ=0

# Sets _HN_SESS and _HN_DIR for a session id and an agent key. Both arrive from
# hook payloads, so neither is trusted to be a filename: anything outside the
# safe set becomes `_`, and both parts carry a prefix, so `..` stays a name. Pure
# parameter expansion, because the deliverer runs this before every tool call.
_harness_notice_path() { # <session_id> <agent_key>
  local s a
  s="${1//[^A-Za-z0-9._-]/_}"; [ -n "$s" ] || s=unknown
  a="${2//[^A-Za-z0-9._-]/_}"; [ -n "$a" ] || a=main
  _HN_SESS="${TMPDIR:-/tmp}"; _HN_SESS="${_HN_SESS%/}/harness-notices-${s}"
  _HN_DIR="${_HN_SESS}/agent-${a}"
}

# True when both directories exist, are ours and are not symlinks.
_harness_notice_owned() {
  [ -d "$_HN_DIR" ] && [ -O "$_HN_DIR" ] && [ ! -L "$_HN_DIR" ] \
    && [ -O "$_HN_SESS" ] && [ ! -L "$_HN_SESS" ]
}

# Queue one notice.
#   harness_notice_queue <session_id> <agent_key> <person|agent> <text>
# Always returns 0 and prints nothing: a failure costs the notice, never the
# hook that sent it.
harness_notice_queue() {
  local name tmpf
  [ -n "${4:-}" ] || return 0
  case "${3:-}" in person|agent) ;; *) return 0 ;; esac
  _harness_notice_path "$1" "$2"
  ( umask 077; mkdir -p "$_HN_DIR" ) 2>/dev/null
  _harness_notice_owned || return 0
  _HN_SEQ=$((_HN_SEQ + 1))
  name=$(printf '%s-%010d-%06d-%05d' "$(date +%s 2>/dev/null)" "$$" "$_HN_SEQ" "$RANDOM")
  tmpf="${_HN_DIR}/.${name}"
  { printf '%s' "$4" > "$tmpf"; } 2>/dev/null \
    && mv -f "$tmpf" "${_HN_DIR}/${name}.$3" 2>/dev/null
  rm -f "$tmpf" 2>/dev/null
  return 0
}

# Take every notice queued for one agent of one session, oldest first.
#   harness_notice_take <session_id> <agent_key>
# Sets HARNESS_NOTICE_AGENT (every notice, a blank line between them) and
# HARNESS_NOTICE_PERSON (the `.person` ones alone). Call it BARE: inside $(...)
# it runs in a subshell and both globals are discarded with it. Returns 0.
harness_notice_take() {
  local f mine text
  HARNESS_NOTICE_AGENT=""; HARNESS_NOTICE_PERSON=""
  _harness_notice_path "$1" "$2"
  [ -d "$_HN_DIR" ] || return 0
  _harness_notice_owned || return 0
  for f in "$_HN_DIR"/*; do
    case "$f" in *.person|*.agent) ;; *) continue ;; esac
    mine="${_HN_DIR}/.taken-$$-${f##*/}"
    mv "$f" "$mine" 2>/dev/null || continue      # another hook took it first
    text=$(cat "$mine" 2>/dev/null)
    rm -f "$mine" 2>/dev/null
    [ -n "$text" ] || continue
    HARNESS_NOTICE_AGENT="${HARNESS_NOTICE_AGENT:+${HARNESS_NOTICE_AGENT}

}${text}"
    case "$f" in
      *.person) HARNESS_NOTICE_PERSON="${HARNESS_NOTICE_PERSON:+${HARNESS_NOTICE_PERSON}

}${text}" ;;
    esac
  done
  return 0
}
