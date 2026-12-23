# Rift

Code on your Mac from your iPhone, from any network. You can chat with Claude Code, review the changed files, and watch and control the iOS Simulator or Android emulator live, all in one app. For web projects you instead run your dev servers and backends and get a live Chrome preview of the page at phone, tablet, laptop or desktop size.

```
iPhone (Rift app) ──Tailscale──► Mac: rift agent ──► Claude Agent SDK (your Claude login)
   Chat · Changes · Preview         git snapshots · flutter run / dev servers · idb / scrcpy / headless Chrome → WebRTC
```

- **Your Claude subscription, no API keys.** The agent removes API-key variables from Claude's environment and refuses to run if a key would be used.
- **Quota guard.** When the plan limit is hit, or the account would start using extra paid usage, prompting stops and your phone is notified. It resumes only after the reset time.
- **Mirroring works with the Mac locked.** Video comes from the simulator or emulator itself (idb_companion / scrcpy-server), not from the Mac screen.
- **Web projects too.** At onboarding you pick what you build (mobile, web or both). Web projects get their `dev` scripts (or `.rift/services.json`) as start/stop buttons with logs, and a Chrome page on the Mac streamed to the phone, with a size picker for responsive checks. Claude can read the page's console errors and take screenshots.
- **Routine actions use no quota.** Boot, run, hot reload, diffs, commit and push are buttons. Auto hot reload runs after Claude edits Dart files.

## Setup

**With Rift Desktop (macOS, Windows):** install the Rift desktop app and the phone app. Rift Desktop installs the agent as a login service, then walks you through Tailscale, secure access (`tailscale serve`, including HTTPS certificates), pairing your phone, a live connection check and a preview check (real video through WebRTC). Every step has a button that does the work and a Details panel with the exact command and its output. The tray / menu bar icon starts, stops and restarts the agent, and opens logs and diagnostics. The VS Code extension is optional: it adds Claude chat in VS Code and expects the agent from Rift Desktop.

Build it: `cd desktop && npm install && npm run dist:mac` (or `dist:mac-intel`, `dist:win`). This stages the agent runtime for that platform (`scripts/stage-agent.mjs`) and builds the installer in `desktop/release/`. Set `RIFT_UPDATE_URL` to an HTTPS folder with the release files to turn on auto-update. UI work without Electron: serve `desktop/` and open `dev/preview.html` (mocked API).

### JetBrains plugin (PhpStorm, IntelliJ IDEA, WebStorm...)
The JetBrains plugin is chat-only like the VS Code extension. It displays the chat panel inside the IDE using JCEF and connects directly to the local Rift agent.

Build: `cd jetbrains && ./gradlew buildPlugin` → `build/distributions/*.zip`. Install in your IDE via **Settings › Plugins › ⚙ › Install Plugin from Disk…**. Works in 2025.1+ IDEs, including Android Studio, but the chat needs JCEF: Android Studio's bundled runtime ships without it, so switch it with **Choose Boot Java Runtime for the IDE** (a JBR "with JCEF").

Try it in an installed IDE: `./gradlew runLocalIde -PlocalIde="/Applications/Android Studio.app"`. Verify against one too: `RIFT_VERIFY_IDE=<path> ./gradlew verifyPlugin`.

**From a checkout (developers), prerequisites:**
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

## Everyday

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

## Security
- The agent listens on `127.0.0.1` only. The phone reaches it solely through `tailscale serve` inside your tailnet, which also requires your Tailscale login, never Funnel.
- Device tokens are random 256-bit values; only their hashes are stored. Revoke them with `rift revoke`.
- Projects can only be opened inside `allowedRoots` (`~/.rift/config.json`, default `~/Workspace` and `~/StudioProjects`). Symlink escapes are blocked.
- Claude asks before running tools (permission mode "Ask" by default), and the app is locked with Face ID.
- Notifications carry generic text only. They pass through ntfy.sh.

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

Development: `cd agent && npm test` (65 tests) · `npx tsx dev/stream-loopback.mts <ios|android> <id>` or `web <phone|tablet|laptop|desktop>` (video pipeline without a phone) · `cd app && flutter analyze`.

## Contributing and license

Contributions are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

Rift is free to use, including at work. Its source is public, but it is **not open source**: you may not sell it, redistribute it or reuse its code in other projects. See [LICENSE](LICENSE). Third-party components keep their own licenses ([THIRD_PARTY.md](THIRD_PARTY.md)).
