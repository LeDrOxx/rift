# Rift — notes for Claude

Monorepo: `agent/` (TypeScript, Node 22+, ESM) and `app/` (Flutter, iOS first). See README.md and protocol/PROTOCOL.md.

## Rules
- **Never introduce API-key auth.** Claude sessions must use the Mac's subscription login: `subscriptionEnv()` strips `ANTHROPIC_*` and 3P provider vars, and `Session.handle` rejects a non-subscription `apiKeySource`.
- **Guardrails:** every SDK `query()` takes `sessionGuardrails(cfg)` (pinned model via `pinModel`, `maxTurns`, a fixed `tools` list, `strictMcpConfig`). Don't pass version-less model aliases or widen the tool list by default. Compare costs with `npx tsx dev/usage-compare.mts <project>`.
- **Quota:** route any new limit signal through `QuotaGuard` (`agent/src/quota.ts`). Never auto-resume prompting.
- **Network:** the agent binds `127.0.0.1` only. Don't add listeners on other interfaces. idb_companion uses a Unix socket. WebRTC binds the Tailscale IP.
- **Subprocesses:** always `execFile`/`spawn` with argument arrays, never shell strings. Validate paths with `Projects.assertAllowed` / `git.safeRel`. Developer tools go through `spawnTool`/`run` (`agent/src/proc.ts`): on Windows, `.cmd`/`.bat` launchers (flutter, gradlew) are the one case that runs via `cmd.exe`, only inside `resolveCmd`, which refuses arguments cmd.exe could interpret. Stop process trees with `killTree`.
- **Notifications** (ntfy) carry generic text only: no code, commands or file paths.
- **Protocol changes:** update `protocol/PROTOCOL.md` and bump `PROTOCOL_VERSION` (agent `config.ts`, app `rpc_client.dart`) when a change is breaking.
- **Version bumps:** every feature-level change bumps the patch version of each package it touches, in the same change: `agent/package.json` (always, if the agent changed), `desktop/package.json`, `app/pubspec.yaml`, `vscode/package.json`, `jetbrains` plugin version. Rift Desktop only reinstalls the bundled agent when its version is newer than the installed one (`desktop/src/main/installer.ts`), so an unbumped agent keeps running the old code. **`agent` and `desktop` always share the same version:** when either changes, bump both to the same number (`desktop/build.mjs` refuses to build otherwise).

## Checks
- Agent: `cd agent && npx tsc -p . --noEmit && RIFT_SKIP_ACCOUNT=1 npm test`
- App: `cd app && flutter analyze`
- Video pipeline without a phone: `cd agent && npx tsx dev/stream-loopback.mts ios <udid>` (or `android emulator-5554`, or `web phone`)

## Packaging (Rift Desktop with the agent inside)
- `cd desktop && npm run dist:mac|dist:mac-intel|dist:win` → installer in `desktop/release/`. `npm run dist:mac-local` skips signing and the dmg (just `release/mac-arm64/Rift.app`) for local testing. `scripts/stage-agent.mjs --target <os-cpu> --out desktop/runtime` builds the runtime (Node, agent dist, production deps for that platform, scrcpy jar), shipped as `extraResources`. One arch per build.
- On launch `desktop/src/main/installer.ts` copies it to `~/.rift/runtime/<version>` and registers a login service (HKCU Run key, no admin needed / LaunchAgent / systemd user unit). On macOS the agent's Node is `Rift Agent.app` (`com.rift.agent`), built by `stage-agent.mjs` and installed at the fixed path `~/.rift/Rift Agent.app`, so privacy permissions show "Rift Agent" and survive updates. Keep its contents identical between releases (no agent version in its Info.plist): with ad-hoc signing any change resets the permissions. Stop on macOS = `launchctl bootout` (KeepAlive would relaunch). Bump `agent/package.json` version to ship an agent update; the app asks before restarting the agent onto it.
- The SDK's Claude Code binary package (~350 MB) is left out; packaged agents run the user's own `claude` (`agent/src/claudeBin.ts`).
- The desktop app talks to the agent through the admin socket/pipe (`shared/agentLocal.ts`): `/status`, `/connections`, `/streams`, `/preview-check`, `/settings`, `/pair-link`, `/running-devices` (tray menu; `/devices` is the paired phones). Its Chats view and chat window (free chats in the home folder) also use the agent WebSocket via `shared/agentClient.ts` (shared with the VS Code extension; `hello.client: desktop`). The chat window reuses `vscode/webview` (bundled into `desktop/dist/chat`) through `src/preload/chat-preload.ts`. Renderers are sandboxed; every call goes through a preload.
- Terminal (`agent/src/terminal.ts`) uses node-pty prebuilds (macOS/Windows; none on Linux, so the `terminal` capability is dropped there). The macOS temperature comes from `agent/native/rift-sensors.swift`, compiled by `stage-agent.mjs` (dev: built on demand into `~/.rift/bin`).
- Actions (`agent/src/actions.ts`, controls in `controls.ts`) use `agent/native/rift-control.swift` (built the same way) and `rift-control.ps1` on Windows. Scripts with `window` run in a Terminal/PowerShell window (`windowRun.ts`): the agent isn't its parent, so they talk through files in a per-run folder (macOS: `native/window-host.mjs` runs the script in a pty of its own and links it to the agent over a socket there, for the live log and `actions.input`; never log what is typed); once `exit` is there the process is the user's own prompt, never signal it. Home screen widgets call `POST /actions/run` with their own token (`auth.ts`), which can only run `widget` actions that don't ask first. On iOS the app and `app/ios/RiftWidget` share it through a keychain access group, not App Groups (free Apple IDs can't use those).
- `rift setup --json [--fix]` (`agent/src/setup.ts`) drives the Setup view; steps carry `detail` (command + output) and `code`. `manageServe` makes the agent restore `tailscale serve` at startup. `hello` returns `host` and `capabilities` (no `ios-sim` off macOS).
- The VS Code extension is chat-only (one universal vsix): no bundled agent; when the agent is down it points to Rift Desktop.
- JetBrains plugin (`jetbrains/`) is chat-only like the VS Code extension; `./gradlew buildPlugin` → `build/distributions/*.zip`.

## Gotchas
- Icons: one IconMCP set (thin outline, MIT) in `app/assets/icons/*.svg`, used by the phone app (`AppIcon`/`AppIcons`, `app/lib/core/app_icons.dart`) and, via `node scripts/gen-icons.mjs` → `shared/icons.ts`, by Desktop and the chat webview. To add one, fetch it from IconMCP (`get_icon`, default style) into that folder, then add the Dart constant and regenerate.
- scrcpy-server and our client must match exactly (v5.0.1, SHA-256 pinned in `stream/scrcpySource.ts` and `scripts/setup.sh`).
- node-datachannel's ESM build has no default export, so use named imports. Keep JS references to tracks and channels or they get garbage-collected.
- Web preview: Rift's Chrome is driven over `--remote-debugging-pipe` (no port). Keep it that way. Screencast frames only come on change, so `BrowserSource` re-feeds the last JPEG at a steady rate to keep ffmpeg's 1 s keyframes flowing; ffmpeg needs `-flush_packets 1` or frames stall in the pipe buffer.
- claude.ai connectors: `strictMcpConfig` drops them, so `agent/src/connectors.ts` discovers them (a prompt-less probe, no setting sources) and passes them in `mcpServers`. They only stay deferred while `ToolSearch` is in `tools`; without it every request carries every schema (~70k tokens). Rift's own server sets `alwaysLoad`.
- Flutter debug builds launched without `flutter run` show a white screen in the simulator. Use `flutter run` or a release build.
