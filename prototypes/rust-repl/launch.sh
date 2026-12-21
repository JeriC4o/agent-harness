#!/bin/sh
# Starts the REPL server for the plugin. On first use it downloads the build
# release.pin pins, checks its SHA-256 before unpacking, and keeps it in the
# plugin's data folder; later starts only exec it. Exits 2 with a reason on
# stderr when there is no build for this machine or the download is not the
# pinned one.
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/release.pin"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) plat=darwin-arm64 sum=${REPL_SHA256_DARWIN_ARM64:-} ;;
  Darwin-x86_64) plat=darwin-x64 sum=${REPL_SHA256_DARWIN_X64:-} ;;
  Linux-x86_64) plat=linux-x64 sum=${REPL_SHA256_LINUX_X64:-} ;;
  Linux-aarch64 | Linux-arm64) plat=linux-arm64 sum=${REPL_SHA256_LINUX_ARM64:-} ;;
  *)
    echo "harness-repl: no build for $(uname -s) $(uname -m) yet" >&2
    exit 2
    ;;
esac

name="harness-repl-$REPL_VERSION-$plat"
cache="${CLAUDE_PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/harness}/repl"
dir="$cache/$name"

if [ ! -x "$dir/harness-repl" ]; then
  if [ -z "$sum" ]; then
    echo "harness-repl: release.pin pins no SHA-256 for $plat" >&2
    exit 2
  fi
  mkdir -p "$cache"
  tmp=$(mktemp -d "$cache/.download.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  base="${REPL_RELEASE_BASE:-$REPL_RELEASE_URL}"
  if command -v curl >/dev/null 2>&1; then
    fetched() { curl -fsSL --retry 2 --connect-timeout 10 --max-time 120 -o "$1" "$2"; }
  elif command -v wget >/dev/null 2>&1; then
    fetched() { wget -q -T 60 -O "$1" "$2"; }
  else
    echo "harness-repl: neither curl nor wget is installed, so the server cannot be downloaded" >&2
    exit 2
  fi
  if ! fetched "$tmp/build.tar.gz" "$base/$name.tar.gz"; then
    echo "harness-repl: could not download $base/$name.tar.gz" >&2
    exit 2
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$tmp/build.tar.gz")
  else
    got=$(shasum -a 256 "$tmp/build.tar.gz")
  fi
  got=${got%% *}
  if [ "$got" != "$sum" ]; then
    echo "harness-repl: $name.tar.gz has SHA-256 $got, release.pin pins $sum; not used" >&2
    exit 2
  fi
  tar -xzf "$tmp/build.tar.gz" -C "$tmp"
  # Another start may have unpacked the same build meanwhile; either copy is the pinned one.
  mv "$tmp/$name" "$dir" 2>/dev/null || [ -x "$dir/harness-repl" ]
  rm -rf "$tmp"
  trap - EXIT
fi

exec "$dir/harness-repl" "$@"
