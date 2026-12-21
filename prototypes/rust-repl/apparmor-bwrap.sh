#!/bin/sh
# Lets bubblewrap, and nothing else, create user namespaces on a Linux whose
# AppArmor stops unprivileged programs from doing so (Ubuntu 24.04 and later).
# The REPL's sandbox needs that. Run it as root:
#
#   sudo sh apparmor-bwrap.sh
#
# It writes the profile /etc/apparmor.d/bwrap and loads it. An existing
# profile of that name with other content is left alone.
set -eu

bwrap=$(command -v bwrap) || {
  echo "apparmor-bwrap.sh: bubblewrap (bwrap) is not installed" >&2
  exit 1
}
bwrap=$(readlink -f "$bwrap")
profile=/etc/apparmor.d/bwrap
want=$(
  cat <<EOF
abi <abi/4.0>,
include <tunables/global>

profile bwrap $bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}
EOF
)
if [ -e "$profile" ] && [ "$(cat "$profile")" != "$want" ]; then
  echo "apparmor-bwrap.sh: $profile exists with other content; not changed" >&2
  exit 1
fi
printf '%s\n' "$want" >"$profile"
apparmor_parser -r "$profile"
echo "AppArmor now lets $bwrap create user namespaces"
