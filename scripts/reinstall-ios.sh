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

# The 7 days count from when the provisioning profile was created, and Xcode reuses its cached
# profile while it is still valid. Set Rift's cached profiles aside so the build has to get a new one.
APP_IDS=$(plutil -convert json -o - "$APP/ios/Runner.xcodeproj/project.pbxproj" | /usr/bin/python3 -c '
import json, sys
objs = json.load(sys.stdin)["objects"]
for t in objs.values():
    if t.get("isa") == "PBXNativeTarget" and t.get("name") == "Runner":
        for c in objs[t["buildConfigurationList"]]["buildConfigurations"]:
            if objs[c]["name"] == "Release":
                s = objs[c]["buildSettings"]
                print(s.get("PRODUCT_BUNDLE_IDENTIFIER", ""), s.get("DEVELOPMENT_TEAM", ""))
')
read -r BUNDLE_ID TEAM_ID <<< "$APP_IDS"
case "$BUNDLE_ID" in
  ''|*[!A-Za-z0-9.-]*) echo "Couldn't read Rift's bundle ID from the Xcode project."; exit 1 ;;
esac

OLD_PROFILES="$RIFT_HOME/old-profiles"
MOVED_FROM=()
MOVED_TO=()

restore_profiles() {
  local i=0
  while [ "$i" -lt "${#MOVED_FROM[@]}" ]; do
    if [ -e "${MOVED_FROM[$i]}" ]; then
      echo "Not restoring ${MOVED_TO[$i]}: ${MOVED_FROM[$i]} already exists."
    else
      mv "${MOVED_TO[$i]}" "${MOVED_FROM[$i]}" && echo "Restored profile: ${MOVED_FROM[$i]}" || true
    fi
    i=$((i + 1))
  done
  MOVED_FROM=()
  MOVED_TO=()
}
trap restore_profiles EXIT  # also covers Ctrl-C during the build

for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  for profile in "$dir"/*.mobileprovision; do
    [ -f "$profile" ] || continue
    app_id=$(security cms -D -i "$profile" 2>/dev/null | plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null) || continue
    # app_id is <TEAMID>.<bundle id>; the second pattern is Rift's own extensions.
    case "${app_id#*.}" in
      "$BUNDLE_ID"|"$BUNDLE_ID".*) ;;
      *) continue ;;
    esac
    [ -z "$TEAM_ID" ] || [ "${app_id%%.*}" = "$TEAM_ID" ] || continue
    mkdir -p "$OLD_PROFILES"
    dest="$OLD_PROFILES/$(basename "$profile")"
    n=1
    while [ -e "$dest" ]; do dest="$OLD_PROFILES/$n-$(basename "$profile")"; n=$((n + 1)); done
    mv "$profile" "$dest"
    MOVED_FROM+=("$profile")
    MOVED_TO+=("$dest")
    echo "Moved old profile ($app_id): $profile -> $dest"
  done
done

BUILD_STATUS=0
(cd "$APP" && flutter build ios --release) || BUILD_STATUS=$?
if [ "$BUILD_STATUS" -ne 0 ]; then
  echo "Build failed (exit $BUILD_STATUS)."
  restore_profiles
  echo "If it's a signing error: check that this Mac is online and your Apple ID is signed in under Xcode → Settings → Accounts."
  exit "$BUILD_STATUS"
fi
trap - EXIT

BUNDLE="$APP/build/ios/iphoneos/Runner.app"
EXP=$(security cms -D -i "$BUNDLE/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null || true)
EXP_SECS=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$EXP" +%s 2>/dev/null || true)
if [ -z "$EXP_SECS" ]; then
  echo "WARNING: couldn't read the new build's expiry date, so the 7-day renewal is not confirmed."
elif [ $((EXP_SECS - $(date +%s))) -lt $((6 * 86400)) ]; then
  echo "WARNING: the provisioning profile was NOT renewed. This build expires $EXP. Installing it anyway."
fi

xcrun devicectl device install app --device "$DEVICE" "$BUNDLE"

# Remember when this free-signing build expires so the agent can remind us.
if [ -n "$EXP" ]; then
  mkdir -p "$RIFT_HOME" && printf '%s\n' "$EXP" > "$RIFT_HOME/app-expiry"
  echo "Installed. This build expires: $EXP"
else
  echo "Installed."
fi
echo "First install only: on the iPhone open Settings → General → VPN & Device Management and trust your developer certificate."
