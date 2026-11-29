#!/usr/bin/env bash
#
# The name avoids `check`, `test`, `lint` and `verify` on purpose: the
# result-masking hook and the gate record key on those words anywhere in a
# script's path, and this script is a precondition of other reads rather than a
# gate. For the same reason it never exits 1, the findings code: a shallow clone
# is no finding about the project, only a clone that cannot answer.
#
# The repository judged is the one holding the path given, never the one this
# script sits in: a consuming project runs it from the plugin's installed copy,
# which has no history of its own.

set -uo pipefail

cannot() { printf '%s\n' "$1"; exit 2; }

[ $# -eq 1 ] && [ -n "$1" ] || cannot 'usage: full-history.sh <path>'
command -v git >/dev/null 2>&1 || cannot 'git is not on PATH, so whether the clone is shallow cannot be said'

target=$1
if [ -d "$target" ]; then
  dir=$target
elif [ -e "$target" ]; then
  case $target in */*) dir=${target%/*}; dir=${dir:-/} ;; *) dir=. ;; esac
else
  cannot "no such file or folder: ${target}"
fi

top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) \
  || cannot "${target} is not inside a git work tree, so whether its clone is shallow cannot be said"
answer=$(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null) \
  || cannot "git cannot say whether ${top} is a shallow clone"
case $answer in
  false) exit 0 ;;
  true) cannot "${top} is a shallow clone: history beyond its depth is not here, so no read of history can answer -- run: git fetch --unshallow (in ${top}), then the command again" ;;
  *) cannot "this git cannot say whether ${top} is a shallow clone: it answered '${answer}'" ;;
esac
