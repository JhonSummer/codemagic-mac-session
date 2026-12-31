#!/usr/bin/env bash
# attach-ssh.sh BUILD_ID [SSH_SCRIPT_URL | --file SCRIPT_FILE]
# Gets SSH access to a build that is already running, without starting anything.
# With only BUILD_ID: asks the API (needs CODEMAGIC_API_TOKEN).
# With the SSH script URL (or the saved script file) copied from the build page
# ("Explore build machine via SSH"): no API token needed.
# The script is parsed, never executed.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

BUILD_ID="${1:-}"; SRC="${2:-}"; FILE=""
[ "${2:-}" = "--file" ] && { FILE="${3:-}"; SRC=""; }
[ -n "$BUILD_ID" ] || die "usage: attach-ssh.sh BUILD_ID [SSH_SCRIPT_URL | --file SCRIPT_FILE]"
printf '%s' "$BUILD_ID" > "$SESSION_DIR/build_id"
rm -f "$SESSION_DIR/key" "$SESSION_DIR/target" "$SESSION_DIR/port"

if [ -n "$FILE" ]; then
  parse_ssh_script "$(cat "$FILE")" || exit 1
elif [ -n "$SRC" ]; then
  case "$SRC" in https://api.codemagic.io/*|https://codemagic.io/*) ;; *) die "unexpected SSH script origin" ;; esac
  parse_ssh_script "$(curl -fsSL --max-time 30 "$SRC")" || exit 1
else
  need_token
  for i in $(seq 1 40); do
    fetch_ssh_access "$BUILD_ID"; rc=$?
    [ $rc -eq 0 ] && break
    [ $rc -eq 1 ] && exit 1
    sleep 15
  done
fi
have_ssh_access || die "no SSH access obtained"
mac_reachable || die "SSH details saved but the Mac did not answer (build ended?)"
if [ -n "${CODEMAGIC_API_TOKEN:-}" ]; then
  info="$(build_info "$BUILD_ID")"
  started="$(jq -r '.started_at // .created_at // empty' <<<"$info")"
  [ -n "$started" ] && date -d "$started" +%s > "$SESSION_DIR/started_epoch"
fi
[ -s "$SESSION_DIR/started_epoch" ] || date +%s > "$SESSION_DIR/started_epoch"
log "Attached to build $BUILD_ID: $(cat "$SESSION_DIR/target") port $(cat "$SESSION_DIR/port")"
