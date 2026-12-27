#!/bin/sh
# The plugin's two ways into the REPL server:
#
#   launch.sh            starts the server; the plugin's MCP command.
#   launch.sh --prepare  run when a session starts: makes sure the build is
#                        here and complete, and prints a message for the
#                        person and the model when not. Prints nothing when
#                        all is in place, and always exits 0.
#
# HARNESS_REPL_OFF=1 switches the REPL off: read before anything is looked up,
# created or fetched, the server then answers with no tools and no text, and
# the session-start script prints nothing.
#
# On first use the build release.pin pins is downloaded, its SHA-256 checked
# before it is unpacked, and kept in the plugin's data folder. Claude Code
# starts the server and the session-start script at the same moment, so a
# lock lets one of them download while the other waits.
#
# The server never fails to start, because Claude Code would not start it
# again for 15 minutes. When the build cannot be had, a stand-in answers with
# no tools and the reason, and the next session tries again.
set -eu

mode=serve
if [ "${1:-}" = --prepare ]; then
  mode=prepare
  shift
fi

switch_off="To switch the REPL off, set HARNESS_REPL_OFF to 1 in the env section of Claude Code's settings (~/.claude/settings.json, or .claude/settings.json in the project)."

# One line of text as the inside of a JSON string.
json_text() {
  printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Answers MCP requests with no tools until stdin closes; with a reason, the
# initialize answer carries it as instructions.
serve_without() {
  extra=''
  [ -z "$1" ] || extra=",\"instructions\":\"$(json_text "The REPL is not available in this session: $1. $switch_off")\""
  while IFS= read -r line || [ -n "$line" ]; do
    id=$(printf '%s\n' "$line" | sed -n -E 's/.*"id"[[:space:]]*:[[:space:]]*("[^"]*"|[0-9]+).*/\1/p')
    [ -n "$id" ] || continue # a notification
    method=$(printf '%s\n' "$line" | sed -n -E 's/.*"method"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p')
    case $method in
      initialize)
        pv=$(printf '%s\n' "$line" | sed -n -E 's/.*"protocolVersion"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p')
        printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"%s","capabilities":{"tools":{"listChanged":false}},"serverInfo":{"name":"harness-repl","version":"unavailable"}%s}}\n' \
          "$id" "${pv:-2025-06-18}" "$extra"
        ;;
      ping) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
      tools/list) printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[]}}\n' "$id" ;;
      *) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"method not found: %s"}}\n' "$id" "$(json_text "$method")" ;;
    esac
  done
}

if [ "${HARNESS_REPL_OFF:-}" = 1 ]; then
  [ "$mode" = serve ] || exit 0
  serve_without ''
  exit 0
fi

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/release.pin"

now() { date +%s; }
started=$(now)
# The server has to answer within Claude Code's start limit, 30 s unless
# MCP_TIMEOUT raises it. The session-start script may take longer: the first
# prompt waits for it.
if [ "$mode" = serve ]; then
  budget=${REPL_SERVE_DOWNLOAD_LIMIT:-20}
else
  budget=80
fi

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) plat=darwin-arm64 sum=${REPL_SHA256_DARWIN_ARM64:-} ;;
  Darwin-x86_64) plat=darwin-x64 sum=${REPL_SHA256_DARWIN_X64:-} ;;
  Linux-x86_64) plat=linux-x64 sum=${REPL_SHA256_LINUX_X64:-} ;;
  Linux-aarch64 | Linux-arm64) plat=linux-arm64 sum=${REPL_SHA256_LINUX_ARM64:-} ;;
  *) plat='' sum='' ;;
esac

name="harness-repl-$REPL_VERSION-$plat"
cache="${CLAUDE_PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/harness}/repl"
dir="$cache/$name"
lock="$cache/.lock-$name"
# Holds the time a server started without the build, so a session-start
# script that downloads it a moment later can say that this session's server
# needs reconnecting.
served_without="$cache/.served-without-$name"

reason=''
fetched=0
tmp=''

drop_download() {
  [ -z "$tmp" ] || rm -rf "$tmp" 2>/dev/null || true
  rm -rf "$lock" 2>/dev/null || true
  tmp=''
  trap - EXIT
}

