# Rift protocol (v1)

The phone talks to the agent over one WebSocket: `wss://<mac>.<tailnet>.ts.net/ws`. `tailscale serve` terminates TLS and proxies to `127.0.0.1:7878`.

Messages are JSON-RPC 2.0. Requests carry an `id`. Server pushes are notifications:

- `event`: everything in the event log. Fields: `{ seq, ts, type, sessionId?, project?, data }`. `seq` is `0` for transient events, which are never replayed. Durable events have increasing seqs, and the phone tracks the highest one it has seen.
- `webrtc.signal`: the offer and ICE candidates for this connection's video peer.

Errors use string codes: `{ code, message, data? }`.

## Handshake
1. `hello { protocolVersion: 1 }` → `{ paired: false }`. Without a token, only `pair.claim` is allowed.
2. `pair.claim { code, deviceName }` → `{ deviceId, token }`. The code comes from the QR (`rift://pair?host=…&code=…`), works once and expires after 5 minutes.
3. `hello { protocolVersion: 1, token, lastSeq?, client? }` → `{ paired: true, lastSeq, quota, account, settings, host, capabilities }`. `client` identifies the front-end (`phone` by default, `vscode`, or `jetbrains`). Durable events with `seq > lastSeq` are replayed right after this reply.

Both `hello` replies carry `host: {os, name}` (`os` is Node's platform: `darwin`, `win32`, `linux`) and `capabilities: string[]` (`android-emu`, `ios-sim`, `web-preview`, `services`, `attachments`, `launch-configs`). Clients hide features the agent doesn't list (no iOS Simulator on Windows or Linux). An agent without `capabilities` is older and supports everything its version had.

Both `hello` replies (and `status.get`) also carry `claude`: `ready`, `missing` (no Claude Code on the computer), `signed-out` (no Claude subscription login) or `unknown` (first check still running). Claude Code is optional: devices, previews, services and changes work without it. Clients show a "set up Claude Code" notice instead of the chat for `missing` and `signed-out`, and treat `unknown` or an absent field (older agents) as ready. `session.send` fails with `NO_CLAUDE` when Claude Code is missing.

Five failed attempts from one address cause a 60-second lockout. Mismatched versions get `PROTOCOL`.

## Methods
| Area | Methods |
|---|---|
| status | `status.get`, `app.visibility {foreground}` (notifications are suppressed while a phone is in the foreground) |
| projects | `projects.list`, `projects.browse {path?}`, `projects.open {path}` (→ `{project,isRepo,app,services,browser}`), `projects.createFlutter {root,name}`, `projects.clone {root,url,name?}` |
| files | `fs.list {project,path?}`, `fs.read {project,path}`, `fs.search {project,query,limit?}` → `[{path,dir}]` (for @-mentions), `fileIcons.get {names,haveFonts?}` → `{icons:{name: {kind:'img',src}\|{kind:'font',font,char,color?,size?}\|null},fonts:[{id,data,size?}]}` (icons from the computer's VS Code file icon theme, Seti by default; a trailing `/` in a name asks for a folder; `src` is a `data:` URI; `fonts` are base64 TrueType/OpenType, only those used and not listed in `haveFonts`; `null` = no icon, use your own) |
| sessions | `session.list {project}`, `session.start {project,resumeSdkId?}`, `session.resumeLast {project}`, `session.open {id}`, `session.send {id,text,images?,files?,uploads?}`, `session.configure {id,model?,effort?,permissionMode?}` → settings, `session.commands {id}` → `[{name,description,argumentHint}]`, `session.models {id}` → `[{value,resolvedModel?,displayName,description,supportedEffortLevels?}]`, `session.attachment {id,ref}` → `{ref,kind,name,mediaType,size,data}`, `session.interrupt {id}`, `session.history {id,beforeSeq?,limit?}`, `session.close {id}` |
| interactive | `permission.respond {sessionId,id,decision: allow\|always\|deny,message?}`, `question.answer {sessionId,id,answers}` |
| changes | `changes.get`, `changes.between {from,to}` (commit or snapshot hashes only), `changes.log {limit?}` → `{isRepo,commits:[{sha,parents,author,ts,subject,refs:[{name,kind: branch\|remote\|tag,current?}],graph:{col,ins,pass,outs}}],hasMore}` (branches, tags and remotes, newest first, at most 1000; `graph` is the lane layout, see *History graph*), `changes.show {sha}` → `{from,to,message,files}` (a commit against its first parent; `from`/`to` go straight into `changes.diff`), `changes.diff {file,from?,to?}`, `changes.discard {file}` → `{undo}`, `changes.undoDiscard {tree,file}`, `changes.commit {message,files?}`, `changes.push {force?}` (`force` = `--force-with-lease`; a non-fast-forward rejection fails with `PUSH_REJECTED`), `changes.init` (all take `project`) |
| git | `git.state` → `{branch,head,upstream,ahead,behind,op: merge\|rebase\|cherry-pick\|revert\|null,conflicts,stashes:[{index,message,ts}]}`, `git.checkout {ref,kind: branch\|remote\|commit}`, `git.branchCreate {name,at,checkout?}`, `git.branchRename {from,to}`, `git.branchDelete {name,force?}` (`NOT_MERGED` without `force`), `git.tagCreate {name,at,message?}`, `git.tagDelete {name}`, `git.merge {ref}`, `git.rebase {onto}`, `git.cherryPick {sha}`, `git.revert {sha}`, `git.reset {sha,mode: soft\|mixed\|hard}` → `{previous,stashed}`, `git.reword {sha,message,force?}` → `{sha,rewritten}`, `git.continue`, `git.abort`, `git.fetch`, `git.pull`, `git.stash {message?}`, `git.stashApply {index,pop?}`, `git.stashDrop {index}` (all take `project`; see *Git operations*) |
| devices | `devices.list {all?}` (default, per platform: the running simulators/emulators, or the most recently used one when none runs; `all: true` lists every simulator and emulator. `devices.changed` is also pushed when devices start or stop outside Rift), `devices.boot {id,headless?}`, `devices.shutdown {id}` |
| app | `app.configs {project}` → `{configs:[{name,cwd,program?,mode,args,env}],selected?}` (Dart configurations from `.vscode/launch.json`), `app.run {project,deviceId,release?,config?}` (`config` = launch configuration name, remembered per project; omitted = last picked or first; `''` = none), `app.reload {project,full?}`, `app.stop {project}`, `app.get {project}` |
| services | `services.list {project}` → `{services:[{name,cwd,command,env,source: rift\|package\|launch\|framework,rank?,state: starting\|running\|stopped\|crashed,url?,pid?,startedAt?,exitCode?}],errors}`, `services.start {project,name}`, `services.stop {project,name}`, `services.restart {project,name}`, `services.logs {project,name,limit?}` → `[{line,error,ts}]` (see *Services* below) |
| browser | `browser.open {project,url?,viewport?,quality?,restart?}` → `BrowserState`, `browser.get {project}`, `browser.viewport {project,viewport}`, `browser.navigate {project,url}`, `browser.back {project}`, `browser.reload {project}`, `browser.console {project,clear?}` → `[{ts,kind: console\|exception\|log\|network,level,text,url?}]`, `browser.close {project}` (see *Web preview* below) |
| stream | `stream.start {deviceId,quality,restart?}` (`restart: true` replaces the capture even if already streaming, e.g. a frozen picture), `stream.stop`, `stream.get`, `stream.connect`, `stream.answer {sdp}`, `stream.ice {candidate,mid}`, `stream.disconnect`, `stream.input {event}` (`event`: touch `{action,x,y,pointer?}`, text `{text}`, key `{key: enter|backspace|tab|escape|up|down|left|right|delete|space}`, button `{button: home|back|lock|volumeUp|volumeDown|rotate|appSwitch}`) |
| settings | `quota.get`, `settings.get`, `settings.set {permissionMode?,autoHotReload?,notifications?,previewMode?}` (broadcasts `settings.changed` with the new settings; `notifications: false` mutes phone pushes; `previewMode` is `mobile\|web\|both`, `null` until the user picks it at onboarding; settings also carry `browserAvailable`), `devices.paired`, `devices.revoke {id}` |

## Events
- **Chat:**
  - `user.message`, `assistant.delta` (transient), `assistant.message`
  - `tool.start {id,name,input,patch?,subagent,parentId?}`, `tool.result {id,isError,output,truncated,patch?,parentId?}`: `parentId` is the Task/Agent call a subagent's step belongs to. `patch` (file-editing tools: Edit, MultiEdit, Write, NotebookEdit) is `{path,added,removed,hunks:[{oldStart,newStart,lines}],created?,truncated?}`; lines keep their ` `/`-`/`+` prefix. On `tool.start` (and `permission.request`, and `session.transcript` tool items) it is rebuilt from the input, so `oldStart`/`newStart` are 0 (line numbers unknown); on `tool.result` it is Claude Code's real patch with line numbers and replaces the earlier one.
  - `tool.files {id,files:[patch],more?}`: files a Bash command changed (Rift snapshots the working tree around commands that aren't clearly read-only). `files` uses the `patch` shape plus `deleted?`; at most 10, `more` counts the rest. May arrive after `tool.result`. `session.transcript` tool items carry the same data as `changed` (and `more`), so they survive reopening a chat.
  - `permission.request {id,kind: permission|plan,toolName,input,patch?,canAlways}`, `question.request {id,questions}`, `permission.resolved`
  - `turn.result {subtype,isError,error?,durationMs,turns,usage?,costUsd?,models?}`: `costUsd` and `models` (`[{model,input,output,cacheRead,cacheWrite,costUsd}]`) are cumulative for the session (estimates, not billing). `subtype` `error_max_turns` / `error_max_budget_usd` means a Rift guardrail stopped the turn; `turn.changes {before,after,files}`
  - `session.init`, `session.state` (transient), `session.settings {model?,activeModel?,effort?,permissionMode}` (transient), `session.error`

### Composer settings & attachments
- `session.open`, `session.start` and `session.resumeLast` return `settings` (same shape as `session.settings`). `model` is the picked alias (`opus`, `sonnet`…; unset = Claude Code's default), `activeModel` the concrete id Claude Code reported. Model and effort picked with `session.configure` become the defaults for new sessions. Effort is one setting across Rift: changing it switches every open session too (each publishes `session.settings`), so pickers always show what Claude runs with. `permissionMode` is `default` (ask before edits), `acceptEdits`, `auto` (Claude Code's classifier approves safe tool calls; anything it won't auto-approve arrives as a normal `permission.request`) or `plan`. Claude can change it itself (approving a plan), which publishes `session.settings`.
- `files` in `session.send` is `[{path, startLine?, endLine?}]`, at most 10, relative to the project. The agent reads them (folders become a listing) and sends them with the prompt. `user.message` then carries `files: ["path" | "path#start-end"]`, and so do transcript `user` items.
- Files from the phone itself go inline as base64. `images` is `[{name?, mediaType, data}]` with `mediaType` `image/png|jpeg|gif|webp`, at most 8, each under 5 MB of base64. `uploads` is `[{name, mediaType, data}]`, at most 5: `application/pdf` becomes a document block, anything else must be UTF-8 text and is inlined (other binaries fail with `BAD_UPLOAD`). `text` may be empty when something is attached. The WebSocket takes 16 MB per message, so the app caps attachments at 11 MB in total. `user.message` and transcript `user` items carry `images` (a count) and `uploads` (names).
- **Previews:** `user.message` and transcript `user` items also carry `attachments: [{ref,kind: image|pdf|text,name,mediaType,size}]`. This covers images pasted in the terminal or VS Code too. `ref` is a content hash, the same live and in transcripts. `session.attachment {id,ref}` returns the bytes (base64 `data`). The agent caches recent ones and rebuilds from the transcript on a miss.
- **Quota:** `quota.state {status: ok|warning|exhausted, resetsAt?}` (transient). The current state is also returned by `hello` and `quota.get`.
- **Workspace:**
  - `changes.updated {files}`, `devices.changed`
  - `app.state`, `app.log`, `app.reloaded`
  - `stream.state` (`kind: device|browser`; for `browser` also `project`)
  - `service.state` (a `services.list` item), `service.log {name,line,error}`, `browser.state` (`BrowserState`); all transient and scoped by `project`
  - `ui.navigate {tab}` (Claude booted a device from a prompt)

## History graph
`changes.log` returns commits newest first in `--topo-order`, so a parent always comes after its children. Each commit's `graph` says how to draw its row, with columns as lanes left to right: lines come from the row top in the `ins` lanes and end at the dot in lane `col`; lanes in `pass` run straight through the row; lines go from the dot to the row bottom in the `outs` lanes, one per parent in order (a lane that another branch already uses means the line bends into it). A parent outside the returned window keeps its lane to the bottom.

## Git operations
Names and revisions from the phone are validated (no leading `-`, no whitespace; branch and tag names pass `git check-ref-format`) and resolved by git before use. Operations that can stop half-way (`git.merge`, `git.rebase`, `git.cherryPick`, `git.revert`, `git.pull`, `git.stashApply`, `git.continue`) return `{ok,conflicts,message}`: `ok: false` means git stopped on conflicts and `git.state.op` says which operation waits. `git.continue` stages everything, refuses with `UNRESOLVED` while conflict markers remain, and finishes without opening an editor; `git.abort` undoes the operation. Others fail with `GIT_BUSY` while one is in progress. `git.reset` with `hard` first stashes uncommitted changes (untracked included), so nothing is lost (`stashed: true`). `git.reword` recreates the commit and every later one on the checked-out branch with the same trees and authors (index and working tree untouched); it refuses commits not on that branch (`NOT_ON_BRANCH`), a merge after the commit (`HAS_MERGES`), and commits already on a remote unless `force` (`PUSHED`).

## Services
Long-running dev processes (frontend dev server, backend API…), several per project. Sources, in order: `.rift/services.json` (`{"services":[{"name","command":["argv",…],"cwd?","env?","url?"}]}`, which replaces discovery when present; `command` must be an array, never a shell string, and `cwd` must stay in the project), otherwise, at the root and in `frontend/ backend/ web/ client/ server/ api/ app/ site/` (plus `apps/* packages/* services/*` when the root has none): the folder's web framework (`source: framework`; Laravel, Symfony, plain PHP, Django, FastAPI, Flask, Streamlit, Rails, Jekyll, Rack, Phoenix, Go HTTP servers, ASP.NET Core, Spring Boot, Deno tasks, Hugo, and a static `index.html` at the root; Python runs from the project's `.venv`/`venv`, uv, Poetry or Pipenv) and the `dev`/`start`/`serve` script from `package.json`, plus `.vscode/launch.json` `node` configurations. A package script next to a framework that owns its assets (Laravel's Vite) is named `assets` (`<folder>-assets` in a subfolder) with `rank: 0`. `rank` (2 pages, 1 unknown, 0 API/assets; guessed from the name when absent) decides which running service the preview opens. The package manager comes from `packageManager` or the lockfile. Each service runs in its own process group (Stop ends its children too). The first local URL a service prints (`http://localhost:5173/`, `0.0.0.0` becomes `localhost`; a bare port such as `Tomcat started on port 8080` or `Listening on :8080` becomes `http://localhost:8080`) becomes its `url` and moves it to `running`.

## Web preview
Rift runs its own headless Chrome (profile in `~/.rift/chrome-profile`), driven over `--remote-debugging-pipe`, so no debugging port is opened. Each project has one page; pages survive switching projects. `browser.open` creates or reuses the page and streams it through the same WebRTC peer as devices (one stream at a time). Without `url`, a blank page goes to the project's running dev server, and it also follows automatically when a service first reports its URL.

- `BrowserState`: `{project,url,title,canGoBack,loading,viewport}`.
- `viewport`: a preset `phone` (390×844 @3, mobile) · `tablet` (820×1180 @2, mobile) · `laptop` (1280×800) · `desktop` (1440×900), or `{width,height,dpr?,mobile?}` clamped to 240–2560. `mobile` defaults to `width < 768`. Touch emulation is always on, so drags scroll.
- URLs are limited to `http(s)://localhost`, `127.0.0.1`, `[::1]` and `*.localhost` (`URL_NOT_ALLOWED`) unless `browserAnyUrl` is set in `~/.rift/config.json`. The phone may send `localhost:3000`, `:3000` or `/path`.
- Input uses the same `InputEvent`s: touch → touch events, text → inserted text, keys → key events; buttons `back` (history back), `home` (the dev server URL) and `rotate` (swap width and height). Other buttons are ignored.

## Video (WebRTC)
1. Call `stream.connect`. The agent creates a peer and sends an **offer** via `webrtc.signal`. It contains a send-only H.264 video track (PT 96, packetization-mode 1) and a data channel named `input`.
2. The phone answers with `stream.answer` and trickles candidates with `stream.ice`.
3. No STUN/TURN servers are used. The agent binds ICE to its Tailscale IP, so media never leaves the tailnet.

Data channel messages:
- **Phone → Mac:** `InputEvent` JSON
  - `{type:'touch', action:'down'|'move'|'up'|'cancel', x, y, pointer?}`, with x and y normalized 0–1 within the video frame
  - `{type:'text', text}`
  - `{type:'key', key:'enter'|'backspace'|'tab'|'escape'}`
  - `{type:'button', button:'home'|'back'|'lock'|'volumeUp'|'volumeDown'|'rotate'|'appSwitch'}`
- **Mac → phone:** `{type:'size', width, height}`

The phone's RTCP PLI/FIR requests are turned into keyframe requests: scrcpy gets `RESET_VIDEO`, and idb already sends a keyframe every second.
