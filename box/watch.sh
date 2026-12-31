#!/usr/bin/env bash
# watch.sh [BUILD_ID]
# Every WATCH_INTERVAL_SEC (300): snapshot Goop state; read the Mac's keyboard/mouse
# idle time; if idle > IDLE_LIMIT_SEC (1200 = 20 min) take a final snapshot and cancel
# the build. Also takes a final snapshot FINAL_SNAPSHOT_BEFORE_MIN (5) minutes before
# the build's max duration (120 min), and a last one if the Mac disappears.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

BUILD_ID="$(current_build_id "${1:-}")" || die "no build id known"
INTERVAL="${WATCH_INTERVAL_SEC:-300}"
IDLE_LIMIT="${IDLE_LIMIT_SEC:-1200}"
MAX_MIN="${MAX_BUILD_MINUTES:-$(cat "$SESSION_DIR/max_minutes" 2>/dev/null || echo 120)}"
BEFORE_MIN="${FINAL_SNAPSHOT_BEFORE_MIN:-5}"
START_EPOCH="$(cat "$SESSION_DIR/started_epoch" 2>/dev/null || date +%s)"
FINAL_AT=$(( START_EPOCH + MAX_MIN * 60 - BEFORE_MIN * 60 ))
echo $$ > "$SESSION_DIR/watch.pid"
final_done=0

idle_seconds() {
  mac_ssh "ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int(\$NF/1000000000); exit}'" 2>/dev/null
}

cancel_build() {
  if [ -z "${CODEMAGIC_API_TOKEN:-}" ]; then log "watch: CODEMAGIC_API_TOKEN not set; cannot cancel build $BUILD_ID"; return 1; fi
  cm_api POST "/builds/$BUILD_ID/cancel" >/dev/null
  case "$(cm_http)" in 204|202|200) log "watch: cancelled build $BUILD_ID" ;; 409) log "watch: build $BUILD_ID already finished" ;; *) log "watch: cancel failed (HTTP $(cm_http))"; return 1 ;; esac
}

log "watch: build $BUILD_ID, every ${INTERVAL}s, idle limit ${IDLE_LIMIT}s, final snapshot at $(date -d "@$FINAL_AT" '+%H:%M %Z')"
fails=0
while :; do
  now=$(date +%s)
  if [ -n "${CODEMAGIC_API_TOKEN:-}" ]; then
    st="$(build_status "$BUILD_ID")"
    if is_terminal "$st"; then log "watch: build $BUILD_ID is $st; exiting"; exit 0; fi
  fi

  if ! mac_reachable; then
    fails=$((fails+1))
    log "watch: Mac unreachable ($fails)"
    [ $fails -ge 3 ] && { log "watch: giving up; build probably ended"; exit 0; }
    sleep 60; continue
  fi
  fails=0

  if [ $final_done = 0 ] && [ "$now" -ge "$FINAL_AT" ]; then
    log "watch: within $BEFORE_MIN min of the $MAX_MIN min limit; final snapshot"
    "$BOX_DIR/snapshot.sh" || log "watch: final snapshot failed"
    final_done=1
    sleep 60; continue
  fi

  "$BOX_DIR/snapshot.sh" || log "watch: snapshot failed"

  idle="$(idle_seconds)"
  if [[ "$idle" =~ ^[0-9]+$ ]]; then
    log "watch: Mac idle for ${idle}s"
    if [ "$idle" -gt "$IDLE_LIMIT" ]; then
      log "watch: idle over $((IDLE_LIMIT/60)) min; final snapshot, then cancel"
      if "$BOX_DIR/snapshot.sh"; then
        cancel_build && exit 0
      else
        log "watch: final snapshot failed; not cancelling, will retry next round"
      fi
    fi
  else
    log "watch: could not read idle time"
  fi
  sleep "$INTERVAL"
done