# Downloads the build unless it is here, or waits for the start that is
# downloading it. Returns 0 when the build is here; otherwise 1 with $reason.
ensure_build() {
  [ -x "$dir/harness-repl" ] && return 0
  if [ -z "$plat" ]; then
    reason="there is no build for $(uname -s) $(uname -m) yet"
    return 1
  fi
  if [ -z "$sum" ]; then
    reason="release.pin pins no SHA-256 for $plat"
    return 1
  fi
  if ! mkdir -p "$cache" 2>/dev/null; then
    reason="could not create $cache"
    return 1
  fi
  until mkdir "$lock" 2>/dev/null; do
    [ -x "$dir/harness-repl" ] && return 0
    holder=$(cat "$lock/pid" 2>/dev/null || true)
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
      rm -rf "$lock" 2>/dev/null || true # its holder is gone
      continue
    fi
    if [ -z "$holder" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
      rm -rf "$lock" 2>/dev/null || true # left by a start that died before writing its pid
      continue
    fi
    if [ $(($(now) - started)) -ge "$budget" ]; then
      reason="another start was still downloading $name after ${budget}s"
      return 1
    fi
    sleep 0.2
  done
  echo $$ >"$lock/pid" 2>/dev/null || true
  trap drop_download EXIT
  if [ -x "$dir/harness-repl" ]; then
    drop_download
    return 0
  fi
  if ! tmp=$(mktemp -d "$cache/.download.XXXXXX" 2>/dev/null); then
    tmp=''
    reason="could not create a download folder in $cache"
    drop_download
    return 1
  fi
  url="${REPL_RELEASE_BASE:-$REPL_RELEASE_URL}/$name.tar.gz"
  left=$((budget - ($(now) - started)))
  [ "$left" -ge 5 ] || left=5
  if command -v curl >/dev/null 2>&1; then
    if ! said=$(curl -fsSL --connect-timeout 10 --max-time "$left" -o "$tmp/build.tar.gz" "$url" 2>&1); then
      reason="could not download $url: $said"
      drop_download
      return 1
    fi
  elif command -v wget >/dev/null 2>&1; then
    if ! said=$(wget -q -T "$left" -O "$tmp/build.tar.gz" "$url" 2>&1); then
      reason="could not download $url: ${said:-wget failed}"
      drop_download
      return 1
    fi
  else
    reason="neither curl nor wget is installed, so the build cannot be downloaded"
    drop_download
    return 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$tmp/build.tar.gz")
  else
    got=$(shasum -a 256 "$tmp/build.tar.gz")
  fi
  got=${got%% *}
  if [ "$got" != "$sum" ]; then
    reason="$url has SHA-256 $got, but release.pin pins $sum, so it was not used"
    drop_download
    return 1
  fi
  if ! tar -xzf "$tmp/build.tar.gz" -C "$tmp"; then
    reason="could not unpack $url"
    drop_download
    return 1
  fi
  # A start that took the lock over from one that looked dead may have
  # unpacked the same build meanwhile; either copy is the pinned one.
  if ! mv "$tmp/$name" "$dir" 2>/dev/null && [ ! -x "$dir/harness-repl" ]; then
    reason="$url did not unpack to $name/harness-repl"
    drop_download
    return 1
  fi
  fetched=1
  drop_download
  return 0
}

if [ "$mode" = serve ]; then
  if ensure_build; then
    exec "$dir/harness-repl" "$@"
  fi
  echo "harness-repl: $reason" >&2
  echo "$started" >"$served_without" 2>/dev/null || true
  serve_without "$reason"
  exit 0
fi

# --prepare: say nothing when all is in place.
person=''
model=''
off() {
  person="The harness plugin's REPL is not available in this session: $1. $switch_off"
  model="The plugin's REPL tool is not available in this session: $1. When a step would use it, tell the person so, then use the shell. $switch_off"
}
if ensure_build; then
  if ! said=$("$dir/harness-repl" --check </dev/null 2>&1); then
    off "$said"
  # Claude Code starts this session's server a moment before this script.
  elif [ "$fetched" = 1 ] && t=$(cat "$served_without" 2>/dev/null) && [ "$t" -ge $((started - 2)) ] 2>/dev/null; then
    rm -f "$served_without" 2>/dev/null || true
    person="The REPL server started before its download finished, so it runs without the REPL in this session: reconnect it from /mcp, or start a new session. $switch_off"
    model="The plugin's REPL tool is missing in this session until the person reconnects the server from /mcp. $switch_off"
  fi
else
  off "$reason. The next session tries again"
fi
[ -n "$person$model" ] || exit 0
printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' \
  "$(json_text "$person")" "$(json_text "$model")"
exit 0
