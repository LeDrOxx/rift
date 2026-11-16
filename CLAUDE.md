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

## Checks
- Agent: `cd agent && npx tsc -p . --noEmit && RIFT_SKIP_ACCOUNT=1 npm test`
- App: `cd app && flutter analyze`
- Video pipeline without a phone: `cd agent && npx tsx dev/stream-loopback.mts ios <udid>` (or `android emulator-5554`, or `web phone`)

## Packaging (VS Code extension with the agent inside)
- `cd vscode && npm run package:win` → `rift-win32-x64.vsix`. `dev/stage-agent.mjs --target <os-cpu>` builds `vscode/runtime/` (Node, agent dist, production deps for that platform, scrcpy jar). On first activation `src/install.ts` copies it to `~/.rift/runtime/<version>` and registers a login service (HKCU Run key, no admin needed / LaunchAgent / systemd user unit). Bump `agent/package.json` version to ship an agent update.
- The SDK's Claude Code binary package (~350 MB) is left out; packaged agents run the user's own `claude` (`agent/src/claudeBin.ts`).
- `rift setup --json [--fix]` (`agent/src/setup.ts`) drives the "Get started with Rift" walkthrough. `hello` returns `host` and `capabilities` (no `ios-sim` off macOS).

## Gotchas
- scrcpy-server and our client must match exactly (v5.0.1, SHA-256 pinned in `stream/scrcpySource.ts` and `scripts/setup.sh`).
- node-datachannel's ESM build has no default export, so use named imports. Keep JS references to tracks and channels or they get garbage-collected.
- Web preview: Rift's Chrome is driven over `--remote-debugging-pipe` (no port). Keep it that way. Screencast frames only come on change, so `BrowserSource` re-feeds the last JPEG at a steady rate to keep ffmpeg's 1 s keyframes flowing; ffmpeg needs `-flush_packets 1` or frames stall in the pipe buffer.
- claude.ai connectors: `strictMcpConfig` drops them, so `agent/src/connectors.ts` discovers them (a prompt-less probe, no setting sources) and passes them in `mcpServers`. They only stay deferred while `ToolSearch` is in `tools`; without it every request carries every schema (~70k tokens). Rift's own server sets `alwaysLoad`.
- Flutter debug builds launched without `flutter run` show a white screen in the simulator. Use `flutter run` or a release build.
