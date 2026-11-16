#!/bin/bash
# Rift setup. No Claude usage.
#   scripts/setup.sh            connectivity only (seconds): Tailscale up, `tailscale serve`, agent running, pairing QR
#   scripts/setup.sh --install  first time: build the agent, fetch scrcpy-server, install idb-companion, ffmpeg + `rift`, then the above
#   scripts/setup.sh --full     full environment check (rift doctor --full); installs nothing
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AGENT="$ROOT/agent"
RIFT_HOME="${RIFT_HOME:-$HOME/.rift}"
PLIST="$HOME/Library/LaunchAgents/com.rift.agent.plist"
PORT=7878
SCRCPY_VERSION=5.0.1
SCRCPY_SHA256=764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536
NODE="$(command -v node || echo /opt/homebrew/bin/node)"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$*"; }
die()  { fail "$*"; exit 1; }

find_tailscale() {
  for t in tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale /opt/homebrew/bin/tailscale /usr/local/bin/tailscale; do
    if command -v "$t" >/dev/null 2>&1; then command -v "$t"; return 0; fi
  done
  return 1
}

install_deps() {
  bold "Installing Rift's own dependencies"
  [ -x "$NODE" ] || die "Node.js not found (brew install node)"
  (cd "$AGENT" && npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null)
  ok "agent built ($AGENT/dist)"

  local jar="$AGENT/vendor/scrcpy-server-v$SCRCPY_VERSION.jar"
  if [ ! -f "$jar" ] || [ "$(shasum -a 256 "$jar" | awk '{print $1}')" != "$SCRCPY_SHA256" ]; then
    curl -fsSL -o "$jar.tmp" "https://github.com/Genymobile/scrcpy/releases/download/v$SCRCPY_VERSION/scrcpy-server-v$SCRCPY_VERSION"
    [ "$(shasum -a 256 "$jar.tmp" | awk '{print $1}')" = "$SCRCPY_SHA256" ] || { rm -f "$jar.tmp"; die "scrcpy-server checksum mismatch"; }
    mv "$jar.tmp" "$jar"
  fi
  ok "scrcpy-server v$SCRCPY_VERSION (checksum verified)"

  if ! command -v idb_companion >/dev/null 2>&1; then
    brew tap facebook/fb >/dev/null
    brew trust --formula facebook/fb/idb-companion >/dev/null 2>&1 || true
    brew install idb-companion >/dev/null
  fi
  ok "idb_companion"

  # Web preview: Rift's headless Chrome frames are encoded to H.264 with ffmpeg (VideoToolbox).
  command -v ffmpeg >/dev/null 2>&1 || brew install ffmpeg >/dev/null
  ok "ffmpeg"

  mkdir -p "$HOME/.local/bin"
  ln -sf "$ROOT/scripts/rift" "$HOME/.local/bin/rift"
  ok "rift command → ~/.local/bin/rift"
}

install_launch_agent() {
  mkdir -p "$RIFT_HOME/logs" "$(dirname "$PLIST")"
  chmod 700 "$RIFT_HOME"
  local want
  want=$(cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.rift.agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>$NODE</string>
    <string>$AGENT/dist/cli.js</string>
    <string>serve</string>
  </array>
  <key>WorkingDirectory</key><string>$HOME</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin</string>
    <key>HOME</key><string>$HOME</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$RIFT_HOME/logs/agent.log</string>
  <key>StandardErrorPath</key><string>$RIFT_HOME/logs/agent.log</string>
</dict>
</plist>
EOF
)
  if [ ! -f "$PLIST" ] || [ "$(cat "$PLIST")" != "$want" ]; then
    printf '%s\n' "$want" > "$PLIST"
    launchctl bootout "gui/$UID/com.rift.agent" >/dev/null 2>&1 || true
    launchctl bootstrap "gui/$UID" "$PLIST"
  elif ! launchctl print "gui/$UID/com.rift.agent" >/dev/null 2>&1; then
    launchctl bootstrap "gui/$UID" "$PLIST"
  fi
}

