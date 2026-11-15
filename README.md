# Rift

Code on your Mac from your iPhone, from any network. You can chat with Claude Code, review the changed files, and watch and control the iOS Simulator or Android emulator live, all in one app.

```
iPhone (Rift app) ──Tailscale──► Mac: rift agent ──► Claude Agent SDK (your Claude login)
   Chat · Changes · Device          git snapshots · flutter run · idb / scrcpy → WebRTC
```

- **Your Claude subscription, no API keys.** The agent removes API-key variables from Claude's environment and refuses to run if a key would be used.
- **Quota guard.** When the plan limit is hit, or the account would start using extra paid usage, prompting stops and your phone is notified. It resumes only after the reset time.
- **Mirroring works with the Mac locked.** Video comes from the simulator or emulator itself (idb_companion / scrcpy-server), not from the Mac screen.
- **Routine actions use no quota.** Boot, run, hot reload, diffs, commit and push are buttons. Auto hot reload runs after Claude edits Dart files.

## Setup

**Prerequisites:**
- macOS with Xcode, Flutter, the Android SDK (optional) and Node 22+.
- Claude Code logged in (`claude`, then `/login`).
- Tailscale on the Mac and the iPhone, logged in to the same account, with **HTTPS Certificates** enabled at login.tailscale.com/admin/dns.

**Steps:**
1. Run `scripts/setup.sh --install` the first time. It builds the agent, fetches scrcpy-server (checksum-verified), installs idb-companion and the `rift` command, starts the agent as a LaunchAgent, runs `tailscale serve`, and prints the pairing QR code.
2. Run `scripts/setup.sh` any time after that. It only checks connectivity and prints a fresh QR code.
3. Run `scripts/setup.sh --full` for the full environment check (`rift doctor --full`).
4. Install the app on the iPhone:
   - One time: open `app/ios/Runner.xcworkspace`, then Runner → Signing → choose your Personal Team.
   - Run `scripts/reinstall-ios.sh`. With free signing the app expires after 7 days; the agent reminds you a day before.
5. Optional notifications: install **ntfy** on the iPhone and subscribe to the topic printed by `rift pair`. The app's Settings screen has a one-tap subscribe link.

## Everyday

| | |
|---|---|
| `rift pair` | new pairing QR (one-time code, expires in 5 min) |
| `rift devices` / `rift revoke <id>` | paired phones |
| `rift status` · `rift quota` | agent state, quota state |
| `rift doctor [--full]` | checks |
| `scripts/reinstall-ios.sh` | weekly reinstall (same Wi-Fi or cable) |
| `scripts/uninstall.sh` | remove everything |

**Keep the Mac awake:** plugged in, lid open (or closed with an external display). The screen may lock and the display may sleep.

## Security
- The agent listens on `127.0.0.1` only. The phone reaches it solely through `tailscale serve` inside your tailnet, which also requires your Tailscale login, never Funnel.
- Device tokens are random 256-bit values; only their hashes are stored. Revoke them with `rift revoke`.
- Projects can only be opened inside `allowedRoots` (`~/.rift/config.json`, default `~/Workspace` and `~/StudioProjects`). Symlink escapes are blocked.
- Claude asks before running tools (permission mode "Ask" by default), and the app is locked with Face ID.
- Notifications carry generic text only. They pass through ntfy.sh.

## Layout
- `agent/`: TypeScript daemon (`src/server.ts` RPC, `sessions.ts` Claude, `quota.ts`, `git.ts`, `stream/` video)
- `app/`: Flutter app (`lib/features/{pair,home,chat,changes,device,settings}`)
- `protocol/PROTOCOL.md`: wire protocol
- `scripts/`: setup, reinstall, uninstall

Development: `cd agent && npm test` (17 tests) · `npx tsx dev/stream-loopback.mts <ios|android> <id>` (video pipeline without a phone) · `cd app && flutter analyze`.
