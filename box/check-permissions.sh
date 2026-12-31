#!/usr/bin/env bash
# check-permissions.sh
# Read-only check of whether Accessibility / Screen Recording could be pre-granted
# on the current Mac: SIP status, passwordless sudo, and current TCC entries for Goop.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
mac_reachable || die "Mac is not reachable over SSH"
mac_ssh 'bash -s' <<'EOF'
echo "== macOS"; sw_vers
echo "== SIP"; csrutil status 2>&1
echo "== sudo"; sudo -n true 2>/dev/null && echo "passwordless sudo: yes" || echo "passwordless sudo: no"
echo "== user"; id
for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  echo "== $db"
  if sudo -n test -r "$db" 2>/dev/null || [ -r "$db" ]; then
    sudo -n sqlite3 "$db" "select service, client, auth_value from access where client like '%goop%' or client like '%Goop%';" 2>&1       || sqlite3 "$db" "select service, client, auth_value from access where client like '%goop%' or client like '%Goop%';" 2>&1
  else
    echo "not readable"
  fi
done
echo "== Goop bundle id"
for a in /Applications/Goop.app "$HOME/Applications/Goop.app"; do
  [ -d "$a" ] && /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$a/Contents/Info.plist"
done
EOF