connectivity() {
  bold "Connectivity"
  local ts
  ts=$(find_tailscale) || die "Tailscale CLI not found. Install the Tailscale Mac app, log in, then enable Settings → CLI integration."
  local status
  status=$("$ts" status --json 2>/dev/null) || die "Tailscale isn't running. Open the Tailscale app and log in."
  local state dns login
  state=$(printf '%s' "$status" | "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);console.log(j.BackendState)})')
  [ "$state" = "Running" ] || die "Tailscale is $state. Connect it from the menu bar."
  dns=$(printf '%s' "$status" | "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);console.log((j.Self.DNSName||"").replace(/\.$/,""))})')
  login=$(printf '%s' "$status" | "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);const u=j.User&&j.User[j.Self.UserID];console.log(u?u.LoginName:"")})')
  ok "Tailscale up: $dns"

  [ -f "$AGENT/dist/cli.js" ] || die "Agent not built yet. Run: scripts/setup.sh --install"
  # Only accept WebSocket upgrades that tailscale serve attributes to your own login.
  local before after
  before=$(cat "$RIFT_HOME/config.json" 2>/dev/null || true)
  if [ -n "$login" ]; then RIFT_HOME="$RIFT_HOME" "$NODE" "$AGENT/dist/cli.js" config set tailscaleLogin "$login" >/dev/null; fi
  after=$(cat "$RIFT_HOME/config.json" 2>/dev/null || true)
  install_launch_agent
  # Restart when the config changed or a fresh build was just installed (the old process lacks new routes).
  { [ "$before" = "$after" ] && [ -z "${RIFT_REBUILT:-}" ]; } || launchctl kickstart -k "gui/$UID/com.rift.agent" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do curl -fs "http://127.0.0.1:$PORT/healthz" >/dev/null && break; sleep 1; done
  curl -fs "http://127.0.0.1:$PORT/healthz" >/dev/null || die "Agent didn't start. See $RIFT_HOME/logs/agent.log"
  ok "Rift agent running (LaunchAgent com.rift.agent, logs in $RIFT_HOME/logs)"

  if ! "$ts" serve status --json 2>/dev/null | grep -q "127.0.0.1:$PORT"; then
    # If Serve isn't enabled on the tailnet, the CLI prints an approval link and waits: show it.
    local out
    out=$(timeout 20 "$ts" serve --bg --https=443 "http://127.0.0.1:$PORT" 2>&1) || true
    if printf '%s' "$out" | grep -q "not enabled"; then
      fail "Serve/HTTPS isn't enabled on your tailnet yet. Approve it here, then rerun scripts/setup.sh:"
      printf '%s\n' "$out" | grep -Eo 'https://login\.tailscale\.com[^ ]*' | sed 's/^/      /'
      exit 1
    fi
    "$ts" serve status --json 2>/dev/null | grep -q "127.0.0.1:$PORT" || die "tailscale serve failed: $out"
  fi
  ok "tailscale serve: https://$dns → 127.0.0.1:$PORT (tailnet only, never funnel)"

  printf '  … checking https://%s (the first certificate can take up to a minute)\n' "$dns"
  local reachable=0
  for _ in $(seq 1 45); do
    if curl -fs --max-time 5 "https://$dns/healthz" >/dev/null 2>&1; then reachable=1; break; fi
    sleep 2
  done
  if [ $reachable = 1 ]; then ok "reachable over your tailnet"; else
    fail "https://$dns isn't answering. Enable HTTPS certificates: login.tailscale.com/admin/dns → HTTPS Certificates, then rerun."
    exit 1
  fi

  local sleepmins
  sleepmins=$(pmset -g | awk '/^ *sleep /{print $2}')
  [ "$sleepmins" = "0" ] || printf '  \033[33m!\033[0m Mac sleeps after %s min idle; Rift holds a keep-awake assertion while running. Keep a MacBook lid open (or on power + external display).\n' "$sleepmins"

  echo
  "$NODE" "$AGENT/dist/cli.js" pair
}

case "${1:-}" in
  --install) install_deps; RIFT_REBUILT=1 connectivity ;;
  --full) "$NODE" "$AGENT/dist/cli.js" doctor --full ;;
  ""|--connect) connectivity ;;
  *) echo "usage: $0 [--install|--full]"; exit 2 ;;
esac
