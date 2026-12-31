import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, type Server, type Socket } from 'node:net';
import { join } from 'node:path';
import { nativeFile } from './nativeHelper.js';
import { IS_WIN, killGroup, run } from './proc.js';
import { RpcError } from './rpcError.js';
import { stripAnsi } from './services.js';
import { defaultShell, loadPty } from './terminal.js';

/**
 * Scripts that run in a terminal window on the computer's own screen. The window belongs to the
 * terminal app, not to Rift, so each run has a folder through which the two talk: `args` (what to
 * run), `pid` (written once the window is there) and `exit` (written once the script is over; the
 * window then stays open at a prompt). On a Mac also `job` (the script's process group), `code` (its
 * exit code, before `exit`), `close` (from Rift: no prompt, close the window) and `io`, a socket for
 * what it prints and what Rift types. What to run is read from `args`, never put in a command.
 */

const POLL_MS = 300;
/** The first window can take a while: the terminal app may have to start. */
const START_MS = 60_000;
const KILL_GRACE_MS = 3000;
const PREFIX = 'window-';
/** Whether this system has a terminal Rift knows how to open. */
export const canOpenWindow = (platform: NodeJS.Platform = process.platform) => platform === 'darwin' || platform === 'win32';

/**
 * Closing the window takes two steps, as Terminal ignores `close` while something runs in it: get its
 * id while the shell is there (finished windows keep their tty, which macOS gives out again), then
 * close it once the shell has ended. Not if it has other tabs. Both run from inside the window, so
 * it's Terminal talking to itself: macOS asks for no permission.
 */
const FIND = `on run argv
  tell application "Terminal"
    repeat with w in windows
      try
        if (count of tabs of w) is 1 and tty of tab 1 of w is item 1 of argv and (count of processes of tab 1 of w) > 0 then return id of w
      end try
    end repeat
  end tell
end run
`;
const CLOSE = `on run argv
  tell application "Terminal"
    set w to window id ((item 1 of argv) as integer)
    repeat 100 times
      if (count of processes of tab 1 of w) is 0 then
        if (count of tabs of w) is 1 then close w saving no
        return
      end if
      delay 0.1
    end repeat
  end tell
end run
`;

/**
 * The script runs under native/window-host.mjs, which gives it a terminal of its own that both the
 * window and Rift can see and type in. Only the script's part: the prompt that follows is the user's.
 * Should that not start, the script runs without it.
 */
const MAC = `#!/bin/zsh -f
dir="\${0:A:h}"
job=()
while IFS= read -r -d '' a; do job+=("$a"); done < "$dir/args" || exit 1
print -r -- $$ > "$dir/pid" || exit 1
trap : INT TERM
clear
printf '\\e]0;%s\\a' "$job[2]"
code=1
cd -- "$job[1]" && {
  run=(/bin/zsh -fi "$dir/job.zsh" "$dir" "\${(@)job[5,-1]}")
  "$job[3]" --disable-warning=ExperimentalWarning "$job[4]" "$dir/io" "\${(@)run}" 2>/dev/null
  code=$?
  [[ -e "$dir/job" ]] || { "\${(@)run}"; code=$?; }
  [[ -s "$dir/code" ]] && code=$(<"$dir/code")
}
[[ -e "$dir/close" ]] && close=1
{ print -r -- $code > "$dir/exit" } 2>/dev/null
if [[ -n "$close" ]]; then
  if [[ "$TERM_PROGRAM" == Apple_Terminal ]]; then
    tty=$(tty)
    window=$(/usr/bin/osascript - "$tty" 2>/dev/null <<'END'
${FIND}END
    )
    [[ -n "$window" ]] && /usr/bin/osascript - "$window" >/dev/null 2>&1 <<'END' &!
${CLOSE}END
  fi
  exit 0
fi
exec "\${SHELL:-/bin/zsh}" -l
`;

/**
 * Inside the script's terminal. An interactive shell (-i), so the script gets a process group of its own,
 * in the foreground: Stop and Ctrl-C reach all of it and nothing else, and what it leaves running in
 * the background isn't hung up on when that terminal ends. The shell inside that group outlives the
 * signal and passes on the code, or this one would announce it ("terminated") in the window.
 * Ctrl-Z is off: nothing here could bring the script back.
 */
const MAC_JOB = `stty susp undef 2>/dev/null
trap : INT TERM
dir=$1
shift
/bin/zsh -fc 'trap : INT TERM; print -r -- $$ > "$0/job"; "$@"; exit $?' "$dir" "$@"
print -r -- $? > "$dir/code"
`;

