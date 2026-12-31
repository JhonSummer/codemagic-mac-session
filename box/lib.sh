#!/usr/bin/env bash
# Shared helpers for the Codemagic Mac session scripts.
# Secrets (API token, per-build SSH key) are only read from the environment or kept
# in $SESSION_DIR (chmod 700, outside the repo). Nothing secret is printed.

BOX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CM_API="${CODEMAGIC_API_BASE:-https://codemagic.io/api/v3}"
CM_APP_ID="${CODEMAGIC_APP_ID:-6b35f5c64c6bc96aad3c5c8f}"
CM_WORKFLOW="${CODEMAGIC_WORKFLOW:-mac-session}"
CM_BRANCH="${CODEMAGIC_BRANCH:-main}"
STATE_DIR="${GOOP_STATE_DIR:-/workspace/goop-state}"
SESSION_DIR="${GOOP_SESSION_DIR:-$STATE_DIR/.session}"
MODEL_MIN_KB="${GOOP_MODEL_MIN_KB:-51200}"   # files >= 50 MB count as model/large files

mkdir -p "$STATE_DIR" "$SESSION_DIR"
cm_http() { cat "$SESSION_DIR/last_http" 2>/dev/null || echo 000; }
chmod 700 "$SESSION_DIR"

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

need_token() {
  [ -n "${CODEMAGIC_API_TOKEN:-}" ] || die "CODEMAGIC_API_TOKEN is not set (Codemagic > Account settings > API token)."
}

# cm_api METHOD PATH [JSON_BODY] -> prints body; sets CM_HTTP to the HTTP status.
# The token is passed to curl through a file descriptor, never on the command line.
cm_api() {
  local method="$1" path="$2" body="${3:-}" out code
  out="$(mktemp "$SESSION_DIR/.resp.XXXXXX")"
  local args=(-sS -X "$method" -o "$out" -w '%{http_code}' -H @/dev/fd/3 -H 'Content-Type: application/json')
  [ -n "$body" ] && args+=(--data "$body")
  code="$(curl "${args[@]}" "$CM_API$path" 3<<<"x-auth-token: $CODEMAGIC_API_TOKEN")" || code="000"
  printf '%s' "$code" > "$SESSION_DIR/last_http"
  cat "$out"
  rm -f "$out"
}

current_build_id() {
  if [ -n "${1:-}" ]; then printf '%s' "$1"
  elif [ -s "$SESSION_DIR/build_id" ]; then cat "$SESSION_DIR/build_id"
  else return 1
  fi
}

build_info() { # build_id -> JSON .data (empty on failure)
  local body
  body="$(cm_api GET "/builds/$1")"
  if [ "$(cm_http)" = "200" ]; then jq -c '.data' <<<"$body"; fi
}

build_status() { # build_id -> status string
  local d; d="$(build_info "$1")"
  if [ -n "$d" ]; then jq -r '.status // "unknown"' <<<"$d"; else echo "http_$(cm_http)"; fi
}

is_terminal() {
  case "$1" in finished|failed|canceled|timeout|skipped) return 0 ;; *) return 1 ;; esac
}

# Download the per-build SSH script and extract key, host and port WITHOUT executing it.
# Returns 0 ok, 2 not ready yet, 1 error.
fetch_ssh_access() {
  local id="$1" body url script
  body="$(cm_api GET "/builds/$id/remote-access")"
  case "$(cm_http)" in
    200) ;;
    202) return 2 ;;
    410) log "Remote access is no longer available for build $id."; return 1 ;;
    *) log "remote-access request failed (HTTP $(cm_http)). Was SSH/VNC access enabled for this build?"; return 1 ;;
  esac
  url="$(jq -r '.data.ssh.script_url // empty' <<<"$body")"
  # Remember VNC host/port/user (never the password).
  jq -r '.data.vnc | "\(.host) \(.port) \(.username)"' <<<"$body" > "$SESSION_DIR/vnc_endpoint" 2>/dev/null || true
  [ -n "$url" ] || { log "No SSH script URL in remote-access response."; return 1; }
  case "$url" in https://api.codemagic.io/*|https://codemagic.io/*) ;; *) log "Unexpected SSH script origin; refusing."; return 1 ;; esac
  script="$(curl -fsSL --max-time 30 "$url")" || return 2
  parse_ssh_script "$script"
}

