#!/usr/bin/env bash
# snapshot.sh [--include-models]
# Copies Goop.app and Goop's settings/state from the Mac into $STATE_DIR/mirror
# (paths relative to /). Files >= 50 MB (local models) are skipped unless
# --include-models is given. Uses tar over SSH, so nothing extra is needed on the Mac.
# Never wipes the saved copy just because Goop is absent on the Mac.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

INCLUDE_MODELS=0
[ "${1:-}" = "--include-models" ] && INCLUDE_MODELS=1

have_ssh_access || die "no SSH access saved"
mac_reachable || die "Mac is not reachable over SSH (build ended?)"

MIRROR="$STATE_DIR/mirror"
mkdir -p "$MIRROR"

mapfile -t FOUND < <(mac_ssh "bash -c $(printf '%q' "$REMOTE_DISCOVER")" | sed '/^$/d' | sort -u)
if [ "${#FOUND[@]}" -eq 0 ]; then
  log "snapshot: no Goop files found on the Mac; leaving saved state untouched."
  exit 0
fi

rels=(); : > "$STATE_DIR/manifest.txt.tmp"
for entry in "${FOUND[@]}"; do
  kind="${entry%%/*}"; rel="${entry#*/}"
  rels+=("$rel")
  printf '%s\t%s\n' "$kind" "$rel" >> "$STATE_DIR/manifest.txt.tmp"
done

qpaths=""; for r in "${rels[@]}"; do qpaths+=" $(printf '%q' "$r")"; done

# Large files (models) on the Mac, NUL-safe, one path per line.
mac_ssh "cd / && find $qpaths -type f -size +${MODEL_MIN_KB}k -print0 2>/dev/null" \
  | tr '\0' '\n' > "$STATE_DIR/large-files-on-mac.txt" || true

excludes="--exclude .DS_Store"
if [ "$INCLUDE_MODELS" = 0 ]; then
  excludes+=" --exclude '*.gguf' --exclude '*.safetensors'"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    excludes+=" --exclude $(printf '%q' "$f")"
  done < "$STATE_DIR/large-files-on-mac.txt"
fi

TMP="$(mktemp -d "$STATE_DIR/.snap.XXXXXX")"
rc=0
if mac_ssh "cd / && COPYFILE_DISABLE=1 tar -cf - $excludes $qpaths" | tar -xf - -C "$TMP"; then
  for r in "${rels[@]}"; do
    if [ -e "$TMP/$r" ] || [ -L "$TMP/$r" ]; then
      rm -rf "${MIRROR:?}/$r"
      mkdir -p "$MIRROR/$(dirname "$r")"
      mv "$TMP/$r" "$MIRROR/$r"
      log "snapshot: saved $r"
    fi
  done
  mv "$STATE_DIR/manifest.txt.tmp" "$STATE_DIR/manifest.txt"
  date '+%Y-%m-%d %H:%M:%S %Z' > "$STATE_DIR/last-snapshot.txt"
else
  log "snapshot: transfer failed; previous saved state kept."
  rc=1
fi
rm -rf "$TMP"
n_large="$(sed '/^$/d' "$STATE_DIR/large-files-on-mac.txt" | wc -l)"
[ "$n_large" -gt 0 ] && log "snapshot: $n_large large file(s) on the Mac (models; copied only with --include-models)"
log "snapshot: done ($(du -sh "$MIRROR" 2>/dev/null | cut -f1) in $MIRROR)"
exit $rc
