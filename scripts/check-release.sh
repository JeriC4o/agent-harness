#!/usr/bin/env bash
#
# Did this branch change what ships, without raising the version?
#
# Run: bash scripts/check-release.sh [base-ref]
#      (default: origin/<default branch> -- the branch the profile's Default
#      branch row names, else the one origin/HEAD names, else main)
# Exit: 0 fine, 1 a raise is required and missing, 2 could not run -- a shallow
#       clone, a base the clone lacks or that cannot be shown current, a read
#       that failed, no jq to read the versions with, or the profile and
#       origin/HEAD naming different default branches -- which is NOT a pass.
#
# The install smoke test proves the plugin LOADS; it installs into a clean
# sandbox, so by construction it can never catch the other delivery failure:
# content changed, version did not, and an already-installed copy silently keeps
# the old installed copy while `marketplace update` reports success.
#
# Shipped paths are the ones a consumer receives. README.md and ai-docs/ are
# this repo's own profile -- they do not travel, so they need no bump.
#
# MEASURED FROM THE FORK POINT, COMPARED WITH THE TIP. What the branch changed
# runs from the newest commit it shares with the base to the working tree, so
# the base's own later changes never read as the branch's and no rebase is
# needed; its version must be above the base tip's, the version an installed
# copy last saw.
#
# A STALE BASE IS WRONG IN BOTH DIRECTIONS: changes already on the default
# branch read as this branch's own, and a bump already there reads as this
# branch's bump. So a remote-tracking base must match its remote's tip
# (ref-current.sh) before anything is compared; a commit id or local branch is
# read as given, once confirmed present, with no remote contact.

set -uo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(cd -- "${HERE}/.." && pwd)
MANIFEST=".claude-plugin/plugin.json"
SHIPPED='^(skills/|agents/|rules/|hooks/|docs/|scripts/|templates/|repl/|\.claude-plugin/)'

cannot() { printf 'check-release: %s\n' "$1" >&2; exit 2; }

cd "$ROOT" || exit 2
git rev-parse --git-dir >/dev/null 2>&1 || cannot 'not a git repo'
why=$(bash "${HERE}/full-history.sh" "$ROOT" 2>&1) || cannot "${why:-${HERE}/full-history.sh failed and gave no reason}"
T=$(mktemp -d) || cannot 'mktemp -d failed'
trap 'rm -rf "$T"' EXIT

READER="${ROOT}/hooks/lib/default-branch.sh"
[ -r "$READER" ] || cannot "${READER} is missing, so the profile's default branch cannot be read"
# The reader exits 0 whatever the profile says, so a non-zero status means it never ran.
PROFILE=$(bash "$READER" "$ROOT") || cannot "the profile reader ${READER} did not run (rc=$?), so the profile's default branch cannot be read"
RECORD=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)
RECORD=${RECORD#origin/}
if [ -n "$PROFILE" ] && [ -n "$RECORD" ] && [ "$PROFILE" != "$RECORD" ]; then
  fix="git remote set-head origin ${PROFILE}"
  git show-ref --verify --quiet "refs/remotes/origin/${PROFILE}" \
    || fix="git remote set-branches --add origin ${PROFILE} && git fetch origin ${PROFILE} && ${fix}"
  cannot "the profile names ${PROFILE} as the default branch, but the remote's record, origin/HEAD, names ${RECORD}, so no base can be trusted -- run: ${fix}"
fi

# [release-base]
BASE="${1:-origin/${PROFILE:-${RECORD:-main}}}"

REMOTE='' BRANCH=''
for r in $(git remote 2>/dev/null); do
  case ${BASE#refs/remotes/} in "$r"/?*) REMOTE=$r; BRANCH=${BASE#refs/remotes/}; BRANCH=${BRANCH#"$r"/} ;; esac
done

maps() {
  local spec s d mid want="refs/heads/$2" dest="refs/remotes/$1/$2"
  while IFS= read -r spec; do
    spec=${spec#+}
    case $spec in ''|^*) continue ;; *:*) ;; *) continue ;; esac
    s=${spec%%:*}; d=${spec#*:}
    case $s in
      *'*'*)
        case $want in "${s%%\**}"*"${s#*\*}") ;; *) continue ;; esac
        mid=${want#"${s%%\**}"}; mid=${mid%"${s#*\*}"}
        [ "${d%%\**}${mid}${d#*\*}" = "$dest" ] && return 0 ;;
      *) [ "$s" = "$want" ] && [ "$d" = "$dest" ] && return 0 ;;
    esac
  done < <(git config --get-all "remote.$1.fetch" 2>/dev/null)
  return 1
}

