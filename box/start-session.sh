#!/usr/bin/env bash
# start-session.sh [--attach BUILD_ID] [--no-restore] [--watch]
# Starts a mac-session build with SSH/VNC access through the Codemagic API,
# waits until the Mac is reachable over SSH, restores saved Goop state, prints status.
#   --attach BUILD_ID  use an already running build (e.g. one started in the web UI
#                      with "Enable SSH/VNC access") instead of starting a new one.
#   --watch            also launch watch.sh in the background.
# Needs CODEMAGIC_API_TOKEN in the environment.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

ATTACH=""; DO_RESTORE=1; DO_WATCH=0
while [ $# -gt 0 ]; do
  case "$1" in
    --attach) ATTACH="${2:-}"; shift 2 ;;
    --no-restore) DO_RESTORE=0; shift ;;
    --watch) DO_WATCH=1; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
need_token

if [ -n "$ATTACH" ]; then
  BUILD_ID="$ATTACH"
  log "Attaching to existing build $BUILD_ID"
else
  # Don't start a second Mac while one is already tracked and running.
  if prev="$(current_build_id 2>/dev/null)"; then
    st="$(build_status "$prev")"
    if ! is_terminal "$st" && [[ "$st" != http_* ]]; then
      die "build $prev is still $st. Use stop-session.sh first, or --attach $prev."
    fi
  fi
  body="$(jq -nc --arg w "$CM_WORKFLOW" --arg b "$CM_BRANCH" '{workflow_id:$w, branch:$b, ssh_access_enabled:true, instance_type:"mac_mini_m2"}')"
  resp="$(cm_api POST "/apps/$CM_APP_ID/builds" "$body")"
  [ "$(cm_http)" = "202" ] || [ "$(cm_http)" = "200" ] || die "start build failed (HTTP $(cm_http)): $(jq -r '.detail // empty' <<<"$resp" 2>/dev/null)"
  BUILD_ID="$(jq -r '.data.id' <<<"$resp")"
  log "Started build $BUILD_ID (workflow $CM_WORKFLOW, branch $CM_BRANCH, SSH/VNC requested)"
fi
printf '%s' "$BUILD_ID" > "$SESSION_DIR/build_id"
rm -f "$SESSION_DIR/key" "$SESSION_DIR/target" "$SESSION_DIR/port"

# Wait for the build to run and remote access to become available (queue can take minutes).
deadline=$(( $(date +%s) + ${START_TIMEOUT_SEC:-1800} ))
while :; do
  st="$(build_status "$BUILD_ID")"
  if is_terminal "$st"; then die "build $BUILD_ID ended with status $st before SSH was ready"; fi
  fetch_ssh_access "$BUILD_ID"; frc=$?
  if [ $frc -eq 0 ] && mac_reachable; then break; fi
  [ $frc -eq 1 ] && die "could not get SSH access for build $BUILD_ID"
  [ "$(date +%s)" -lt "$deadline" ] || die "timed out waiting for build $BUILD_ID (status $st)"
  log "waiting... build status: $st"
  sleep 15
done
log "SSH is up: $(cat "$SESSION_DIR/target") port $(cat "$SESSION_DIR/port")"

info="$(build_info "$BUILD_ID")"
started="$(jq -r '.started_at // .created_at // empty' <<<"$info")"
if [ -n "$started" ]; then date -d "$started" +%s > "$SESSION_DIR/started_epoch"; else date +%s > "$SESSION_DIR/started_epoch"; fi
maxmin="$(jq -r '.config.max_build_duration // empty' <<<"$info" 2>/dev/null)"
printf '%s' "${maxmin:-120}" > "$SESSION_DIR/max_minutes"

mac_ssh 'sw_vers -productVersion; sysctl -n hw.memsize | awk "{print \$1/1073741824 \" GB RAM\"}"; csrutil status 2>/dev/null; sudo -n true 2>/dev/null && echo "sudo: passwordless" || echo "sudo: needs password"' || true

if [ "$DO_RESTORE" = 1 ]; then "$BOX_DIR/restore.sh" || log "restore reported errors"; fi

end_epoch=$(( $(cat "$SESSION_DIR/started_epoch") + $(cat "$SESSION_DIR/max_minutes") * 60 ))
echo "Build:    $BUILD_ID  (status $(build_status "$BUILD_ID"))"
echo "SSH:      ssh -i $SESSION_DIR/key -p $(cat "$SESSION_DIR/port") $(cat "$SESSION_DIR/target")"
[ -s "$SESSION_DIR/vnc_endpoint" ] && echo "VNC:      $(cat "$SESSION_DIR/vnc_endpoint")  (password: build page)"
echo "Ends by:  $(date -d "@$end_epoch" '+%H:%M %Z') (max $(cat "$SESSION_DIR/max_minutes") min)"
echo "Page:     https://codemagic.io/app/$CM_APP_ID/build/$BUILD_ID"

if [ "$DO_WATCH" = 1 ]; then
  nohup "$BOX_DIR/watch.sh" >> "$STATE_DIR/watch.log" 2>&1 &
  echo $! > "$SESSION_DIR/watch.pid"
  echo "watch.sh started in background (pid $!, log $STATE_DIR/watch.log)"
fi
