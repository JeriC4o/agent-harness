#!/usr/bin/env bash
#
# check-repl-pin.sh takes its root from its own location, so each fixture is a
# repository carrying its own copy of the gate and its two helpers, invoked by
# path so the execute bit is exercised as shipped.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- expected [$3] in [$2]" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1 -- did not expect [$3] in [$2]" ;; *) ok "$1" ;; esac; }

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
R="${W}/r"
SUM=$(printf 'a%.0s' $(seq 64))

g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }
run() { OUT=$("${R}/scripts/check-repl-pin.sh" 2>&1); RC=$?; }
pin() { # <commit> [overrides as KEY=value lines]
  {
    printf '# the build launch.sh downloads\nREPL_VERSION=1.2.3\n'
    printf 'REPL_RELEASE_URL=https://example.invalid/releases/download/repl-v1.2.3\n'
    printf 'REPL_SHA256_DARWIN_ARM64=%s\nREPL_SHA256_DARWIN_X64=%s\nREPL_SHA256_LINUX_X64=%s\nREPL_SHA256_LINUX_ARM64=%s\n' \
      "$SUM" "$SUM" "$SUM" "$SUM"
    printf 'REPL_COMMIT=%s\n' "$1"
    shift
    [ $# -eq 0 ] || printf '%s\n' "$@"
  } > "${R}/repl/release.pin"
}

git init -q -b main "$R"
mkdir -p "${R}/scripts" "${R}/repl/server/src" "${R}/repl/checks"
cp "${HERE}/check-repl-pin.sh" "${HERE}/full-history.sh" "${HERE}/ref-current.sh" "${R}/scripts/"
chmod +x "${R}/scripts/check-repl-pin.sh" "${R}/scripts/ref-current.sh"
printf '[package]\nname = "x"\nversion = "1.2.3"\n\n[dependencies]\nserde = { version = "9.9.9" }\n' > "${R}/repl/server/Cargo.toml"
printf 'fn main() {}\n' > "${R}/repl/server/src/main.rs"
printf '#!/bin/sh\n' > "${R}/repl/launch.sh"
printf 'print()\n' > "${R}/repl/checks/smoke.py"
printf 'repl/server/target/\n' > "${R}/.gitignore"
g add -A; g commit -qm sources
BUILT=$(git -C "$R" rev-parse HEAD)

printf '\n== a pin naming the commit the sources are at ==\n'
pin "$BUILT"
run
check "clean -> 0" "$RC" "0"
has "  the verdict line carries the counts" "$OUT" "clean -- version 1.2.3, 4 of 4 checksums, commit ${BUILT}, 3 files compared (3 at the commit, 3 here)"
mkdir -p "${R}/repl/server/target"; printf 'built\n' > "${R}/repl/server/target/out"
run
check "an ignored build output under repl/server/ is not compared" "$RC" "0"
printf 'print(1)\n' > "${R}/repl/checks/smoke.py"
run
check "an edited release check outside the compared set needs no new pin" "$RC" "0"
g checkout -q -- repl/checks/smoke.py
pin "$BUILT" "REPL_VERSION=9.9.9" "REPL_VERSION=1.2.3"
run
check "a key given twice is read as its last value" "$RC" "0"

printf '\n== the pin itself ==\n'
pin "$BUILT" "REPL_VERSION=1.2.4"
run
check "a version unequal to Cargo.toml's -> 1" "$RC" "1"
has "  and both versions are named" "$OUT" "pins version 1.2.4, but repl/server/Cargo.toml says 1.2.3"
hasnt "  a version in another section of Cargo.toml is not read" "$OUT" "9.9.9"
pin "$BUILT" "REPL_RELEASE_URL=https://example.invalid/releases/download/repl-v1.2.2"
run
check "an address not ending in repl-v<version> -> 1" "$RC" "1"
has "  and it is named" "$OUT" "does not end in repl-v1.2.3"
pin "$BUILT" "REPL_SHA256_LINUX_ARM64="
run
check "a missing checksum -> 1" "$RC" "1"
has "  it is named" "$OUT" "pins no REPL_SHA256_LINUX_ARM64"
has "  and counted" "$OUT" "3 of 4 checksums"
pin "$BUILT" "REPL_SHA256_DARWIN_X64=${SUM:0:63}"
run
check "a checksum of 63 digits -> 1" "$RC" "1"
has "  it is named" "$OUT" "REPL_SHA256_DARWIN_X64"
pin "$BUILT" "REPL_SHA256_DARWIN_ARM64=${SUM:0:63}G"
run
check "a checksum with a character that is not hex -> 1" "$RC" "1"
pin "$BUILT" "REPL_COMMIT="
run
check "no commit -> 1" "$RC" "1"
has "  it is named" "$OUT" "pins no REPL_COMMIT"
pin "$BUILT" "REPL_COMMIT=${BUILT:0:12}"
run
check "a short commit id -> 1" "$RC" "1"
has "  it is named" "$OUT" "is not a full commit id"
pin "$BUILT" "REPL_VERSION=\$(touch ${W}/sourced)"
run
check "a pin line that would run something if sourced -> 1" "$RC" "1"
check "  and nothing in it ran" "$([ -e "${W}/sourced" ] && echo ran || echo not-run)" "not-run"
pin "$BUILT"
printf 'REPL_VERSION=1.2.3\r\n' >> "${R}/repl/release.pin"
run
check "a line ending in CRLF reads as its value" "$RC" "0"

printf '\n== the sources against the pinned commit ==\n'
pin "$BUILT"
printf 'fn main() { }\n' > "${R}/repl/server/src/main.rs"
run
check "an edited server source -> 1" "$RC" "1"
has "  it is named" "$OUT" "repl/server/src/main.rs differs from the pinned commit"
g checkout -q -- repl/server/src/main.rs
printf '#!/bin/sh\nexit 0\n' > "${R}/repl/launch.sh"
run
check "an edited launcher -> 1" "$RC" "1"
has "  it is named" "$OUT" "repl/launch.sh differs from the pinned commit"
g checkout -q -- repl/launch.sh
printf 'mod x;\n' > "${R}/repl/server/src/x.rs"
run
check "a new untracked source -> 1" "$RC" "1"
has "  it is named" "$OUT" "repl/server/src/x.rs is not in the pinned commit"
has "  and counted" "$OUT" "4 files compared (3 at the commit, 4 here)"
rm "${R}/repl/server/src/x.rs"
rm "${R}/repl/server/src/main.rs"
run
check "a source deleted here -> 1" "$RC" "1"
has "  it is named" "$OUT" "repl/server/src/main.rs is in the pinned commit"
g checkout -q -- repl/server/src/main.rs
printf 'fn main() { }\n' > "${R}/repl/server/src/main.rs"
g commit -qam later
run
check "a source committed after the pinned commit -> 1" "$RC" "1"
has "  it is named" "$OUT" "repl/server/src/main.rs differs"
pin "$(git -C "$R" rev-parse HEAD)"
run
check "  and a pin naming the later commit is clean" "$RC" "0"

printf '\n== could not run is not a pass ==\n'
pin "$(printf 'b%.0s' $(seq 40))"
run
check "a pinned commit the clone lacks -> 2" "$RC" "2"
has "  the fetch is named" "$OUT" "git fetch"
pin "$BUILT"
mv "${R}/repl/release.pin" "${W}/pin"
run
check "no pin -> 2" "$RC" "2"
mv "${W}/pin" "${R}/repl/release.pin"
printf '[package]\nname = "x"\n' > "${R}/repl/server/Cargo.toml"
run
check "a Cargo.toml with no version -> 2" "$RC" "2"
g checkout -q -- repl/server/Cargo.toml
git clone -q --depth 1 "file://${R}" "${W}/shallow" 2>/dev/null
cp "${R}/repl/release.pin" "${W}/shallow/repl/release.pin"
OUT=$("${W}/shallow/scripts/check-repl-pin.sh" 2>&1); RC=$?
check "a shallow clone -> 2" "$RC" "2"
has "  and the unshallowing is named" "$OUT" "git fetch --unshallow"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
