#!/usr/bin/env bash
# restore.sh [--with-models]
# Copies the saved Goop app and state from $STATE_DIR/mirror back onto the Mac.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

MIRROR="$STATE_DIR/mirror"
if [ ! -s "$STATE_DIR/manifest.txt" ] || [ ! -d "$MIRROR" ]; then
  log "restore: nothing saved yet in $STATE_DIR; skipping."
  exit 0
fi
have_ssh_access || die "no SSH access saved"
mac_reachable || die "Mac is not reachable over SSH"

rels=(); apps=()
while IFS=$'\t' read -r kind rel; do
  [ -n "$rel" ] || continue
  [ -e "$MIRROR/$rel" ] || { log "restore: $rel missing locally, skipped"; continue; }
  rels+=("$rel"); [ "$kind" = app ] && apps+=("$rel")
done < "$STATE_DIR/manifest.txt"
[ "${#rels[@]}" -gt 0 ] || { log "restore: nothing to restore"; exit 0; }

qpaths=""; for r in "${rels[@]}"; do qpaths+=" $(printf '%q' "$r")"; done
parents=""; for r in "${rels[@]}"; do parents+=" $(printf '%q' "/$(dirname "$r")")"; done

# /Applications may need sudo; the builder user has passwordless sudo on Codemagic.
mac_ssh "for d in $parents; do mkdir -p \"\$d\" 2>/dev/null || sudo -n mkdir -p \"\$d\"; done; for d in $parents; do [ -w \"\$d\" ] || sudo -n chown \"\$(id -u)\" \"\$d\"; done" || true

rc=0
if tar -cf - -C "$MIRROR" "${rels[@]}" | mac_ssh "cd / && tar -xpf -"; then
  log "restore: restored ${#rels[@]} item(s): ${rels[*]}"
else
  log "restore: transfer failed (if /Applications is not writable, move Goop.app to ~/Applications manually)"; rc=1
fi

for a in "${apps[@]}"; do
  mac_ssh "xattr -dr com.apple.quarantine $(printf '%q' "/$a") 2>/dev/null || true"
done

# Optional: re-download a local model with a command you provide (run on the Mac).
if [ -n "${GOOP_MODEL_FETCH_CMD:-}" ]; then
  log "restore: running GOOP_MODEL_FETCH_CMD on the Mac"
  mac_ssh "$GOOP_MODEL_FETCH_CMD" || log "restore: model fetch command failed"
fi

log "restore: done. Re-allow Accessibility / Screen Recording if Goop asks (these grants do not reliably carry over)."
exit $rc
