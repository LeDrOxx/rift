#!/bin/bash
# Rebuilds everything from this checkout and installs it on this Mac + the paired iPhone:
#   1. Rift Desktop (unsigned local build, agent runtime inside) → /Applications/Rift.app
#   2. The agent runtime → ~/.rift/runtime/<version>, its Node → ~/.rift/Rift Agent.app
#   3. The iPhone app (scripts/reinstall-ios.sh)
#   4. Restarts the agent onto the new runtime (last, so a Rift terminal running this survives
#      until the end), rolls back to the previous runtime if it doesn't stay up, reopens Rift.
#
# Safe to start from Rift's own terminal: it detaches itself and logs to ~/.rift/logs/update.log.
#   scripts/update-local.sh            detach and run
#   scripts/update-local.sh --skip-ios skip the iPhone step
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$HOME/.rift/logs/update.log"

if [ "${RIFT_UPDATE_CHILD:-}" != 1 ]; then
  mkdir -p "$(dirname "$LOG")"
  RIFT_UPDATE_CHILD=1 nohup "$0" "$@" >"$LOG" 2>&1 </dev/null &
  disown
  echo "Update running in the background. Follow it with:  tail -f $LOG"
  exit 0
fi
trap '' HUP
step() { printf '\n=== %s  %s\n' "$(date +%H:%M:%S)" "$*"; }

LABEL=com.rift.agent
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
VERSION=$(node -p "require('$ROOT/agent/package.json').version")
NEW="$HOME/.rift/runtime/$VERSION"
AGENT_APP="$HOME/.rift/Rift Agent.app"   # fixed path: macOS permissions stick to it
OLD_PLIST=$(mktemp)
cp "$PLIST" "$OLD_PLIST"

step "Building Rift Desktop + agent runtime $VERSION"
(cd "$ROOT/desktop" && npm run dist:mac-local)
APP_BUILD="$ROOT/desktop/release/mac-arm64/Rift.app"
[ -d "$APP_BUILD" ] || { echo "Build output missing: $APP_BUILD"; exit 1; }

step "Installing agent runtime → $NEW"
rm -rf "$NEW.tmp"
ditto "$ROOT/desktop/runtime" "$NEW.tmp"
"$NEW.tmp/node/Rift Agent.app/Contents/MacOS/rift-agent" -e "process.exit(0)"   # the bundled Node runs on this Mac
rm -rf "$AGENT_APP.old"
if ! diff -rq "$NEW.tmp/node/Rift Agent.app" "$AGENT_APP" >/dev/null 2>&1; then
  [ ! -d "$AGENT_APP" ] || mv "$AGENT_APP" "$AGENT_APP.old"
  mv "$NEW.tmp/node/Rift Agent.app" "$AGENT_APP"
else
  rm -rf "$NEW.tmp/node/Rift Agent.app"
fi
rm -rf "$NEW" && mv "$NEW.tmp" "$NEW"

step "Installing Rift Desktop → /Applications/Rift.app"
osascript -e 'quit app "Rift"' 2>/dev/null || true
for _ in $(seq 20); do pgrep -xq Rift || break; sleep 0.5; done
rm -rf /Applications/Rift.app
ditto "$APP_BUILD" /Applications/Rift.app

if [[ " $* " != *" --skip-ios "* ]]; then
  step "Reinstalling the iPhone app"
  "$ROOT/scripts/reinstall-ios.sh" || echo "iPhone install failed (see above); carrying on with the agent."
fi

step "Restarting the agent on $VERSION"
/usr/bin/sed -i '' -E "s#/\.rift/runtime/[^/]+/#/.rift/runtime/$VERSION/#g" "$PLIST"
# Installs from before "Rift Agent.app" ran runtime/<version>/node/bin/node.
/usr/bin/sed -i '' -E "s#/\.rift/runtime/[^/]+/node/bin/node<#/.rift/Rift Agent.app/Contents/MacOS/rift-agent<#" "$PLIST"
restart() {
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  for _ in $(seq 40); do launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break; sleep 0.25; done
  for _ in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null && return 0; sleep 1; done
  launchctl kickstart -k "$DOMAIN/$LABEL"
}
restart
sleep 10
if pgrep -f "/.rift/runtime/$VERSION/agent/dist/cli.js serve" >/dev/null; then
  echo "Agent $VERSION is running."
  rm -rf "$AGENT_APP.old"
else
  echo "Agent $VERSION did not stay up — rolling back. Last log lines:"
  tail -20 "$HOME/.rift/logs/agent.log" || true
  cp "$OLD_PLIST" "$PLIST"
  if [ -d "$AGENT_APP.old" ]; then rm -rf "$AGENT_APP" && mv "$AGENT_APP.old" "$AGENT_APP"; fi
  restart
fi

step "Reopening Rift Desktop"
open -a /Applications/Rift.app || true
step "Done"
