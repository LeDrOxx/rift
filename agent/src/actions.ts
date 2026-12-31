import type { ChildProcess } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import { RIFT_DIR } from './config.js';
import { ControlWatch } from './controlState.js';
import { ALWAYS_CONFIRM, availableControls, CONTROLS, controlCommand, MUTED, normalizeControlArg, resolveControl, STEPPED, UNMUTED, VOLUME_STEP, type ControlCommand, type ControlId } from './controls.js';
import { kvGet, kvSet } from './db.js';
import type { EventBus } from './events.js';
import type { Notifier } from './notify.js';
import { homeDir } from './paths.js';
import { IS_MAC, IS_WIN, killGroup, readLines, spawnTool, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';
import { fileCommand, normalizeScriptPath, readScriptFile, type ScriptFile } from './scriptFile.js';
import { stripAnsi } from './services.js';
import { defaultShell, shellEnv } from './terminal.js';
import { canOpenWindow, clearWindowRuns, WindowRun, type WindowJob } from './windowRun.js';

/** A saved one-tap job: a computer control, the user's own script, or an Apple Shortcut. */
export interface ActionDef {
  id: string;
  name: string;
  /** Icon name from the shared set (app/assets/icons). */
  icon: string;
  kind: 'control' | 'script' | 'shortcut';
  control?: ControlId;
  /** What the control acts on: a volume, an app or a web address. */
  arg?: string;
  script?: string;
  /** The user's own script file, run instead of `script` as it is at that moment. */
  file?: string;
  /** Apple Shortcut name. */
  shortcut?: string;
  /** Script working folder; when absent, the home folder, or the folder `file` is in. */
  cwd?: string;
  /** Ends a script that runs longer. None unless the user sets one: long jobs are fine, and there's Stop. */
  timeoutSec?: number;
  /** Run the script in a terminal window on the computer's screen, where someone can watch and type. Always set for scripts: they do unless it is false. */
  window?: boolean;
  /** Ask before every run. Enforced here, not only in the apps. */
  confirm: boolean;
  pinned: boolean;
  /** Shown in the phone's home screen widget. */
  widget: boolean;
  /** Written by Claude and not reviewed yet: can't run. */
  draft?: boolean;
}

export interface ActionRun {
  state: 'running' | 'done' | 'failed' | 'stopped';
  startedAt: number;
  endedAt?: number;
  exitCode?: number | null;
  error?: string;
  /** Something the script needs and may go on without: a macOS permission, or someone to type. What to do about it. */
  warning?: string;
  /** What a control left behind, in a word or two ("Muted"), for the widget. */
  result?: string;
  /** It runs in a terminal window. */
  window?: boolean;
  /** While it runs: `actions.input` can type into it. */
  input?: boolean;
  /** It waits for someone to type. */
  waiting?: boolean;
}

export type ActionInfo = ActionDef & { run?: ActionRun };

const MAX_ACTIONS = 100;
const MAX_SCRIPT = 64 * 1024;
const LOG_LINES = 500;
/** Controls are over in a moment; one that hangs mustn't block its tile. */
const CONTROL_TIMEOUT_SEC = 60;
const MAX_INPUT = 4096;
/** Output goes to clients at most this often, so a chatty script can't flood the phone. */
const FLUSH_MS = 100;
const KILL_GRACE_MS = 3000;
/** Runs at least this long notify when they finish. */
const NOTIFY_AFTER_MS = 10_000;
const ID = /^[A-Za-z0-9_-]{1,64}$/;

/** Fixed PowerShell wrapper: UTF-8 output, then the script by path (from the environment, never spliced in). */
const PS_WRAPPER =
  'try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch {}; $global:LASTEXITCODE = 0; & $env:RIFT_SCRIPT; exit $LASTEXITCODE';

/** The argv that runs a script file: the login shell's family, never a command string from the user. */
export function scriptCommand(platform: NodeJS.Platform, file: string, winShell = 'powershell.exe'): ControlCommand {
  if (platform === 'win32') return { file: winShell, args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', PS_WRAPPER] };
  return { file: platform === 'darwin' ? '/bin/zsh' : '/bin/bash', args: ['-l', file] };
}

export const scriptShell = (platform: NodeJS.Platform = process.platform) => (platform === 'win32' ? 'powershell' : platform === 'darwin' ? 'zsh' : 'bash');

const limitText = (sec: number) => (sec < 60 ? `${sec} seconds` : sec < 120 ? '1 minute' : `${Math.round(sec / 60)} minutes`);

/** The last line of output, without the wrapping osascript puts around a message. */
const errorLine = (lines: string[]) => lines.findLast((l) => l.trim())?.replace(/^\d+:\d+: execution error: (.*) \(-?\d+\)$/, '$1').slice(0, 200);

/**
 * What to allow when a line of output says macOS blocked it. Permissions belong to the app that runs
 * the script: Rift Agent here, but Terminal in a window, so a script can work there and not here.
 * System Events keeps refusing everyone once it has refused one app, until it is started again: a run in
 * the background can make the same script fail in Terminal, which is allowed.
 * Goes by the error codes where there are any: the text around them is in the user's language.
 */
export function permissionWarning(line: string, app = 'Rift Agent'): string | undefined {
  const allow = (what: string, pane: string, also = '') => `macOS blocked this script from ${what}. Turn on ${app} in System Settings > Privacy & Security > ${pane}, then run it again.${also}`;
  if (/\((?:1002|-25211)\)\s*$|not allowed assistive access/.test(line)) return allow('controlling the keyboard, mouse or other apps', 'Accessibility', ` If ${app} is already on, quit System Events in Activity Monitor first.`);
  if (/\(-1743\)\s*$/.test(line)) return allow('controlling another app', 'Automation');
  return undefined;
}

/**
 * Whether what a script printed last is a question, for when macOS can't tell whether it waits (sudo,
 * menus, programs that wait for several things at once). It left the cursor on
 * the line (but not after "Building..." or "40%"), hides what is typed, or the line reads like one.
 */
export function asksSomething(partial: string, hidden: boolean, lastLine = ''): boolean {
  if (hidden) return true;
  const open = partial.trim();
  if (open) return !/(?:\.|…|%)$/.test(open);
  return /(?:\?|[[(]y(?:es)?\/n(?:o)?[\])])\s*:?\s*$/i.test(lastLine);
}

/** What to do when a line of output says a script in the background wanted someone to type. */
export function inputWarning(line: string): string | undefined {
  const asks = /EOF when reading a line|a terminal is required|no tty present|(?:not a|isn't a) (?:tty|terminal)|inappropriate ioctl for device|\/dev\/tty: /i;
  return asks.test(line) ? 'This script seems to need someone to type. Edit it, set “Where it runs” to the terminal window, then run it again.' : undefined;
}

const str = (v: unknown) => (typeof v === 'string' ? v : '');

/** Validates and completes an action; unknown fields are dropped. */
export function normalizeAction(p: any, resolveCwd: (cwd: string) => string): ActionDef {
  const bad = (m: string) => new RpcError('BAD_ACTION', m);
  const name = str(p.name).replace(/\s+/g, ' ').trim();
  if (!name || name.length > 60) throw bad('Give the action a name (up to 60 characters)');
  const icon = /^[a-z0-9-]{1,40}$/.test(str(p.icon)) ? p.icon : 'bolt';
  const base = { id: ID.test(str(p.id)) ? p.id : randomUUID(), name, icon, confirm: p.confirm === true, pinned: p.pinned === true, widget: p.widget === true, ...(p.draft === true ? { draft: true } : {}) };
  switch (p.kind) {
    case 'control': {
      if (!CONTROLS.includes(p.control)) throw bad('Unknown control');
      const control = p.control as ControlId;
      const arg = normalizeControlArg(control, p.arg);
      return { ...base, kind: 'control', control, ...(arg ? { arg } : {}), confirm: base.confirm || ALWAYS_CONFIRM.has(control) };
    }
    case 'script': {
      const opts = {
        ...(str(p.cwd).trim() ? { cwd: resolveCwd(p.cwd.trim()) } : {}),
        ...(Number.isInteger(p.timeoutSec) && p.timeoutSec > 0 ? { timeoutSec: Math.min(86_400, Math.max(5, p.timeoutSec)) } : {}),
        // In the background nobody can answer what a script asks, so that has to be chosen.
        window: p.window !== false,
      };
      if (str(p.file)) return { ...base, kind: 'script', file: normalizeScriptPath(p.file), ...opts };
      const script = str(p.script).replace(/\r\n/g, '\n');
      if (!script.trim()) throw bad('Write the script first');
      if (script.length > MAX_SCRIPT) throw bad('The script is too long (64 KB at most)');
      return { ...base, kind: 'script', script, ...opts };
    }
    case 'shortcut': {
      const shortcut = str(p.shortcut).trim();
      if (!shortcut || shortcut.length > 200) throw bad('Pick a shortcut');
      return { ...base, kind: 'shortcut', shortcut };
    }
    default:
      throw bad('Unknown kind of action');
  }
}

/** What a new install starts with (only what this system can do). */
function starters(): ActionDef[] {
  const make = (id: string, name: string, icon: string, control: ControlId, pinned: boolean): ActionDef => ({
    id, name, icon, kind: 'control', control, confirm: ALWAYS_CONFIRM.has(control), pinned, widget: pinned,
  });
  return [
    make('lock', 'Lock', 'lock', 'lock', true),
    make('display-off', 'Display off', 'monitor', 'displayOff', true),
    make('mute', 'Mute', 'volume-off', 'mute', true),
    make('volume-down', 'Volume down', 'volume-minus', 'volumeDown', false),
    make('volume-up', 'Volume up', 'volume-plus', 'volumeUp', false),
    make('sleep', 'Sleep', 'power', 'sleep', false),
  ].filter((a) => controlCommand(process.platform, a.control!, '', { helper: 'x', script: 'x', systemRoot: 'x' }));
}

interface Live {
  run: ActionRun;
  lines: string[];
  pending: string[];
  /** The line a script in a window hasn't finished (often a question), and whether the answer is hidden. */
  partial?: string;
  hidden?: boolean;
  flush?: NodeJS.Timeout;
  proc?: ChildProcess;
  /** The terminal window it runs in, instead of `proc`. */
  window?: WindowRun;
  /** `mute`: the state asked for; switches when absent. */
  on?: boolean;
  /** `volumeUp`, `volumeDown`: taps not carried out yet. */
  steps?: number;
  /** Why Rift ended it: the user, or the time limit. */
  stopReason?: 'user' | 'timeout';
  ended: Promise<ActionRun>;
}

export interface ActionsOptions {
  db: DatabaseSync;
  bus: EventBus;
  notifier: Notifier;
  resolveCwd: (cwd: string) => string;
  dir?: string;
  /** Whether a client is looking at the actions, so the controls' state is worth following. */
  watched?: () => boolean;
  /** Opens a terminal window (tests replace it). */
  openWindow?: WindowJob['open'];
}

/**
 * Saved actions (`~/.rift/actions.json`) and their runs. Runs belong to the computer: they go on
 * when the phone disconnects, one at a time per action. Changes and output are published as
 * `actions.changed`, `action.state` and `action.log`; the controls' own state as `controls.state`.
 */
export class Actions {
  private items: ActionDef[];
  private live = new Map<string, Live>();
  private last: Record<string, ActionRun>;
  /** Mute, volume, lock and display, as they are now. */
  readonly controlState: ControlWatch;
  private readonly file: string;
  private readonly scripts: string;

  constructor(private o: ActionsOptions) {
    const dir = o.dir ?? RIFT_DIR;
    this.file = join(dir, 'actions.json');
    this.scripts = join(dir, 'actions');
    this.items = this.load();
    clearWindowRuns(this.scripts);
    this.controlState = new ControlWatch({ wanted: o.watched ?? (() => false), onChange: (s) => o.bus.publish('controls.state', s) });
    this.last = kvGet<Record<string, ActionRun>>(o.db, 'actions.last') ?? {};
  }

  private load(): ActionDef[] {
    if (!existsSync(this.file)) return starters();
    let json: any;
    try {
      json = JSON.parse(readFileSync(this.file, 'utf8'));
    } catch (e) {
      // Keep the user's scripts: the next save would otherwise replace the damaged file.
      const kept = `${this.file}.damaged-${Date.now()}`;
      renameSync(this.file, kept);
      console.error(`[actions] can't read actions.json (${(e as Error).message}); kept as ${kept}`);
      return starters();
    }
    const out: ActionDef[] = [];
    for (const a of Array.isArray(json?.actions) ? json.actions : []) {
      try {
        // A folder that went away is reported when the action runs, not by losing the action.
        const n = normalizeAction(a, (cwd) => cwd);
        if (!out.some((x) => x.id === n.id)) out.push(n);
      } catch (e) {
        console.error(`[actions] skipped an invalid action: ${(e as Error).message}`);
      }
    }
    return out;
  }

  private store(): void {
    mkdirSync(join(this.file, '..'), { recursive: true, mode: 0o700 });
    writeFileSync(`${this.file}.tmp`, JSON.stringify({ actions: this.items }, null, 2) + '\n', { mode: 0o600 });
    renameSync(`${this.file}.tmp`, this.file);
    this.o.bus.publish('actions.changed', {});
  }

  private find(id: unknown): ActionDef {
    const a = this.items.find((x) => x.id === id);
    if (!a) throw new RpcError('NOT_FOUND', 'That action no longer exists');
    return a;
  }

  private info(a: ActionDef): ActionInfo {
    const run = this.live.get(a.id)?.run ?? this.last[a.id];
    return run ? { ...a, run: { ...run } } : { ...a };
  }

  all(): ActionInfo[] {
    return this.items.map((a) => this.info(a));
  }

  get(id: unknown): ActionInfo {
    return this.info(this.find(id));
  }

  /** Everything a client needs to show and edit actions on this computer. */
  async list() {
    const controls = await availableControls();
    return { actions: this.all(), controls, state: await this.controlState.current(), shell: scriptShell(), shortcuts: IS_MAC, window: canOpenWindow() };
  }

  private inWindowNow(a: ActionDef): boolean {
    // Without a terminal Rift can open (Linux), scripts run in the background.
    return a.kind === 'script' && a.window !== false && (canOpenWindow() || !!this.o.openWindow);
  }

  /** Creates an action, or changes the given fields of one. A draft stays one until `draft: false`. */
  save(p: any): ActionInfo {
    const old = this.items.find((x) => x.id === p?.id);
    if (!old && this.items.length >= MAX_ACTIONS) throw new RpcError('TOO_MANY', `At most ${MAX_ACTIONS} actions; delete one first`);
    const next = normalizeAction({ ...old, ...p, id: old?.id }, this.o.resolveCwd);
    this.items = old ? this.items.map((x) => (x === old ? next : x)) : [...this.items, next];
    this.store();
    return this.info(next);
  }

  /** Claude's way in: a script the user has to review. Only ever touches drafts, never an approved action. */
  saveDraft(p: { id?: string; name: string; script: string; icon?: string; cwd?: string; timeoutSec?: number; window?: boolean; confirm?: boolean }): ActionInfo {
    const old = this.items.find((x) => x.id === p.id);
    if (p.id && !old?.draft) throw new RpcError('NOT_A_DRAFT', 'Only drafts can be changed. Leave out the id to propose a new action.');
    const fields = Object.fromEntries(Object.entries(p).filter(([, v]) => v !== undefined));
    return this.save({ ...fields, kind: 'script', file: '', draft: true, pinned: false, widget: false });
  }

  /** What an action's script file says right now. */
  async source(id: unknown): Promise<ScriptFile> {
    const a = this.find(id);
    if (!a.file) throw new RpcError('NOT_FOUND', "This action doesn't use a script file");
    return readScriptFile(a.file);
  }

  async delete(id: unknown): Promise<void> {
    const a = this.find(id);
    await this.stop(a.id);
    this.items = this.items.filter((x) => x.id !== a.id);
    this.live.delete(a.id);
    delete this.last[a.id];
    kvSet(this.o.db, 'actions.last', this.last);
    rmSync(this.scriptFile(a.id), { force: true });
    this.store();
  }

  /**
   * Puts the listed actions first, in that order; any others keep theirs. With `pinned`, those are
   * the listed ones on Home and the rest of the list isn't.
   */
  reorder(ids: unknown, pinned?: unknown): void {
    const order = Array.isArray(ids) ? ids : [];
    const at = (a: ActionDef) => (order.includes(a.id) ? order.indexOf(a.id) : order.length);
    if (Array.isArray(pinned)) this.items = this.items.map((a) => (order.includes(a.id) && !a.draft ? { ...a, pinned: pinned.includes(a.id) } : a));
    this.items = [...this.items].sort((a, b) => at(a) - at(b));
    this.store();
  }

  private scriptFile = (id: string) => join(this.scripts, `${id}.${IS_WIN ? 'ps1' : 'sh'}`);

  private async command(a: ActionDef, on?: boolean, steps?: number): Promise<ControlCommand & { cwd: string; env: NodeJS.ProcessEnv }> {
    // Minus Anthropic credentials, like the phone's Terminal, plus the usual developer folders on PATH.
    const env: NodeJS.ProcessEnv = { ...shellEnv(toolEnv()), TERM: 'dumb', NO_COLOR: '1' };
    if (a.kind === 'control') {
      const arg = a.control === 'mute' && on !== undefined ? (on ? 'on' : 'off') : steps ? String(steps * VOLUME_STEP) : (a.arg ?? '');
      return { ...(await resolveControl(a.control!, arg)), cwd: homeDir(), env };
    }
    if (a.kind === 'shortcut') {
      if (!IS_MAC) throw new RpcError('UNSUPPORTED', 'Apple Shortcuts only run on a Mac');
      return { file: '/usr/bin/shortcuts', args: ['run', '--', a.shortcut!], cwd: homeDir(), env };
    }
    const cwd = a.cwd ? this.o.resolveCwd(a.cwd) : a.file ? dirname(a.file) : homeDir();
    if ((a.cwd || !a.file) && !existsSync(cwd)) throw new RpcError('BAD_PATH', "The script's folder no longer exists");
    if (a.file) {
      const { content } = await readScriptFile(a.file);
      const own = fileCommand(process.platform, a.file, content);
      if (own) return { ...own, cwd, env };
      return { ...scriptCommand(process.platform, a.file, defaultShell().file), cwd, env: { ...env, RIFT_SCRIPT: a.file } };
    }
    mkdirSync(this.scripts, { recursive: true, mode: 0o700 });
    const file = this.scriptFile(a.id);
    // Windows PowerShell 5.1 reads scripts as ANSI unless they start with a byte order mark.
    writeFileSync(file, IS_WIN ? `\ufeff${a.script!.replace(/\n/g, '\r\n')}` : a.script!, { mode: 0o700 });
    return { ...scriptCommand(process.platform, file, IS_WIN ? defaultShell().file : undefined), cwd, env: { ...env, RIFT_SCRIPT: file } };
  }

  /**
   * Starts an action. While it runs, starting it again just returns the current run (and adds a step
   * to it for the volume). `on` is the
   * state `mute` should end up in, so a tap based on an old picture can't do the opposite.
   */
  run(id: unknown, o: { confirmed?: boolean; viaWidget?: boolean; on?: boolean } = {}): ActionInfo {
    const a = this.find(id);
    if (a.draft) throw new RpcError('DRAFT', 'Review and save this action before running it');
    if (o.viaWidget && !a.widget) throw new RpcError('NOT_ALLOWED', "This action isn't in the widget");
    if (a.confirm && (o.viaWidget || !o.confirmed)) throw new RpcError('CONFIRM_REQUIRED', 'This action asks before it runs');
    const stepped = a.kind === 'control' && STEPPED.has(a.control!);
    const current = this.live.get(a.id);
    if (current?.run.state === 'running') {
      if (stepped) current.steps = Math.min(100 / VOLUME_STEP, (current.steps ?? 0) + 1);
      return this.info(a);
    }
    const live: Live = { run: { state: 'running', startedAt: Date.now(), ...(this.inWindowNow(a) ? { window: true } : {}) }, lines: [], pending: [], on: o.on, ...(stepped ? { steps: 1 } : {}), ended: undefined as never };
    live.ended = this.execute(a, live);
    this.live.set(a.id, live);
    this.emitState(a.id, live.run);
    return this.info(a);
  }

  private async execute(a: ActionDef, live: Live): Promise<ActionRun> {
    let timer: NodeJS.Timeout | undefined;
    try {
      let cmd: Awaited<ReturnType<Actions['command']>>;
      let code: number | null;
      do {
        const steps = live.steps;
        if (steps) live.steps = 0;
        cmd = await this.command(a, live.on, steps);
        // Stopped while the command was being prepared.
        if (live.stopReason) return this.finish(a, live, null);
        if (live.run.window) {
          if (a.timeoutSec) timer = setTimeout(() => void this.end(live, 'timeout'), a.timeoutSec * 1000);
          return this.finish(a, live, await this.inWindow(a, live, cmd));
        }
        code = await new Promise<number | null>((resolve, reject) => {
          const proc = spawnTool(cmd.file, cmd.args, { cwd: cmd.cwd, env: cmd.env, detached: !IS_WIN, stdio: ['ignore', 'pipe', 'pipe'] });
          live.proc = proc;
          readLines(proc.stdout!, (l) => this.log(a.id, live, l));
          readLines(proc.stderr!, (l) => this.log(a.id, live, l));
          proc.on('error', reject);
          // `exit`, not `close`: something the script left running in the background may keep the pipes
          // open. Give the last output a moment to arrive.
          proc.on('exit', (c) => {
            const end = setTimeout(() => resolve(c), 500);
            proc.once('close', () => {
              clearTimeout(end);
              resolve(c);
            });
          });
          // `sleep` may only return once the computer wakes up again.
          const limit = a.kind === 'control' ? (a.control === 'sleep' ? undefined : CONTROL_TIMEOUT_SEC) : a.timeoutSec;
          clearTimeout(timer);
          if (limit) timer = setTimeout(() => void this.end(live, 'timeout'), limit * 1000);
        });
        // Taps that came in meanwhile, all in one go.
      } while (code === 0 && live.steps && !live.stopReason);
      return this.finish(a, live, cmd.ignoreExit && code !== null ? 0 : code);
    } catch (e) {
      return this.finish(a, live, null, (e as Error).message);
    } finally {
      clearTimeout(timer);
    }
  }

  /** Runs a script in a terminal window. On Windows its output is only there. */
  private async inWindow(a: ActionDef, live: Live, cmd: Awaited<ReturnType<Actions['command']>>): Promise<number | null> {
    // Someone is looking: keep the terminal's own colours.
    const { NO_COLOR: _, TERM: _term, RIFT_SCRIPT, ...env } = cmd.env;
    // The window's own PowerShell starts a .ps1; the hidden one's wrapper isn't needed.
    const argv = IS_WIN && RIFT_SCRIPT ? [RIFT_SCRIPT] : [cmd.file, ...cmd.args];
    live.window = new WindowRun({ root: this.scripts, title: a.name, cwd: cmd.cwd, argv, env, open: this.o.openWindow, 
      onLine: (l) => this.log(a.id, live, l),
      onPrompt: (partial, hidden) => {
        if (partial === (live.partial ?? '') && hidden === (live.hidden ?? false)) return;
        // Hiding what is typed is asking for it.
        if (hidden && !live.hidden) this.setWaiting(a.id, live, true);
        live.partial = partial.slice(0, 2000);
        live.hidden = hidden;
        live.flush ??= setTimeout(() => this.flush(a.id, live, true), FLUSH_MS);
      },
      onWaiting: (w) => this.setWaiting(a.id, live, w ?? asksSomething(live.partial ?? '', live.hidden ?? false, live.lines.at(-1))),
      onReady: () => {
        live.run.input = true;
        this.emitState(a.id, live.run);
      },
    });
    const code = await live.window.ended;
    // Ctrl-C in the window, or the window closed: someone at the computer stopped it.
    if (code === null || code === 130) live.stopReason ??= 'user';
    return code;
  }

  private finish(a: ActionDef, live: Live, code: number | null, error?: string): ActionRun {
    const r = live.run;
    r.endedAt = Date.now();
    delete r.input;
    delete r.waiting;
    live.partial = undefined;
    live.hidden = undefined;
    r.exitCode = code;
    r.state = live.stopReason === 'user' ? 'stopped' : code === 0 && !live.stopReason ? 'done' : 'failed';
    if (live.stopReason === 'timeout') r.error = `Stopped after ${limitText(a.timeoutSec ?? CONTROL_TIMEOUT_SEC)} (its time limit)`;
    else if (error) r.error = error;
    else if (r.state === 'failed') r.error = errorLine(live.lines) ?? `Exited with code ${code}`;
    if (r.state === 'done' && a.kind === 'control') this.controlDone(a.control!, live);
    this.flush(a.id, live);
    // Deleted while it ran: nothing to remember or announce.
    if (!this.items.some((x) => x.id === a.id)) return r;
    this.last[a.id] = { ...r };
    kvSet(this.o.db, 'actions.last', this.last);
    this.emitState(a.id, r);
    if (r.state !== 'stopped' && (r.state === 'failed' || r.endedAt - r.startedAt >= NOTIFY_AFTER_MS)) {
      // Generic text only: names and output are the user's and this passes through the ntfy server.
      void this.o.notifier.send({ title: r.state === 'failed' ? 'An action failed' : 'An action finished', body: 'Open Rift to see the result', click: `rift://action/${a.id}`, tags: [r.state === 'failed' ? 'x' : 'white_check_mark'] });
    }
    return r;
  }

  private controlDone(control: ControlId, live: Live): void {
    if (control === 'lock') live.run.result = 'Locked';
    const said = live.lines.findLast((l) => l.trim())?.trim();
    if (STEPPED.has(control) && /^\d{1,3}$/.test(said ?? '')) {
      live.run.result = `${said}%`;
      this.controlState.learned({ volume: Number(said), ...(control === 'volumeUp' ? { muted: false } : {}) });
    }
    if (control !== 'mute') return;
    if (said !== MUTED && said !== UNMUTED) return;
    live.run.result = said;
    this.controlState.learned({ muted: said === MUTED });
  }

  /** Waits up to `ms` for the current run to end and returns the state it is in then. */
  async settled(id: string, ms: number): Promise<ActionRun | undefined> {
    const live = this.live.get(id);
    if (!live) return this.last[id];
    let t: NodeJS.Timeout | undefined;
    await Promise.race([live.ended, new Promise((r) => (t = setTimeout(r, ms)))]);
    clearTimeout(t);
    return { ...live.run };
  }

  private async end(live: Live, reason: 'user' | 'timeout', close = false): Promise<void> {
    if (live.run.state !== 'running') return;
    live.stopReason ??= reason;
    if (live.window) {
      live.window.stop(close);
      await live.ended;
      return;
    }
    const pid = live.proc?.pid;
    if (!pid) return;
    killGroup(pid, 'SIGTERM');
    const force = setTimeout(() => killGroup(pid, 'SIGKILL'), KILL_GRACE_MS);
    await live.ended;
    clearTimeout(force);
    // Children that ignored SIGTERM but outlived the script (the group keeps its id while they live).
    if (!IS_WIN) killGroup(pid, 'SIGKILL');
  }

  /** `close`: also the terminal window it runs in, if it has one. */
  async stop(id: unknown, close = false): Promise<ActionInfo> {
    const a = this.find(id);
    const live = this.live.get(a.id);
    if (live) {
      await this.end(live, 'user', close);
      await live.ended;
    }
    return this.info(a);
  }

  private setWaiting(id: string, live: Live, waiting: boolean): void {
    if (live.run.state !== 'running' || !!live.run.waiting === waiting) return;
    if (waiting) live.run.waiting = true;
    else delete live.run.waiting;
    this.emitState(id, live.run);
  }

  /** Types into a script that runs in a terminal window: `\r` is Enter, `\x03` Ctrl-C. Never logged here. */
  input(id: unknown, text: unknown): void {
    const a = this.find(id);
    if (typeof text !== 'string' || !text || text.length > MAX_INPUT) throw new RpcError('BAD_INPUT', `Type up to ${MAX_INPUT} characters`);
    const live = this.live.get(a.id);
    if (live?.run.state !== 'running' || !live.window?.type(text)) throw new RpcError('NO_INPUT', "This action can't take an answer right now");
  }

  /** Output of the current or last run since the agent started. */
  output(id: unknown): { lines: string[]; partial?: string; hidden?: boolean; run?: ActionRun } {
    const a = this.find(id);
    const live = this.live.get(a.id);
    // Sent before this reply, so a client that starts from it never sees a line twice.
    if (live) this.flush(a.id, live);
    return { lines: [...(live?.lines ?? [])], ...(live?.partial ? { partial: live.partial } : {}), ...(live?.hidden ? { hidden: true } : {}), run: this.info(a).run };
  }

  stopAll(): void {
    this.controlState.stop();
    for (const l of this.live.values()) {
      if (l.run.state !== 'running') continue;
      if (l.window) {
        l.window.leave();
        continue;
      }
      l.stopReason ??= 'user';
      if (l.proc?.pid) killGroup(l.proc.pid, 'SIGTERM');
    }
  }

  private log(id: string, live: Live, raw: string): void {
    const line = stripAnsi(raw).trimEnd().slice(0, 2000);
    live.lines.push(line);
    const warning = live.run.warning
      ? undefined
      : ((IS_MAC ? permissionWarning(line, live.run.window ? 'Terminal' : undefined) : undefined) ?? (!live.run.window && canOpenWindow() ? inputWarning(line) : undefined));
    if (warning) {
      live.run.warning = warning;
      // Now, not at the end: a script that ignores the error may run for hours.
      if (live.run.state === 'running') this.emitState(id, live.run);
    }
    if (live.lines.length > LOG_LINES) live.lines.splice(0, live.lines.length - LOG_LINES);
    live.pending.push(line);
    if (live.pending.length > LOG_LINES) live.pending.splice(0, live.pending.length - LOG_LINES);
    live.flush ??= setTimeout(() => this.flush(id, live), FLUSH_MS);
  }

  private flush(id: string, live: Live, prompt = false): void {
    clearTimeout(live.flush);
    live.flush = undefined;
    if (!live.pending.length && !prompt) return;
    this.o.bus.publish('action.log', { id, lines: live.pending, ...(live.run.window ? { partial: live.partial ?? '', hidden: live.hidden ?? false } : {}) });
    live.pending = [];
  }

  private emitState(id: string, run: ActionRun): void {
    this.o.bus.publish('action.state', { id, run: { ...run } });
  }
}
