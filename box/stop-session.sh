#!/usr/bin/env bash
# stop-session.sh [BUILD_ID] [--no-snapshot]
# Final snapshot, then cancel the build through the API (frees the Mac and stops
# using free minutes). Needs CODEMAGIC_API_TOKEN to cancel.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

ID=""; SNAP=1
for a in "$@"; do case "$a" in --no-snapshot) SNAP=0 ;; *) ID="$a" ;; esac; done
BUILD_ID="$(current_build_id "$ID")" || die "no build id known"

if [ "$SNAP" = 1 ]; then
  if mac_reachable; then
    if ! "$BOX_DIR/snapshot.sh"; then
      [ "${FORCE_STOP:-0}" = 1 ] || die "final snapshot failed; not cancelling (rerun with FORCE_STOP=1 to cancel anyway)"
    fi
  else
    log "Mac not reachable; skipping final snapshot"
  fi
fi

# stop watcher if running
if [ -s "$SESSION_DIR/watch.pid" ]; then kill "$(cat "$SESSION_DIR/watch.pid")" 2>/dev/null || true; rm -f "$SESSION_DIR/watch.pid"; fi

need_token
cm_api POST "/builds/$BUILD_ID/cancel" >/dev/null
case "$(cm_http)" in
  204|202|200) log "cancel requested for build $BUILD_ID" ;;
  409) log "build $BUILD_ID had already finished" ;;
  *) die "cancel failed (HTTP $(cm_http))" ;;
esac
sleep 5
log "build $BUILD_ID status: $(build_status "$BUILD_ID")"
rm -f "$SESSION_DIR/key" "$SESSION_DIR/target" "$SESSION_DIR/port"
