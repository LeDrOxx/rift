import { homedir, arch, release, platform } from 'node:os';
import type { AgentInfo, PreviewCheckResult, SetupStep } from '../common/api';

/**
 * A plain-text report for "Copy diagnostics": setup checks with the commands Rift ran and their
 * output, the agent's state, the last preview checks and recent log lines. The home folder is
 * written as `~` and pairing codes are masked, so it can be pasted into a chat or an issue.
 */
export function diagnosticsReport(input: {
  appVersion: string;
  agent: AgentInfo;
  steps: SetupStep[];
  preview: Partial<Record<string, PreviewCheckResult>>;
  serveStatus: string;
  log: string;
}): string {
  const out: string[] = [];
  out.push(`Rift diagnostics — ${new Date().toISOString()}`);
  out.push(`App ${input.appVersion} on ${platform()} ${release()} (${arch()})`);
  out.push(`Agent: ${input.agent.state}${input.agent.version ? ` v${input.agent.version}` : ''} (bundled ${input.agent.bundledVersion ?? 'none'})`);
  if (input.agent.status) out.push(`  connections ${input.agent.status.connections}, sessions ${input.agent.status.sessions}`);
  if (input.agent.error) out.push(`  last error: ${input.agent.error}`);
  out.push('', '== Setup checks ==');
  for (const s of input.steps) {
    out.push(`${s.status.padEnd(8)} ${s.step.padEnd(20)} ${s.message}${s.code ? ` [${s.code}]` : ''}`);
    if (s.detail) {
      out.push(`         $ ${s.detail.command.join(' ')}`);
      for (const l of s.detail.output.split('\n').slice(0, 30)) out.push(`         ${l}`);
    }
  }
  out.push('', '== Preview checks ==');
  const checks = Object.values(input.preview).filter(Boolean) as PreviewCheckResult[];
  if (!checks.length) out.push('(none run)');
  for (const c of checks) {
    out.push(`${c.ok ? 'ok    ' : 'FAILED'} ${c.target}${c.device ? ` (${c.device})` : ''}: ${c.frames} frames, ${c.keyframes} keyframes, ${c.rtpPackets} RTP packets, ${c.kb} KB${c.startMs != null ? `, start ${c.startMs} ms` : ''}${c.error ? ` — ${c.error}` : ''}`);
  }
  out.push('', '== tailscale serve status ==', input.serveStatus.trim() || '(no output)');
  out.push('', '== Agent log (last lines) ==', input.log);
  return redact(out.join('\n'));
}

export function redact(text: string): string {
  const home = homedir();
  let t = home ? text.split(home).join('~') : text;
  if (process.platform === 'win32' && home) t = t.split(home.replace(/\\/g, '/')).join('~');
  // Pairing links and codes in log lines.
  t = t.replace(/([?&]code=)[A-Za-z0-9_-]+/g, '$1•••').replace(/\b(token|code)(["':= ]+)[A-Za-z0-9_-]{8,}/gi, '$1$2•••');
  return t;
}