[ -x "${HERE}/ref-current.sh" ] || {
  printf 'check-release: %s/ref-current.sh is missing or not executable, so base %s cannot be shown current\n' \
    "$HERE" "$BASE" >&2; exit 2; }

if ! BASE_ID=$(git rev-parse --verify --quiet "${BASE}^{commit}"); then
  if [ -n "$REMOTE" ]; then
    maps "$REMOTE" "$BRANCH" && cannot "base ${BASE} is not in this clone -- run: git fetch ${REMOTE} ${BRANCH}"
    # A single-branch clone's fetch list names one branch, so a plain fetch never brings another.
    cannot "base ${BASE} is not in this clone, and its fetch list does not bring it -- run: git remote set-branches --add ${REMOTE} ${BRANCH} && git fetch ${REMOTE} ${BRANCH}"
  fi
  # Only a full id can be fetched by id. The helper picks the remote to fetch it
  # from, or names none, so the two never disagree about which remote that is.
  case $BASE in
    *[!0-9a-f]*) ;;
    *) if [ ${#BASE} -eq 40 ] || [ ${#BASE} -eq 64 ]; then
         why=$("${HERE}/ref-current.sh" "$ROOT" "$BASE")
         [ -n "$why" ] && cannot "$why"
       fi ;;
  esac
  cannot "base ${BASE} is not a commit in this clone -- pass a branch, or a commit id this clone holds"
fi

why=$("${HERE}/ref-current.sh" "$ROOT" "$BASE")
st=$?
# Never pass the helper's status through: a 1 here would read as a missing bump.
[ "$st" -eq 0 ] || {
  printf 'check-release: %s\n' "${why:-ref-current.sh returned status ${st} and no reason, so base ${BASE} cannot be shown current}" >&2
  exit 2; }

promisor() { [ "$(git config --bool --get "remote.$1.promisor" 2>/dev/null)" = true ]; }

failed() {
  local err from=$REMOTE part='' r
  err=$(awk 'NF { l = $0 } END { print l }' "$T/err")
  [ -n "$from" ] || from=$("${HERE}/ref-current.sh" --id-remote "$ROOT") || from=
  case $from in
    '') ;;
    '<remote>') for r in $(git remote 2>/dev/null); do promisor "$r" && part=1; done ;;
    *) promisor "$from" && part=1 ;;
  esac
  [ -n "$part" ] \
    && cannot "cannot read $1: ${err:-git gave no reason}; this partial clone lacks an object it needs -- run: git fetch --refetch --no-filter ${from} ${BRANCH:-$BASE_ID}"
  cannot "cannot read $1: ${err:-git gave no reason}"
}

FORK=$(git merge-base "$BASE_ID" HEAD 2> "$T/err")
case $? in
  0) ;;
  1) cannot "this branch and base ${BASE} share no history, so there is no fork point to measure from; no fetch cures that" ;;
  *) failed "the fork point of this branch and ${BASE}" ;;
esac

