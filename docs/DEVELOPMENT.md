# Development

How to run, build and test Rift from source. For the product overview, see the [README](../README.md).

## Run from a checkout

**Prerequisites:**
- macOS with Node 22+. For mobile: Xcode, Flutter and the Android SDK (optional). For web: Google Chrome and ffmpeg (`--install` adds ffmpeg).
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

## Commands

| | |
|---|---|
| `rift pair` | new pairing QR (one-time code, expires in 5 min) |
| `rift devices` / `rift revoke <id>` | paired phones |
| `rift status` · `rift quota` | agent state, quota state |
| `rift doctor [--full]` | checks |
| `rift setup [--json] [--fix]` | the setup checks Rift Desktop runs |
| `rift preview-check <web\|android\|ios> [--boot]` | stream a preview through WebRTC for a few seconds and report frames |
| `scripts/reinstall-ios.sh` | weekly reinstall (same Wi-Fi or cable) |
| `scripts/uninstall.sh` | remove everything |

**Keep the Mac awake:** plugged in, lid open (or closed with an external display). The screen may lock and the display may sleep.

## Build Rift Desktop

`cd desktop && npm install && npm run dist:mac` (or `dist:mac-intel`, `dist:win`). This stages the agent runtime for that platform (`scripts/stage-agent.mjs`) and builds the installer in `desktop/release/`. Set `RIFT_UPDATE_URL` to an HTTPS folder with the release files to turn on auto-update. UI work without Electron: serve `desktop/` and open `dev/preview.html` (mocked API).

## JetBrains plugin (PhpStorm, IntelliJ IDEA, WebStorm...)
The JetBrains plugin is chat-only like the VS Code extension. It displays the chat panel inside the IDE using JCEF and connects directly to the local Rift agent.

Build: `cd jetbrains && ./gradlew buildPlugin` → `build/distributions/*.zip`. Install in your IDE via **Settings › Plugins › ⚙ › Install Plugin from Disk…**. Works in 2025.1+ IDEs, including Android Studio, but the chat needs JCEF: Android Studio's bundled runtime ships without it, so switch it with **Choose Boot Java Runtime for the IDE** (a JBR "with JCEF").

Try it in an installed IDE: `./gradlew runLocalIde -PlocalIde="/Applications/Android Studio.app"`. Verify against one too: `RIFT_VERIFY_IDE=<path> ./gradlew verifyPlugin`.

## Checks

- Agent: `cd agent && npx tsc -p . --noEmit && RIFT_SKIP_ACCOUNT=1 npm test`
- App: `cd app && flutter analyze`
- Video pipeline without a phone: `cd agent && npx tsx dev/stream-loopback.mts <ios|android> <id>` or `web <phone|tablet|laptop|desktop>`

## Layout
- `agent/`: TypeScript daemon (`src/server.ts` RPC, `sessions.ts` Claude, `quota.ts`, `git.ts`, `stream/` video)
- `agent/src/services.ts`: dev servers and backends; `stream/browser.ts` + `browserSource.ts`: the web preview (Chrome over CDP → ffmpeg → H.264)
- `app/`: Flutter app (`lib/features/{pair,onboarding,home,chat,changes,device,preview,settings}`)
- `protocol/PROTOCOL.md`: wire protocol
- `desktop/`: Rift Desktop (Electron): agent install and control, setup, pairing, preview checks, logs, tray, auto-update
- `shared/`: code bundled into both the desktop app and the VS Code extension (local agent access)
- `vscode/`: chat-only VS Code extension
- `jetbrains/`: chat-only JetBrains plugin (PhpStorm, IntelliJ IDEA, etc.)
- `scripts/`: setup, reinstall, uninstall, `stage-agent.mjs`