/** ASCII only: Windows PowerShell 5.1 reads it as ANSI. Ctrl-C skips to `finally`, with 130. */
const WIN = `$riftDir = $PSScriptRoot
$rift = [IO.File]::ReadAllText("$riftDir\\args").TrimEnd([char]0).Split([char]0)
[IO.File]::WriteAllText("$riftDir\\pid", "$PID\`n")
$Host.UI.RawUI.WindowTitle = $rift[1]
$riftArgs = @($rift | Select-Object -Skip 3)
$riftCode = 130
try {
  Set-Location -LiteralPath $rift[0] -ErrorAction Stop
  $global:LASTEXITCODE = 0
  & $rift[2] @riftArgs
  $riftCode = $LASTEXITCODE
} catch {
  $riftCode = 1
  $_ | Out-String | Write-Host -ForegroundColor Red
} finally {
  try { [IO.File]::WriteAllText("$riftDir\\exit", "$riftCode\`n") } catch {}
}
`;

/** Start-Process gives the shell a window of its own; everything variable comes from the environment. */
const WIN_OPEN = `Start-Process -FilePath $env:RIFT_SHELL -ArgumentList '-NoLogo','-NoExit','-ExecutionPolicy','Bypass','-File',('"' + $env:RIFT_WINDOW + '"')`;

