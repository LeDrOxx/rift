#!/bin/bash
# Builds Rift (release) and installs it on your iPhone with free Apple signing.
# Free "Personal Team" builds expire after 7 days — rerun this (iPhone on the same Wi-Fi as the
# Mac, or by cable). The agent reminds you a day before expiry.
#
# One-time: open app/ios/Runner.xcworkspace in Xcode → Runner target → Signing & Capabilities →
# Team: "<your name> (Personal Team)". Turn on Developer Mode on the iPhone.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/app"
RIFT_HOME="${RIFT_HOME:-$HOME/.rift}"

echo "Looking for your iPhone…"
DEVICES_JSON=$(mktemp)
xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null 2>&1 || true
DEVICE=$(/usr/bin/python3 - "$DEVICES_JSON" <<'EOF'
import json, sys
try:
    devs = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devs = []
for d in devs:
    hw = d.get("hardwareProperties", {})
    if hw.get("platform") == "iOS" and hw.get("deviceType") == "iPhone" and d.get("connectionProperties", {}).get("pairingState") == "paired":
        print(d["identifier"]); break
EOF
)
rm -f "$DEVICES_JSON"
[ -n "$DEVICE" ] || { echo "No paired iPhone found. Connect it by cable once (Trust This Computer), or put it on the same Wi-Fi."; exit 1; }
echo "Found iPhone: $DEVICE"

(cd "$APP" && flutter build ios --release)
BUNDLE="$APP/build/ios/iphoneos/Runner.app"
xcrun devicectl device install app --device "$DEVICE" "$BUNDLE"

# Remember when this free-signing build expires so the agent can remind us.
EXP=$(security cms -D -i "$BUNDLE/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null || true)
if [ -n "$EXP" ]; then
  mkdir -p "$RIFT_HOME" && printf '%s\n' "$EXP" > "$RIFT_HOME/app-expiry"
  echo "Installed. This build expires: $EXP"
else
  echo "Installed."
fi
echo "First install only: on the iPhone open Settings → General → VPN & Device Management and trust your developer certificate."
