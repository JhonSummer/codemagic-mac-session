# Box-side session scripts

These scripts make Codemagic's free Mac mini M2 build sessions behave like one
persistent Mac for trying Goop. Each build is wiped when it ends, so the scripts
copy Goop and its settings to this Linux box and put them back on the next Mac.

Saved state lives in `/workspace/goop-state/` (outside this repo).
Per-build SSH details live in `/workspace/goop-state/.session/` (chmod 700, key chmod 600)
and stop working when the build ends. Nothing secret belongs in this repo.

## Setup

1. Put the Codemagic API token in the environment as `CODEMAGIC_API_TOKEN`
   (Codemagic > Account settings > API token). Do not write it into a file in the repo.
2. `rsync` is not required; the scripts use `tar` over SSH. `jq` and `curl` are required on the box.

## Usage

```bash
box/start-session.sh              # start a new mac-session build with SSH/VNC, wait, restore Goop
box/start-session.sh --watch      # same, and start watch.sh in the background
box/start-session.sh --attach ID  # use a build that is already running (started in the web UI with SSH/VNC on)
box/attach-ssh.sh ID              # fetch SSH access for a running build via the API
box/attach-ssh.sh ID URL          # or use the SSH script URL copied from the build page (no token needed)
box/snapshot.sh                   # copy Goop + state from the Mac to /workspace/goop-state
box/restore.sh                    # copy it back
box/watch.sh                      # every 5 min: snapshot; cancel if idle > 20 min; final snapshot 5 min before the 120 min limit
box/stop-session.sh               # final snapshot, then cancel the build
box/check-permissions.sh          # read-only: SIP status, passwordless sudo, TCC entries for Goop
```

`start-session.sh` refuses to start a second build while the tracked one is still running.

## How SSH access is obtained

The API can start a build with remote access: `POST /api/v3/apps/{app_id}/builds`
with `"ssh_access_enabled": true`. `GET /api/v3/builds/{build_id}/remote-access`
returns `data.ssh.script_url`, the URL of the per-build SSH script that the web UI
shows. That script contains a temporary private key and an `ssh -p PORT builder@HOST`
line. The scripts download it and parse out the key, host and port; they never run it.
The key is valid only while that build runs. The same response also contains the VNC
password; the scripts do not save or print it.

## What persists

- `Goop.app` from `/Applications`, `~/Applications`, `~/Downloads` or `~/Desktop`.
- Goop data under `~/Library/` (Application Support, Preferences, Caches, Containers,
  Group Containers, Logs, HTTPStorages, WebKit, Saved Application State, LaunchAgents)
  and dot-folders in `~`, matched by "goop" in the name (case-insensitive) or by the
  app's bundle identifier. The paths actually found are listed in
  `/workspace/goop-state/manifest.txt`.

## What does not persist

- Local models and other files of 50 MB or more (listed in
  `/workspace/goop-state/large-files-on-mac.txt`). `snapshot.sh --include-models`
  copies them if you want. Otherwise download the model again, or set
  `GOOP_MODEL_FETCH_CMD` to a command that `restore.sh` runs on the Mac.
- Keychain items. They are tied to the Mac's own keychain and are not copied.
  Use a throwaway API key and enter it again each session.
- Accessibility and Screen Recording grants, unless they can be pre-granted (see below).
- Anything not matched as Goop: other apps, browser logins, files on the Desktop.
- Ollama models, if Goop uses Ollama.

## Permissions (Accessibility / Screen Recording)

`codemagic.yaml` prints `csrutil status` and whether `sudo` is passwordless in the
build log. `check-permissions.sh` shows the same plus any TCC rows for Goop.
Codemagic has said SIP is disabled on its Xcode 13+ Mac images, which would make the
TCC database writable with sudo, but this has not been checked on the current image.
Even with SIP off, a hand-written TCC row can fail on newer macOS because the row
stores the app's code-signing requirement, and editing it is unsupported. Treat
re-allowing the two permissions each session as the expected case.

## Caveats

- Codemagic's docs say remote access must be enabled from the web UI for each build.
  The API field exists, but it has only been tested against a mock here.
- The 120-minute limit is per build. 250 free minutes a month is about two full sessions.
- Idle detection uses `ioreg` HIDIdleTime. Whether VNC input resets it has not been checked.
- The Mac is a shared CI machine. Keep personal accounts off it.
