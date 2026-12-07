#!/usr/bin/env bash
#
# A shallow clone is made over file://, the one local transport that honours
# --depth, so no leg touches the network.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
FH="${HERE}/full-history.sh"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
same() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case $2 in *"$3"*) ok "$1" ;; *) bad "$1 (no [$3] in: $2)" ;; esac; }
hasnt() { case $2 in *"$3"*) bad "$1 (found [$3] in: $2)" ;; *) ok "$1" ;; esac; }

command -v git >/dev/null 2>&1 || { printf 'cannot run: git absent\n' >&2; exit 2; }

D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
D=$(cd -- "$D" && pwd -P)

run() { OUT=$(bash "$FH" "$@" 2>&1); RC=$?; }
passes() {
  same "$1 -> exit 0" "$RC" 0
  same "  silently" "$OUT" ""
}
refused() {
  same "$1 -> exit 2" "$RC" 2
  same "  in one line" "$(printf '%s\n' "$OUT" | awk 'END { print NR }')" 1
}
snap() { git -C "$1" for-each-ref; cat "$1/.git/shallow" 2>/dev/null; (cd "$1/.git" && find . | LC_ALL=C sort); }

F="$D/full"
mkdir -p "$F/sub"
git -C "$F" init -q
git -C "$F" config user.email t@t
git -C "$F" config user.name t
for n in 1 2 3; do
  printf '%s\n' "$n" > "$F/sub/f"
  git -C "$F" add sub/f
  git -C "$F" commit -q -m "c$n"
done
S="$D/shallow"
git clone -q --depth 1 "file://$F" "$S" 2>/dev/null
[ "$(git -C "$S" rev-parse --is-shallow-repository)" = true ] \
  || { printf 'cannot run: the fixture clone is not shallow\n' >&2; exit 2; }

printf '\n== full history ==\n'
run "$F"; passes "the repository's top"
run "$F/sub/f"; passes "a file inside it"
run "$F/sub"; passes "a folder inside it"

printf '\n== a shallow clone ==\n'
BEFORE=$(snap "$S")
run "$S"; refused "the clone's top"
has  "  saying it is shallow" "$OUT" "${S} is a shallow clone"
has  "  that history beyond its depth is not here" "$OUT" "history beyond its depth is not here"
has  "  naming the fetch of full history" "$OUT" "git fetch --unshallow"
run "$S/sub/f"; refused "a file inside it"
has  "  naming the clone, not the file" "$OUT" "${S} is a shallow clone"
same "  and nothing was fetched" "$(snap "$S")" "$BEFORE"

printf '\n== the target is judged, never the script'"'"'s own place nor the working folder ==\n'
mkdir -p "$S/plugin" "$D/nogit"
cp "$FH" "$S/plugin/"
cp "$FH" "$D/nogit/"
OUT=$(bash "$S/plugin/full-history.sh" "$F" 2>&1); RC=$?
passes "a copy inside a shallow clone, on a full project"
OUT=$(bash "$D/nogit/full-history.sh" "$F" 2>&1); RC=$?
passes "a copy with no history of its own, on a full project"
OUT=$(bash "$D/nogit/full-history.sh" "$S" 2>&1); RC=$?
refused "a copy with no history of its own, on a shallow project"
has  "  as the shallow refusal" "$OUT" "is a shallow clone"
OUT=$(cd "$S" && bash "$FH" "$F" 2>&1); RC=$?
passes "run from inside a shallow clone, on a full project"
OUT=$(cd "$F" && bash "$FH" "$S" 2>&1); RC=$?
refused "run from inside a full project, on a shallow clone"

printf '\n== version control cannot say ==\n'
run "$D/nogit"; refused "a folder outside any work tree"
hasnt "  is not called shallow" "$OUT" "is a shallow clone"
has  "  says why it cannot say" "$OUT" "not inside a git work tree"
run "$D/no-such-path"; refused "a path that does not exist"
run; refused "no argument"
run "$F" "$S"; refused "two arguments"
EMPTY="$D/empty"; mkdir -p "$EMPTY"
OUT=$(PATH="$EMPTY" "$(command -v bash)" "$FH" "$F" 2>&1); RC=$?
refused "no git on PATH"
FAKE="$D/fakebin"; mkdir -p "$FAKE"
REALGIT=$(command -v git)
cat > "$FAKE/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  case \$a in --is-shallow-repository) printf '%s\n' "\$a"; exit 0 ;; esac
done
exec "$REALGIT" "\$@"
EOF
chmod +x "$FAKE/git"
OUT=$(PATH="$FAKE:$PATH" bash "$FH" "$F" 2>&1); RC=$?
refused "a git that prints the question back"
has  "  saying it cannot say" "$OUT" "cannot say"
cat > "$FAKE/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  case \$a in --is-shallow-repository) exit 128 ;; esac
done
exec "$REALGIT" "\$@"
EOF
OUT=$(PATH="$FAKE:$PATH" bash "$FH" "$F" 2>&1); RC=$?
refused "a git that fails to answer"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