# parse_ssh_script SCRIPT_TEXT ; writes $SESSION_DIR/{key,target,port}
parse_ssh_script() {
  local script="$1" key sshline target port
  key="$(sed -n '/-----BEGIN .*PRIVATE KEY-----/,/-----END .*PRIVATE KEY-----/p' <<<"$script")"
  sshline="$(grep -E '(^|[[:space:];&|])ssh[[:space:]]' <<<"$script" | grep -E ' -p ?[0-9]+' | head -1)"
  [ -n "$key" ] && [ -n "$sshline" ] || { log "Unrecognized Codemagic SSH script format."; return 1; }
  target="$(grep -oE '[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+' <<<"$sshline" | head -1)"
  port="$(grep -oE -- '-p ?[0-9]+' <<<"$sshline" | head -1 | grep -oE '[0-9]+')"
  [ -n "$target" ] && [ -n "$port" ] || { log "Could not find SSH target/port in script."; return 1; }
  ( umask 077; printf '%s\n' "$key" > "$SESSION_DIR/key" )
  chmod 600 "$SESSION_DIR/key"
  printf '%s' "$target" > "$SESSION_DIR/target"
  printf '%s' "$port" > "$SESSION_DIR/port"
}

have_ssh_access() { [ -s "$SESSION_DIR/key" ] && [ -s "$SESSION_DIR/target" ] && [ -s "$SESSION_DIR/port" ]; }

mac_ssh() { # run a command on the Mac; stdin is forwarded
  have_ssh_access || { log "No SSH access saved. Run start-session.sh or attach-ssh.sh first."; return 1; }
  ssh -T -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=15 \
      -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$SESSION_DIR/known_hosts" \
      -o ServerAliveInterval=30 -o LogLevel=ERROR \
      -i "$SESSION_DIR/key" -p "$(cat "$SESSION_DIR/port")" "$(cat "$SESSION_DIR/target")" "$@"
}

mac_rsh() {
  printf 'ssh -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=%q -o LogLevel=ERROR -i %q -p %q' \
    "$SESSION_DIR/known_hosts" "$SESSION_DIR/key" "$(cat "$SESSION_DIR/port")"
}

mac_reachable() { mac_ssh true >/dev/null 2>&1; }

# Remote snippet: prints Goop-related paths relative to /, prefixed "app/" or "data/".
REMOTE_DISCOVER='
H="$HOME"
emit() { p="${1#/}"; printf "%s/%s\n" "$2" "$p"; }
APPS=""
for d in /Applications "$H/Applications" "$H/Downloads" "$H/Desktop"; do
  [ -d "$d" ] || continue
  while IFS= read -r a; do [ -n "$a" ] && { emit "$a" app; APPS="$APPS
$a"; }; done < <(find "$d" -maxdepth 2 -iname "*goop*.app" -prune 2>/dev/null)
done
IDS=""
while IFS= read -r a; do
  [ -n "$a" ] || continue
  bid=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$a/Contents/Info.plist" 2>/dev/null || true)
  [ -n "$bid" ] && IDS="$IDS $bid"
done <<< "$APPS"
for base in "Application Support" Preferences Caches Containers "Group Containers" Logs HTTPStorages WebKit "Saved Application State" LaunchAgents; do
  [ -d "$H/Library/$base" ] || continue
  pats=(-iname "*goop*")
  for bid in $IDS; do pats+=(-o -iname "*$bid*"); done
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    parent=$(dirname "$p")
    case "$(basename "$parent" | tr "A-Z" "a-z")" in *goop*) continue ;; esac
    emit "$p" data
  done < <(find "$H/Library/$base" -maxdepth 2 \( "${pats[@]}" \) 2>/dev/null)
done
while IFS= read -r p; do [ -n "$p" ] && emit "$p" data; done < <(find "$H" -maxdepth 1 -iname ".*goop*" 2>/dev/null)
'