/** The argv that opens a window running `file`. */
export function windowCommand(platform: NodeJS.Platform, file: string, shell = 'powershell.exe'): { file: string; args: string[] } {
  if (platform === 'win32') return { file: shell, args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', WIN_OPEN] };
  return { file: '/usr/bin/open', args: ['-b', 'com.apple.Terminal', file] };
}

async function openTerminal(file: string, env: NodeJS.ProcessEnv): Promise<void> {
  const shell = defaultShell().file;
  const cmd = windowCommand(process.platform, file, shell);
  const r = await run(cmd.file, cmd.args, { env: { ...env, RIFT_SHELL: shell, RIFT_WINDOW: file }, timeout: START_MS });
  if (r.code !== 0) throw new RpcError('NO_WINDOW', r.stderr.trim().split('\n')[0]?.slice(0, 200) || "The terminal window didn't open");
}

export interface WindowJob {
  /** Where run folders go. */
  root: string;
  title: string;
  cwd: string;
  argv: string[];
  env: NodeJS.ProcessEnv;
  /** Opens a window running this file (replaced in tests). */
  open?: (file: string, env: NodeJS.ProcessEnv) => Promise<void>;
  /** What the script prints, as it does (macOS only, like the rest here). */
  onLine?: (line: string) => void;
  /** The line it hasn't finished, often a question, and whether it wants the answer hidden. */
  onPrompt?: (partial: string, hidden: boolean) => void;
  /** Whether it waits for someone to type; null when macOS can't tell. */
  onWaiting?: (waiting: boolean | null) => void;
  /** From now on `type` works. */
  onReady?: () => void;
}

/** Text as it ends up on the screen: without colours, and with what was typed wrong taken back. */
function shown(raw: string): string {
  // Going back to the start of the line writes over it: progress bars, and prompts that redraw.
  let s = raw.split('\r').map(stripAnsi).findLast((x) => x.trim()) ?? '';
  while (/[^\x08]\x08/.test(s)) s = s.replace(/[^\x08]\x08/g, '');
  return s.replace(/\x08/g, '');
}

/** Splits a terminal's output into lines, and knows the one still being written. */
export class ScreenLines {
  private buf = '';
  constructor(private onLine: (line: string) => void) {}
  get partial(): string {
    return shown(this.buf);
  }
  push(text: string): void {
    const parts = (this.buf + text).split('\n');
    this.buf = parts.pop()!;
    for (const p of parts) this.onLine(shown(p));
    if (this.buf.length > 64 * 1024) this.end();
  }
  end(): void {
    const rest = this.partial;
    this.buf = '';
    if (rest.trim()) this.onLine(rest);
  }
}

export class WindowRun {
  /** The script's exit code, or null when the window was closed or the run stopped before it had one. */
  readonly ended: Promise<number | null>;
  private readonly dir: string;
  private stopAt?: number;
  private left = false;
  private readonly server?: Server;
  private socket?: Socket;
  private readonly lines: ScreenLines;
  private hidden = false;

  constructor(job: WindowJob) {
    mkdirSync(job.root, { recursive: true, mode: 0o700 });
    this.dir = mkdtempSync(join(job.root, PREFIX));
    const title = job.title.replace(/[\x00-\x1f\x7f]/g, '');
    writeFileSync(join(this.dir, 'args'), [job.cwd, title, ...(IS_WIN ? [] : [process.execPath, nativeFile('window-host.mjs')]), ...job.argv].map((s) => `${s}\0`).join(''), { mode: 0o600 });
    const file = join(this.dir, IS_WIN ? 'Rift.ps1' : 'Rift.command');
    writeFileSync(file, IS_WIN ? WIN : MAC, { mode: 0o700 });
    this.lines = new ScreenLines((l) => job.onLine?.(l));
    if (!IS_WIN) {
      writeFileSync(join(this.dir, 'job.zsh'), MAC_JOB, { mode: 0o600 });
      this.server = createServer((s) => this.connected(s, job));
    }
    // Removing the folder also keeps a window that comes up too late from running anything.
    this.ended = this.follow(job, file).finally(() => {
      this.server?.close();
      this.socket?.destroy();
      if (!this.left) rmSync(this.dir, { recursive: true, force: true });
    });
  }

  private connected(s: Socket, job: WindowJob): void {
    // One script per run: nobody else has business here.
    if (this.socket) return void s.destroy();
    this.socket = s;
    let buf = '';
    s.setEncoding('utf8');
    s.on('error', () => undefined);
    s.on('data', (d: string) => {
      buf += d;
      for (let nl: number; (nl = buf.indexOf('\n')) >= 0; buf = buf.slice(nl + 1)) {
        let m: any;
        try {
          m = JSON.parse(buf.slice(0, nl));
        } catch {
          continue;
        }
        if (typeof m.out === 'string') this.lines.push(m.out);
        if (typeof m.hidden === 'boolean') this.hidden = m.hidden;
        job.onPrompt?.(this.lines.partial, this.hidden);
        if (typeof m.waiting === 'boolean' || m.waiting === null) job.onWaiting?.(m.waiting);
      }
    });
    job.onReady?.();
  }

  /** Types into the script, as if at its keyboard. False when it can't be reached. */
  type(text: string): boolean {
    if (!this.socket?.writable) return false;
    this.socket.write(`${JSON.stringify({ in: text })}\n`);
    return true;
  }

  /** Waits for the rest of the output. */
  private async finishOutput(): Promise<void> {
    const s = this.socket;
    if (s && !s.closed) await Promise.race([once(s, 'close').catch(() => undefined), new Promise((r) => setTimeout(r, 1000))]);
    this.lines.end();
  }

  private number(name: string): number | undefined {
    try {
      const m = /^(-?\d+)\r?\n/.exec(readFileSync(join(this.dir, name), 'utf8'));
      return m ? Number(m[1]) : undefined;
    } catch {
      return undefined;
    }
  }

  private async follow(job: WindowJob, file: string): Promise<number | null> {
    if (this.server) {
      await loadPty(); // makes its helper program executable
      // A path that is too long, for one, only costs the live output.
      await new Promise<void>((r) => this.server!.once('error', (e) => (console.error(`[actions] no live output: ${e.message}`), r())).listen(join(this.dir, 'io'), r));
    }
    await (job.open ?? openTerminal)(file, job.env);
    const opened = Date.now();
    let signalled = false;
    for (;;) {
      const pid = this.number('pid');
      const alive = pid !== undefined && isAlive(pid);
      // Read after `alive`: a script that just ended leaves its code first. From then on the
      // process is the user's own prompt, which Stop mustn't touch.
      const code = this.number('exit');
      if (code !== undefined) {
        await this.finishOutput();
        return code;
      }
      if (this.left) return new Promise<never>(() => undefined);
      if (pid !== undefined && !alive) {
        await this.finishOutput();
        return null;
      }
      if (pid === undefined) {
        if (this.stopAt) return null;
        if (Date.now() - opened > START_MS) throw new RpcError('NO_WINDOW', "The terminal window didn't open");
      } else if (this.stopAt) {
        // On a Mac the script has a group of its own, a moment after the window is there.
        const late = Date.now() - this.stopAt > KILL_GRACE_MS;
        const group = IS_WIN ? pid : (this.number('job') ?? (late ? pid : undefined));
        if (group !== undefined) {
          killGroup(group, signalled && late ? 'SIGKILL' : 'SIGTERM');
          signalled = true;
        }
      }
      await new Promise((r) => setTimeout(r, POLL_MS));
    }
  }

  /** Ends the script. The window stays, unless `close`. (On Windows it always goes.) */
  stop(close = false): void {
    if (close && !IS_WIN) {
      try {
        writeFileSync(join(this.dir, 'close'), '');
      } catch {
        /* over already */
      }
    }
    this.stopAt ??= Date.now();
  }

  /** Rift is quitting: the window and its script are the user's and go on. */
  leave(): void {
    this.left = true;
  }
}

function isAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return (e as NodeJS.ErrnoException).code === 'EPERM';
  }
}

/** Removes run folders an earlier Rift left behind. */
export function clearWindowRuns(root: string): void {
  try {
    for (const d of readdirSync(root)) if (d.startsWith(PREFIX)) rmSync(join(root, d), { recursive: true, force: true });
  } catch {
    /* no scripts yet */
  }
}
