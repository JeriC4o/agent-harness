#!/usr/bin/env bash
#
# Does repl/release.pin name the build made from the REPL's sources as they
# stand here?
#
# Run: bash scripts/check-repl-pin.sh
# Exit: 0 clean, 1 findings, 2 could not run -- a shallow clone, a pinned commit
#       the clone lacks, no pin or no Cargo.toml to read, or a read that failed
#       -- which is NOT a pass.
#
# The pin is read as text and never sourced, so nothing in it runs here.
#
# The compared set is every file under repl/server/ and repl/launch.sh, tracked
# or untracked and not ignored, against the same paths in the pinned commit: a
# change to either reaches a user only through a new build and a new pin. The
# release pipeline's own checks under repl/checks/ are outside it, so editing a
# check needs no release.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(cd -- "${HERE}/.." && pwd)
PIN=repl/release.pin
CARGO=repl/server/Cargo.toml
COMPARED=(repl/server repl/launch.sh)
PLATFORMS=(DARWIN_ARM64 DARWIN_X64 LINUX_X64 LINUX_ARM64)

cannot() { printf 'check-repl-pin: could not run: %s\n' "$1" >&2; exit 2; }
FINDINGS=0
finding() { FINDINGS=$((FINDINGS+1)); printf 'check-repl-pin: %s\n' "$1"; }

cd "$ROOT" || cannot "cannot enter ${ROOT}"
command -v git >/dev/null 2>&1 || cannot 'git is not on PATH'
git rev-parse --git-dir >/dev/null 2>&1 || cannot "${ROOT} is not a git repository"
why=$(bash "${HERE}/full-history.sh" "$ROOT" 2>&1) || cannot "${why:-full-history.sh failed and gave no reason}"
[ -r "$PIN" ] || cannot "${PIN} is missing or unreadable"
[ -r "$CARGO" ] || cannot "${CARGO} is missing or unreadable"
T=$(mktemp -d) || cannot 'mktemp -d failed'
trap 'rm -rf "$T"' EXIT

# The last KEY=value line wins, as it would for the launcher, which sources the pin.
pin_value() {
  awk -v k="$1" '{ sub(/\r$/, "") } index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { print v }' "$PIN"
}

version=$(awk '
  { sub(/\r$/, "") }
  /^[[:space:]]*\[/ { in_package = ($0 ~ /^[[:space:]]*\[package\][[:space:]]*(#.*)?$/); next }
  in_package && /^[[:space:]]*version[[:space:]]*=/ {
    sub(/^[^=]*=[[:space:]]*"/, ""); sub(/".*$/, ""); print; exit
  }' "$CARGO")
[ -n "$version" ] || cannot "${CARGO} carries no version in its [package] section"

pinned=$(pin_value REPL_VERSION)
if [ -z "$pinned" ]; then finding "${PIN} pins no REPL_VERSION; ${CARGO} says ${version}"
elif [ "$pinned" != "$version" ]; then finding "${PIN} pins version ${pinned}, but ${CARGO} says ${version}"
fi

address=$(pin_value REPL_RELEASE_URL)
case $address in
  */"repl-v${version}") ;;
  *) finding "${PIN}'s REPL_RELEASE_URL [${address}] does not end in repl-v${version}" ;;
esac

sums=0
for p in "${PLATFORMS[@]}"; do
  sum=$(pin_value "REPL_SHA256_${p}")
  if [[ $sum =~ ^[0-9a-f]{64}$ ]]; then sums=$((sums+1))
  elif [ -z "$sum" ]; then finding "${PIN} pins no REPL_SHA256_${p}"
  else finding "${PIN}'s REPL_SHA256_${p} [${sum}] is not 64 lowercase hex digits"
  fi
done

commit=$(pin_value REPL_COMMIT)
here=0 there=0 compared=0
if [ -z "$commit" ]; then
  finding "${PIN} pins no REPL_COMMIT, so the sources it was built from are unknown"
elif ! [[ $commit =~ ^[0-9a-f]{40}$|^[0-9a-f]{64}$ ]]; then
  finding "${PIN}'s REPL_COMMIT [${commit}] is not a full commit id"
else
  if ! git cat-file -e "${commit}^{commit}" 2>/dev/null; then
    remote=$("${HERE}/ref-current.sh" --id-remote "$ROOT" 2>/dev/null)
    cannot "the pinned commit ${commit} is not in this clone -- run: git fetch ${remote:-<remote>} ${commit}"
  fi
  # Both sides as `<blob id> TAB <path>`, NUL-free: no compared path may hold a newline.
  git ls-tree -r -z --full-tree "$commit" -- "${COMPARED[@]}" > "$T/tree" 2> "$T/err" \
    || cannot "cannot read the tree of ${commit}: $(cat "$T/err")"
  tr '\0' '\n' < "$T/tree" | awk -F'\t' '{ split($1, m, " "); print m[3] "\t" $2 }' | sort -t$'\t' -k2 > "$T/there"
  git ls-files -z --cached --others --exclude-standard -- "${COMPARED[@]}" > "$T/files" 2> "$T/err" \
    || cannot "cannot list the compared files: $(cat "$T/err")"
  tr '\0' '\n' < "$T/files" | sort -u | while IFS= read -r f; do [ -e "$f" ] && printf '%s\n' "$f"; done > "$T/present"
  if [ -s "$T/present" ]; then
    git hash-object --stdin-paths < "$T/present" > "$T/ids" 2> "$T/err" \
      || cannot "cannot hash the compared files: $(cat "$T/err")"
  else
    : > "$T/ids"
  fi
  paste "$T/ids" "$T/present" | sort -t$'\t' -k2 > "$T/here"
  here=$(wc -l < "$T/here" | tr -d ' ')
  there=$(wc -l < "$T/there" | tr -d ' ')
  while IFS=$'\t' read -r side id path; do
    case $side in
      here) finding "${path} is not in the pinned commit ${commit:0:12}" ;;
      there) finding "${path} is in the pinned commit ${commit:0:12} and not here" ;;
      both) finding "${path} differs from the pinned commit ${commit:0:12}" ;;
    esac
  done < <(awk -F'\t' '
    FNR == NR { there[$2] = $1; next }
    { if (!($2 in there)) print "here\t" $1 "\t" $2
      else if (there[$2] != $1) print "both\t" $1 "\t" $2
      seen[$2] = 1 }
    END { for (p in there) if (!(p in seen)) print "there\t" there[p] "\t" p }' "$T/there" "$T/here" | sort -t$'\t' -k3)
  compared=$(sort -u <(cut -f2 "$T/here") <(cut -f2 "$T/there") | wc -l | tr -d ' ')
fi

summary="version ${version}, ${sums} of ${#PLATFORMS[@]} checksums, commit ${commit:-none}, ${compared} files compared (${there} at the commit, ${here} here)"
if [ "$FINDINGS" -eq 0 ]; then
  printf 'check-repl-pin: clean -- %s\n' "$summary"
  exit 0
fi
printf 'check-repl-pin: %s finding(s) -- %s\n' "$FINDINGS" "$summary"
exit 1
