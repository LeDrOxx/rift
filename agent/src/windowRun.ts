import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { IS_WIN, killGroup, run } from './proc.js';
import { RpcError } from './rpcError.js';
import { defaultShell } from './terminal.js';

/**
 * Scripts that run in a terminal window on the computer's own screen. The window belongs to the
 * terminal app, not to Rift, so each run has a folder through which the two talk: `args` (what to
 * run), `pid` (written once the window is there) and `exit` (written once the script is over; the
 * window then stays open at a prompt). What to run is read from `args`, never put in a command.
 */

const POLL_MS = 300;
/** The first window can take a while: the terminal app may have to start. */
const START_MS = 60_000;
const KILL_GRACE_MS = 3000;
const PREFIX = 'window-';

/** Whether this system has a terminal Rift knows how to open. */
export const canOpenWindow = (platform: NodeJS.Platform = process.platform) => platform === 'darwin' || platform === 'win32';

/** The traps keep this wrapper alive when Ctrl-C or Stop ends the script; children don't inherit them. */
const MAC = `#!/bin/zsh -f
dir="\${0:A:h}"
job=()
while IFS= read -r -d '' a; do job+=("$a"); done < "$dir/args" || exit 1
print -r -- $$ > "$dir/pid" || exit 1
trap : INT TERM
clear
printf '\\e]0;%s\\a' "$job[2]"
code=1
cd -- "$job[1]" && { "\${(@)job[3,-1]}"; code=$?; }
{ print -r -- $code > "$dir/exit" } 2>/dev/null
exec "\${SHELL:-/bin/zsh}" -l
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
}

export class WindowRun {
  /** The script's exit code, or null when the window was closed or the run stopped before it had one. */
  readonly ended: Promise<number | null>;
  private readonly dir: string;
  private stopAt?: number;
  private left = false;

  constructor(job: WindowJob) {
    mkdirSync(job.root, { recursive: true, mode: 0o700 });
    this.dir = mkdtempSync(join(job.root, PREFIX));
    const title = job.title.replace(/[\x00-\x1f\x7f]/g, '');
    writeFileSync(join(this.dir, 'args'), [job.cwd, title, ...job.argv].map((s) => `${s}\0`).join(''), { mode: 0o600 });
    const file = join(this.dir, IS_WIN ? 'Rift.ps1' : 'Rift.command');
    writeFileSync(file, IS_WIN ? WIN : MAC, { mode: 0o700 });
    // Removing the folder also keeps a window that comes up too late from running anything.
    this.ended = this.follow(job, file).finally(() => {
      if (!this.left) rmSync(this.dir, { recursive: true, force: true });
    });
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
    await (job.open ?? openTerminal)(file, job.env);
    const opened = Date.now();
    let signalled = false;
    for (;;) {
      const pid = this.number('pid');
      const alive = pid !== undefined && isAlive(pid);
      // Read after `alive`: a script that just ended leaves its code first. From then on the
      // process is the user's own prompt, which Stop mustn't touch.
      const code = this.number('exit');
      if (code !== undefined) return code;
      if (this.left) return new Promise<never>(() => undefined);
      if (pid !== undefined && !alive) return null;
      if (pid === undefined) {
        if (this.stopAt) return null;
        if (Date.now() - opened > START_MS) throw new RpcError('NO_WINDOW', "The terminal window didn't open");
      } else if (this.stopAt) {
        if (!signalled) killGroup(pid, 'SIGTERM');
        else if (Date.now() - this.stopAt > KILL_GRACE_MS) killGroup(pid, 'SIGKILL');
        signalled = true;
      }
      await new Promise((r) => setTimeout(r, POLL_MS));
    }
  }

  /** Ends the script. The window stays. (On Windows it goes too.) */
  stop(): void {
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
