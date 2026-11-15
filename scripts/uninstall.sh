#!/bin/bash
# Removes the Rift LaunchAgent, the tailscale serve mapping, the `rift` command and (optionally) ~/.rift.
set -uo pipefail
PLIST="$HOME/Library/LaunchAgents/com.rift.agent.plist"
launchctl bootout "gui/$UID/com.rift.agent" >/dev/null 2>&1 && echo "✓ agent stopped"
rm -f "$PLIST" && echo "✓ LaunchAgent removed"
for t in tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
  if command -v "$t" >/dev/null 2>&1; then "$t" serve --https=443 off >/dev/null 2>&1 && echo "✓ tailscale serve mapping removed"; break; fi
done
rm -f "$HOME/.local/bin/rift" && echo "✓ rift command removed"
read -r -p "Also delete ~/.rift (paired phones, chat history, settings)? [y/N] " a
if [ "$a" = "y" ] || [ "$a" = "Y" ]; then rm -rf "$HOME/.rift" && echo "✓ ~/.rift deleted"; fi