# To the WORKING TREE, not commit to commit: a commit-to-commit diff is empty
# before anything is committed, so the gate run just before committing would
# pass a branch full of shipped changes. Without --no-renames a shipped file
# moved out of what ships would list only the path it moved to. A diff lists
# tracked paths only, so a new file not yet added is listed apart; one git
# ignores would not be committed, so it does not count. Both lists are read
# NUL-separated, names as they are: a plain list prints a name holding a
# non-ASCII byte, a control character, '"' or '\' in quotes, which a pattern
# anchored at the start never matches, and core.quotePath=false still quotes
# all but the first.
git diff -z --no-renames --name-only "$FORK" -- . > "$T/changed" 2> "$T/err" \
  || failed "what changed since the fork point ${FORK}"
git ls-files -z --others --exclude-standard -- . >> "$T/changed" 2> "$T/err" \
  || failed "the files git does not track yet"
while IFS= read -r -d '' f; do
  [[ $f =~ $SHIPPED ]] || continue
  printf '%s\n' "$f"
done < "$T/changed" > "$T/shipped" || cannot 'the change set could not be read'
if [ ! -s "$T/shipped" ]; then
  printf 'check-release: no shipped content changed since the fork point with %s -- no bump needed.\n' "$BASE"
  exit 0
fi

git ls-tree "$BASE_ID" -- "$MANIFEST" > "$T/ls" 2> "$T/err" || failed "the tree of ${BASE}"
if [ ! -s "$T/ls" ]; then
  printf 'check-release: %s holds no %s -- a first release, with no version to raise above.\n' "$BASE" "$MANIFEST"
  exit 0
fi
# Only the version comparison needs jq, so a branch that ships nothing is answered without it.
command -v jq >/dev/null 2>&1 || cannot "jq is not on PATH, so the versions in ${MANIFEST} cannot be compared"
blob=$(git rev-parse --verify --quiet "${BASE_ID}:${MANIFEST}") || blob=
git cat-file blob "${BASE_ID}:${MANIFEST}" > "$T/base.json" 2> "$T/err" \
  || failed "${MANIFEST} at ${BASE}${blob:+ (object ${blob})}"
base_version=$(jq -r '.version // empty' "$T/base.json" 2>/dev/null) || cannot "${MANIFEST} at ${BASE} is not JSON"
[ -n "$base_version" ] || cannot "${MANIFEST} at ${BASE} carries no version"
here_version=$(jq -r '.version // empty' "$MANIFEST" 2>/dev/null) || cannot "${MANIFEST} is not JSON"
[ -n "$here_version" ] || cannot "${MANIFEST} carries no version"

order=$(awk -v a="$here_version" -v b="$base_version" 'BEGIN {
  na = split(a, A, "."); nb = split(b, B, ".")
  for (i = 1; i <= (na > nb ? na : nb); i++) {
    x = (i <= na) ? A[i] : "0"; y = (i <= nb) ? B[i] : "0"
    if (x !~ /^[0-9]+$/ || y !~ /^[0-9]+$/) exit 1
    sub(/^0+/, "", x); sub(/^0+/, "", y)
    if (length(x) != length(y)) { print (length(x) < length(y) ? "lower" : "higher"); exit }
    if (x "" != y "") { print (x "" < y "" ? "lower" : "higher"); exit }
  }
  print "equal" }') \
  || cannot "version ${here_version} here or ${base_version} at ${BASE} has a field that is not a number"

refused() {
  printf 'check-release: REFUSED -- %s\n\n' "$1" >&2
  sed 's/^/  /' "$T/shipped" >&2
  printf '\nThe install cache is keyed by version: without a raise this reaches nobody, and\n' >&2
  printf '`marketplace update` will report success while leaving the old installed copy in place.\n' >&2
  printf '%s (see README.md section Releasing).\n' "$2" >&2
  exit 1
}
case $order in
  higher) printf 'check-release: shipped content changed; version %s -> %s. OK.\n' "$base_version" "$here_version" ;;
  equal) refused "shipped content changed but the version is still ${here_version}." \
           "Bump the patch version in ${MANIFEST}" ;;
  *) refused "shipped content changed, and version ${here_version} is below ${base_version} on ${BASE}: the branch must raise its version above ${base_version}." \
       "Raise the version in ${MANIFEST} above ${base_version}" ;;
esac
exit 0
