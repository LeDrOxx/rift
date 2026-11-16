import type { ChildProcess } from 'node:child_process';
import type { EventBus } from '../events.js';
import type { RunningApp } from './types.js';

/** Event plumbing every runner shares, so all kinds publish identical `app.state` / `app.log`. */
export abstract class RunnerBase<E extends { info: RunningApp }> {
  protected apps = new Map<string, E>();
  /** Last configuration picked per project, so the next Run (or Claude's run_app) reuses it. */
  protected picked = new Map<string, string>();

  constructor(protected bus: EventBus) {}

  get(project: string): RunningApp | undefined {
    return this.apps.get(project)?.info;
  }

  protected active(project: string): E | undefined {
    const e = this.apps.get(project);
    return e && e.info.state !== 'stopped' && e.info.state !== 'failed' ? e : undefined;
  }

  protected emitState(info: RunningApp): void {
    this.bus.publish('app.state', { ...info }, { project: info.project });
  }

  protected setState(info: RunningApp, state: RunningApp['state']): void {
    info.state = state;
    this.emitState(info);
  }

  protected log(project: string, text: string, error = false): void {
    for (const line of String(text).split('\n')) {
      if (line.trim()) this.bus.publish('app.log', { line: line.slice(0, 2000), error }, { project });
    }
  }

  /** Calls `onLine` for each complete stdout line; stderr goes straight to the log. */
  protected pipe(project: string, proc: ChildProcess, onLine: (line: string) => void, stderrIsError = true): void {
    let buf = '';
    proc.stdout?.setEncoding('utf8');
    proc.stdout?.on('data', (chunk: string) => {
      buf += chunk;
      let nl: number;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).replace(/\r$/, '');
        buf = buf.slice(nl + 1);
        onLine(line);
      }
    });
    proc.stdout?.on('end', () => {
      if (buf) onLine(buf);
      buf = '';
    });
    proc.stderr?.setEncoding('utf8');
    proc.stderr?.on('data', (d: string) => this.log(project, d, stderrIsError));
  }
}
