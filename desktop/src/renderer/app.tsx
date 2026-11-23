import { render } from 'preact';
import { useCallback, useEffect, useMemo, useRef, useState } from 'preact/hooks';
import type {
  AgentInfo,
  AppInfo,
  Connection,
  FreeChat,
  PairedDevice,
  PairLink,
  PreviewCheckResult,
  PreviewTarget,
  QuotaInfo,
  RiftApi,
  Settings,
  SetupStep,
  StreamsInfo,
  UsageSnapshot,
  UpdateState,
} from '../common/api';

declare global {
  interface Window {
    rift: RiftApi;
  }
}
const rift = window.rift;

type View = 'setup' | 'dashboard' | 'chats' | 'phone' | 'preview' | 'logs' | 'settings';

// ---------------------------------------------------------------------------------------------
// shared state

function useAgent(): AgentInfo | undefined {
  const [a, setA] = useState<AgentInfo>();
  useEffect(() => {
    void rift.agent().then(setA);
    return rift.onAgent(setA);
  }, []);
  return a;
}

/** Setup steps by id, updated live as `rift setup` prints them. */
function useSteps(): { steps: Map<string, SetupStep>; running: boolean; run: (fix?: boolean | 'reset-serve') => Promise<void>; resetServe: () => Promise<void> } {
  const [steps, setSteps] = useState(new Map<string, SetupStep>());
  const [running, setRunning] = useState(false);
  useEffect(
    () =>
      rift.onSetupStep((s) =>
        setSteps((prev) => {
          const next = new Map(prev);
          next.set(s.step, s);
          return next;
        }),
      ),
    [],
  );
  const run = useCallback(async (fix: boolean | 'reset-serve' = false) => {
    setRunning(true);
    try {
      await rift.runSetup(fix);
    } finally {
      setRunning(false);
    }
  }, []);
  const resetServe = useCallback(async () => {
    setRunning(true);
    try {
      await rift.resetServe();
    } finally {
      setRunning(false);
    }
  }, []);
  return { steps, running, run, resetServe };
}

function usePoll<T>(fn: () => Promise<T>, ms: number, deps: unknown[] = []): T | undefined {
  const [v, setV] = useState<T>();
  useEffect(() => {
    let alive = true;
    const tick = () => fn().then((r) => alive && setV(r)).catch(() => undefined);
    tick();
    const t = setInterval(tick, ms);
    return () => {
      alive = false;
      clearInterval(t);
    };
  }, deps);
  return v;
}

// ---------------------------------------------------------------------------------------------
// small components

const ICON: Record<string, string> = { ok: '✓', action: '!', waiting: '…', optional: '○', skipped: '–', running: '◌' };


// Line icons for the sidebar (24×24, stroke = currentColor).
const NAV_ICON: Record<string, any> = {
  dashboard: <><circle cx="12" cy="12" r="8.5" /><circle cx="12" cy="12" r="4.5" /><circle cx="12" cy="12" r="1.2" fill="currentColor" /></>,
  setup: <><path d="M4 7h10M18 7h2M4 17h4M12 17h8" /><circle cx="16" cy="7" r="2" /><circle cx="10" cy="17" r="2" /></>,
  phone: <><rect x="7" y="3" width="10" height="18" rx="2.5" /><path d="M11 18h2" /></>,
  preview: <><rect x="3" y="5" width="18" height="12" rx="2" /><path d="M10 9.5v4l3.5-2z" fill="currentColor" /><path d="M8 20h8" /></>,
  logs: <><path d="M5 6h14M5 10h14M5 14h9M5 18h6" /></>,
  chats: <><path d="M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3v-3H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z" /></>,
  settings: <><circle cx="12" cy="12" r="3" /><path d="M12 3v2.5M12 18.5V21M3 12h2.5M18.5 12H21M5.6 5.6l1.8 1.8M16.6 16.6l1.8 1.8M5.6 18.4l1.8-1.8M16.6 7.4l1.8-1.8" /></>,
};

function NavIcon({ v }: { v: string }) {
  return (
    <svg class="nav-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">
      {NAV_ICON[v]}
    </svg>
  );
}

/** The Rift mark (orbits around a core), drawn in the logo's colours. */
function Orbit({ size = 28, live }: { size?: number; live?: boolean }) {
  // Geometry measured from build/icon.png: each moon sits in the gap of its own ring.
  return (
    <svg class={`orbit ${live ? 'live' : ''}`} width={size} height={size} viewBox="16 16 68 68" fill="none" stroke-linecap="round">
      <g class="orbit-outer">
        <path d="M36.84 24.72 A28.5 28.5 0 1 1 24.72 36.84" stroke="#6e72bd" stroke-width="4.5" />
        <circle cx="29.92" cy="29.92" r="2.6" fill="#e2d5eb" />
      </g>
      <g class="orbit-inner">
        <path d="M55.26 67.21 A18 18 0 1 1 67.21 55.26" stroke="#6e72bd" stroke-width="4.5" />
        <circle cx="62.52" cy="62.52" r="2.6" fill="#e2d5eb" />
      </g>
      <circle cx="50" cy="50" r="6" fill="#e2d5eb" stroke="#6e72bd" stroke-width="1.5" />
    </svg>
  );
}

function StatusDot({ status }: { status: string }) {
  return <span class={`dot dot-${status}`}>{ICON[status] ?? '•'}</span>;
}

function Btn(props: { onClick: () => unknown; children: any; kind?: 'primary' | 'secondary' | 'danger' | 'link'; disabled?: boolean; title?: string }) {
  const [busy, setBusy] = useState(false);
  return (
    <button
      class={`btn btn-${props.kind ?? 'secondary'}`}
      disabled={props.disabled || busy}
      title={props.title}
      onClick={async () => {
        setBusy(true);
        try {
          await props.onClick();
        } finally {
          setBusy(false);
        }
      }}
    >
      {busy ? <span class="spinner" /> : null}
      {props.children}
    </button>
  );
}

function Svg({ svg, class: cls }: { svg: string; class?: string }) {
  // QR codes generated in the main process from our own data (qrcode-generator SVG).
  return <div class={cls} dangerouslySetInnerHTML={{ __html: svg }} />;
}

function Details({ step }: { step: SetupStep }) {
  if (!step.detail) return null;
  const cmd = step.detail.command.map((a) => (/\s/.test(a) ? `"${a}"` : a)).join(' ');
  return (
    <details class="details">
      <summary>Details</summary>
      <div class="cmd">
        <code>$ {cmd}</code>
        <Btn kind="link" onClick={() => rift.copy(cmd)}>
          Copy command
        </Btn>
      </div>
      <pre>{step.detail.output}</pre>
    </details>
  );
}

function Copyable({ text }: { text: string }) {
  return (
    <div class="cmd">
      <code>{text}</code>
      <Btn kind="link" onClick={() => rift.copy(text)}>
        Copy
      </Btn>
    </div>
  );
}

function ago(ms?: number): string {
  if (!ms) return 'never';
  const m = Math.round((Date.now() - ms) / 60000);
  return m < 1 ? 'just now' : m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`;
}

function duration(ms: number): string {
  const s = Math.floor(ms / 1000);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  return h < 48 ? `${h} h ${m % 60} min` : `${Math.floor(h / 24)} days`;
}

// ---------------------------------------------------------------------------------------------
// setup

const done = (s?: SetupStep) => !!s && (s.status === 'ok' || s.status === 'optional');

interface Group {
  id: string;
  title: string;
  steps: string[];
  optional?: boolean;
}

const GROUPS: Group[] = [
  { id: 'agent', title: 'Rift agent', steps: ['agent'] },
  { id: 'tailscale', title: 'Tailscale on this computer', steps: ['tailscale.installed', 'tailscale.running'] },
  { id: 'access', title: 'Secure access for your phone', steps: ['tailscale.serve', 'https'] },
];

function SetupView({ app, agent, st, go }: { app: AppInfo; agent?: AgentInfo; st: ReturnType<typeof useSteps>; go: (v: View) => void }) {
  const { steps, running, run, resetServe } = st;
  const devices = usePoll(() => rift.devices(), 3000);
  const conns = usePoll(() => rift.connections(), 2000);
  const phones = (devices ?? []).filter((d) => !/^(VS Code|JetBrains|Rift Desktop)/.test(d.name));
  const live = (conns ?? []).filter((c) => c.client === 'phone' && c.deviceId && c.viaTailnet);

  // Re-check while something is on its way (HTTPS certificate, Tailscale sign-in), and on focus.
  const waiting = [...steps.values()].some((s) => s.status === 'waiting');
  useEffect(() => {
    if (!waiting) return;
    const t = setInterval(() => void run(false), 3000);
    return () => clearInterval(t);
  }, [waiting]);
  useEffect(() => {
    const f = () => void run(false);
    window.addEventListener('focus', f);
    return () => window.removeEventListener('focus', f);
  }, []);

  const groupDone = (g: Group) => g.steps.every((id) => done(steps.get(id)));
  const accessReady = GROUPS.every(groupDone);
  const firstOpen = GROUPS.find((g) => !groupDone(g))?.id ?? (phones.length && live.length ? 'previews' : 'phone');

  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Set up Rift</h1>
          <p class="muted">Rift connects your phone to this {app.computer} over your private Tailscale network. Each step checks itself; buttons do the work for you.</p>
        </div>
        <Btn onClick={() => run(false)} disabled={running}>
          {running ? 'Checking…' : 'Check again'}
        </Btn>
      </header>

      {GROUPS.map((g, i) => (
        <section class={`card step-group ${groupDone(g) ? 'is-done' : ''} ${firstOpen === g.id ? 'is-current' : ''}`}>
          <h2>
            <span class="num">{groupDone(g) ? '✓' : i + 1}</span>
            {g.title}
          </h2>
          {g.id === 'agent' ? <AgentStep agent={agent} step={steps.get('agent')} /> : null}
          {g.steps
            .filter((id) => g.id !== 'agent')
            .map((id) => {
              const s = steps.get(id);
              return s ? <StepRow step={s} actions={<StepActions step={s} run={run} resetServe={resetServe} />} /> : <PendingRow />;
            })}
        </section>
      ))}

      <section class={`card step-group ${phones.length && live.length ? 'is-done' : ''} ${firstOpen === 'phone' ? 'is-current' : ''}`}>
        <h2>
          <span class="num">{phones.length && live.length ? '✓' : 4}</span>
          Connect your phone
        </h2>
        {!accessReady ? (
          <p class="muted">Finish the steps above first.</p>
        ) : (
          <>
            <PhoneVerify live={live} phones={phones} />
            {!live.length ? <PairPanel compact /> : null}
          </>
        )}
      </section>

      <section class={`card step-group ${firstOpen === 'previews' ? 'is-current' : ''}`}>
        <h2>
          <span class="num">5</span>
          Check previews
        </h2>
        <p class="muted">
          Make sure simulators, emulators and web pages can be streamed to your phone.{' '}
          <a href="#" onClick={(e) => (e.preventDefault(), go('preview'))}>
            Open the preview checks →
          </a>
        </p>
        <PreviewSummary steps={steps} />
      </section>

      <section class="card step-group optional">
        <h2>
          <span class="num">{done(steps.get('claude.installed')) && done(steps.get('claude.login')) ? '✓' : '+'}</span>
          Claude Code <span class="tag">optional</span>
        </h2>
        <p class="muted">Needed for chat with Claude from your phone. Devices and previews work without it.</p>
        {['git', 'claude.installed', 'claude.login'].map((id) => {
          const s = steps.get(id);
          return s ? <StepRow step={s} actions={<ClaudeActions step={s} app={app} />} /> : null;
        })}
      </section>
    </div>
  );
}

function PendingRow() {
  return (
    <div class="row muted">
      <span class="spinner" /> Checking…
    </div>
  );
}

function StepRow({ step, actions }: { step: SetupStep; actions?: any }) {
  return (
    <div class={`row status-${step.status}`}>
      <StatusDot status={step.status} />
      <div class="row-main">
        <div>{step.message}</div>
        <Details step={step} />
      </div>
      <div class="row-actions">{actions}</div>
    </div>
  );
}

function AgentStep({ agent, step }: { agent?: AgentInfo; step?: SetupStep }) {
  if (!agent) return <PendingRow />;
  const ok = agent.state === 'running';
  const label =
    agent.state === 'running'
      ? `The Rift agent ${agent.version} is running`
      : agent.state === 'starting'
        ? 'Starting the Rift agent…'
        : agent.state === 'not-installed'
          ? 'The Rift agent is not installed yet'
          : agent.state === 'dev'
            ? 'The Rift agent is stopped (development build: Start runs it from the checkout)'
            : 'The Rift agent is stopped';
  return (
    <div class={`row status-${ok ? 'ok' : 'action'}`}>
      <StatusDot status={ok ? 'ok' : agent.state === 'starting' ? 'waiting' : 'action'} />
      <div class="row-main">
        <div>{label}</div>
        {agent.error ? <div class="error">{agent.error}</div> : null}
        {step && !ok ? <Details step={step} /> : null}
      </div>
      <div class="row-actions">
        {agent.state === 'not-installed' ? (
          <Btn kind="primary" onClick={() => rift.agentAction('install')}>
            Install
          </Btn>
        ) : agent.state === 'stopped' || agent.state === 'dev' ? (
          <Btn kind="primary" onClick={() => rift.agentAction('start')}>
            Start
          </Btn>
        ) : null}
      </div>
    </div>
  );
}

function StepActions({ step, run, resetServe }: { step: SetupStep; run: (fix?: boolean | 'reset-serve') => Promise<void>; resetServe: () => Promise<void> }) {
  if (step.status === 'ok' || step.status === 'skipped') return null;
  const open = (label: string) =>
    step.url ? (
      <Btn kind="primary" onClick={() => rift.openExternal(step.url!)}>
        {label}
      </Btn>
    ) : null;
  switch (step.step) {
    case 'tailscale.installed':
      return step.code === 'tailscale-cli' ? (
        <Btn kind="primary" onClick={() => rift.openTailscale()}>
          Open Tailscale
        </Btn>
      ) : (
        open('Download Tailscale')
      );
    case 'tailscale.running':
      return (
        <Btn kind="primary" onClick={() => rift.openTailscale()}>
          Open Tailscale
        </Btn>
      );
    case 'tailscale.serve':
      if (step.code === 'serve-conflict')
        return (
          <Btn kind="danger" onClick={resetServe}>
            Reset and turn on…
          </Btn>
        );
      if (step.url)
        return (
          <>
            {open(step.code === 'https-off' ? 'Turn on HTTPS' : 'Allow Serve')}
            <Btn onClick={() => run(true)}>Try again</Btn>
          </>
        );
      return (
        <Btn kind="primary" onClick={() => run(true)}>
          Turn on
        </Btn>
      );
    case 'https':
      if (step.code === 'serve-conflict')
        return (
          <Btn kind="danger" onClick={resetServe}>
            Reset and turn on…
          </Btn>
        );
      return open('Open Tailscale DNS settings');
    default:
      return open('Open');
  }
}

function ClaudeActions({ step, app }: { step: SetupStep; app: AppInfo }) {
  if (step.status === 'ok' || step.status === 'skipped') return null;
  if (step.step === 'claude.installed')
    return (
      <div class="stack">
        <span class="muted small">Run in a terminal:</span>
        <Copyable text={app.platform === 'win32' ? 'irm https://claude.ai/install.ps1 | iex' : 'curl -fsSL https://claude.ai/install.sh | bash'} />
      </div>
    );
  if (step.step === 'claude.login')
    return (
      <div class="stack">
        <span class="muted small">In a terminal, run this and type /login (use your Claude subscription, not an API key):</span>
        <Copyable text="claude" />
      </div>
    );
  return step.url ? <Btn onClick={() => rift.openExternal(step.url!)}>Download</Btn> : null;
}

// ---------------------------------------------------------------------------------------------
// phone

function PhoneVerify({ live, phones }: { live: Connection[]; phones: PairedDevice[] }) {
  const streams = usePoll(() => rift.streams(), 1500);
  const peers = (streams?.peers ?? []).filter((p) => live.some((c) => c.id === p.connId));
  const streaming = peers.find((p) => p.state === 'connected' && p.framesSent > 0);
  const overTailnet = streaming && streams?.tailscaleIp && streaming.local?.startsWith(streams.tailscaleIp);
  return (
    <div>
      <div class={`row status-${live.length ? 'ok' : phones.length ? 'waiting' : 'action'}`}>
        <StatusDot status={live.length ? 'ok' : phones.length ? 'waiting' : 'action'} />
        <div class="row-main">
          {live.length ? (
            live.map((c) => (
              <div>
                <b>{c.deviceName}</b> is connected over Tailscale{c.rttMs != null ? ` (${c.rttMs} ms round trip)` : ''}.
              </div>
            ))
          ) : phones.length ? (
            <div>Open the Rift app on your phone ({phones.map((p) => p.name).join(', ')}). Waiting for it to connect…</div>
          ) : (
            <div>Pair the Rift app on your phone with the codes below.</div>
          )}
        </div>
      </div>
      {live.length ? (
        <div class={`row status-${streaming ? 'ok' : 'waiting'}`}>
          <StatusDot status={streaming ? 'ok' : 'optional'} />
          <div class="row-main">
            {streaming ? (
              <div>
                Live video reaches {streaming.deviceName}: {streaming.framesSent} frames sent{overTailnet ? ' over your Tailscale address' : ''}
                {streaming.rttMs != null ? `, ${Math.round(streaming.rttMs)} ms` : ''}.
              </div>
            ) : (
              <div>
                To check live video, open a preview on your phone (a simulator, emulator or web page). This turns green once frames arrive.
                {peers.length ? <span class="muted"> Video connection: {peers[0].state}…</span> : null}
              </div>
            )}
          </div>
        </div>
      ) : null}
    </div>
  );
}

function PairPanel({ compact }: { compact?: boolean }) {
  const [pair, setPair] = useState<PairLink>();
  const [err, setErr] = useState<string>();
  const [tsQr, setTsQr] = useState<string>();
  const load = useCallback(async () => {
    try {
      setErr(undefined);
      setPair(await rift.pairLink());
    } catch (e) {
      setErr((e as Error).message);
    }
  }, []);
  useEffect(() => {
    void load();
    void rift.tailscaleQr().then(setTsQr);
    // Codes expire after 5 minutes.
    const t = setInterval(load, 4.5 * 60_000);
    return () => clearInterval(t);
  }, []);
  return (
    <div class={`pair ${compact ? 'compact' : ''}`}>
      <div class="pair-card">
        <h3>1. Tailscale on your phone</h3>
        {tsQr ? <Svg class="qr" svg={tsQr} /> : null}
        <ol>
          <li>
            Scan to install <b>Tailscale</b> (App Store or Google Play).
          </li>
          <li>
            Sign in with the <b>same account</b> as this computer.
          </li>
          <li>Turn the VPN on.</li>
        </ol>
      </div>
      <div class="pair-card">
        <h3>2. Pair the Rift app</h3>
        {pair ? <Svg class="qr" svg={pair.qrSvg} /> : <div class="qr placeholder">{err ? <span class="error">{err}</span> : <span class="spinner" />}</div>}
        <ol>
          <li>
            Open the <b>Rift</b> app and scan this code.
          </li>
          {pair ? (
            <li>
              It connects to <code>{pair.host}</code>.
            </li>
          ) : null}
        </ol>
        <p class="muted small">Each code works once and expires after 5 minutes.</p>
        <Btn onClick={load}>New code</Btn>
      </div>
    </div>
  );
}

/**
 * Free chats (Claude in the home folder, started from the phone): open one here and keep going,
 * or hand it to the Claude Code CLI in a terminal or to Anthropic's Claude Desktop app.
 */
function ChatsView({ app }: { app: AppInfo }) {
  const [chats, setChats] = useState<FreeChat[]>();
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState<string>();
  const load = useCallback(() => {
    rift.chats().then(
      (c) => {
        setChats(c);
        setError(undefined);
      },
      (e) => setError(String(e?.message ?? e).replace(/^Error invoking remote method '[^']+': (Error: )?/, '')),
    );
  }, []);
  useEffect(() => {
    load();
    const off = rift.onChatsChanged(load);
    const t = setInterval(load, 15_000);
    return () => {
      off();
      clearInterval(t);
    };
  }, []);
  const act = async (key: string, fn: () => Promise<unknown>) => {
    setBusy(key);
    try {
      await fn();
    } catch (e: any) {
      setError(String(e?.message ?? e).replace(/^Error invoking remote method '[^']+': (Error: )?/, ''));
    } finally {
      setBusy(undefined);
      load();
    }
  };
  const live = (s: string) => s === 'running' || s === 'waiting' || s === 'starting';
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Chats</h1>
          <p class="muted">Chats with Claude that aren't tied to a project. Start one on your phone, then take over here.</p>
        </div>
        <Btn kind="primary" onClick={() => act('new', () => rift.openChat())} disabled={busy === 'new'}>
          New chat
        </Btn>
      </header>
      {error ? <section class="card"><p class="muted">{error}</p></section> : null}
      <section class="card">
        {!chats ? (
          <p class="muted">Loading…</p>
        ) : chats.length === 0 ? (
          <p class="muted">No chats yet. Tap “Ask Claude” on your phone, or start one here.</p>
        ) : (
          <div class="chat-list">
            {chats.map((c) => (
              <div class="chat-row">
                <div class="chat-main">
                  <div class="chat-title">
                    {live(c.state) ? <span class={`live-dot ${c.state === 'waiting' ? 'waiting' : ''}`} /> : null}
                    {c.title || 'Untitled chat'}
                  </div>
                  <div class="muted small">
                    {live(c.state) ? (c.state === 'waiting' ? 'Waiting for you' : 'Working') : ago(c.updatedAt)}
                    {c.origin === 'desk' ? ' · started in a terminal' : ''}
                  </div>
                </div>
                <Btn kind="secondary" onClick={() => act(`o:${c.id}`, () => rift.openChat(c.id))} disabled={busy === `o:${c.id}`}>
                  Open
                </Btn>
                <OpenWith
                  disabled={!c.sdkSessionId || busy === `t:${c.id}` || busy === `d:${c.id}`}
                  title={c.sdkSessionId ? 'Continue this chat in another app (Rift lets go of it)' : 'Send a message first'}
                  items={[
                    { label: 'Terminal', hint: 'Claude Code CLI', onClick: () => act(`t:${c.id}`, () => rift.continueInTerminal(c.id, c.sdkSessionId ?? '')) },
                    ...(app.platform !== 'linux'
                      ? [{ label: 'Claude Desktop', hint: 'Desktop app', onClick: () => act(`d:${c.id}`, () => rift.continueInDesktopApp(c.id, c.sdkSessionId ?? '')) }]
                      : []),
                  ]}
                />
              </div>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}

/** "Open with ↗" button that drops down a small menu of apps to hand the chat to. */
function OpenWith(props: { items: { label: string; hint?: string; onClick: () => unknown }[]; disabled?: boolean; title?: string }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => {
      if (ref.current && !ref.current.contains(e.target as Node)) setOpen(false);
    };
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && setOpen(false);
    document.addEventListener('mousedown', onDown);
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('mousedown', onDown);
      document.removeEventListener('keydown', onKey);
    };
  }, [open]);
  return (
    <div class="open-with" ref={ref}>
      <button class="btn btn-secondary" disabled={props.disabled} title={props.title} aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(!open)}>
        Open with
        <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
          <path d="M14 4h6v6M20 4l-9 9M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4" />
        </svg>
      </button>
      {open ? (
        <div class="menu" role="menu">
          {props.items.map((it) => (
            <button
              class="menu-item"
              role="menuitem"
              onClick={() => {
                setOpen(false);
                it.onClick();
              }}
            >
              <span>{it.label}</span>
              {it.hint ? <span class="muted small">{it.hint}</span> : null}
            </button>
          ))}
        </div>
      ) : null}
    </div>
  );
}

function PhoneView() {
  const devices = usePoll(() => rift.devices(), 3000);
  const conns = usePoll(() => rift.connections(), 2000);
  const phones = (devices ?? []).filter((d) => !d.name.startsWith('VS Code'));
  const live = (conns ?? []).filter((c) => c.client === 'phone' && c.deviceId && c.viaTailnet);
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Phones</h1>
          <p class="muted">Pair a phone and see which ones are connected right now.</p>
        </div>
      </header>
      <section class="card">
        <h2>Connection check</h2>
        <PhoneVerify live={live} phones={phones} />
      </section>
      <section class="card">
        <h2>Connect a phone</h2>
        <PairPanel />
      </section>
      <section class="card">
        <h2>Paired devices</h2>
        <DeviceList devices={devices ?? []} conns={conns ?? []} />
      </section>
    </div>
  );
}

function DeviceList({ devices, conns }: { devices: PairedDevice[]; conns: Connection[] }) {
  if (!devices.length) return <p class="muted">No paired devices yet.</p>;
  return (
    <table class="table">
      <thead>
        <tr>
          <th>Device</th>
          <th>Status</th>
          <th>Paired</th>
          <th />
        </tr>
      </thead>
      <tbody>
        {devices.map((d) => {
          const c = conns.find((x) => x.deviceId === d.id);
          return (
            <tr>
              <td>{d.name}</td>
              <td>
                {c ? (
                  <span class="pill ok">
                    connected{c.viaTailnet ? ' via Tailscale' : ' locally'}
                    {c.rttMs != null ? ` · ${c.rttMs} ms` : ''}
                  </span>
                ) : (
                  <span class="muted">last seen {ago(d.last_seen)}</span>
                )}
              </td>
              <td class="muted">{new Date(d.created_at).toLocaleDateString()}</td>
              <td class="right">
                <Btn kind="link" onClick={() => rift.revoke(d.id)}>
                  Remove
                </Btn>
              </td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );
}

// ---------------------------------------------------------------------------------------------
// previews

const TARGETS: Array<{ id: PreviewTarget; title: string; steps: string[]; mac?: boolean; mode: 'web' | 'mobile' }> = [
  { id: 'web', title: 'Web preview', steps: ['browser', 'ffmpeg'], mode: 'web' },
  { id: 'android', title: 'Android emulator', steps: ['android', 'scrcpy'], mode: 'mobile' },
  { id: 'ios', title: 'iOS simulator', steps: ['ios', 'idb'], mac: true, mode: 'mobile' },
];

function PreviewSummary({ steps }: { steps: Map<string, SetupStep> }) {
  const [last, setLast] = useState<Partial<Record<PreviewTarget, PreviewCheckResult>>>({});
  useEffect(() => void rift.lastPreviewChecks().then(setLast), []);
  return (
    <div class="chips">
      {TARGETS.filter((t) => [...steps.values()].some((s) => s.preview === t.id)).map((t) => {
        const tools = t.steps.map((id) => steps.get(id)).filter(Boolean) as SetupStep[];
        const toolsOk = tools.every((s) => s.status === 'ok');
        const r = last[t.id];
        const st = r ? (r.ok ? 'ok' : 'action') : toolsOk ? 'waiting' : tools.some((s) => s.status === 'action') ? 'action' : 'optional';
        return (
          <span class={`chip status-${st}`}>
            <StatusDot status={st} /> {t.title}
            {r ? (r.ok ? ' works' : ' failed') : toolsOk ? ': not tested' : ': tools missing'}
          </span>
        );
      })}
    </div>
  );
}

function PreviewView({ app, st }: { app: AppInfo; st: ReturnType<typeof useSteps> }) {
  const { steps } = st;
  const [settings, setSettings] = useState<Settings>();
  const [last, setLast] = useState<Partial<Record<PreviewTarget, PreviewCheckResult>>>({});
  const [running, setRunning] = useState<PreviewTarget>();
  const [pending, setPending] = useState<Partial<Record<PreviewTarget, PreviewCheckResult>>>({});
  useEffect(() => {
    void rift.settings().then(setSettings);
    void rift.lastPreviewChecks().then(setLast);
  }, []);
  const check = async (t: PreviewTarget, boot = false) => {
    setRunning(t);
    setPending((p) => ({ ...p, [t]: undefined }));
    try {
      const r = await rift.previewCheck(t, boot);
      if (r.code === 'not-booted' || r.code === 'busy') setPending((p) => ({ ...p, [t]: r }));
      else setLast((l) => ({ ...l, [t]: r }));
    } finally {
      setRunning(undefined);
    }
  };
  const mode = settings?.previewMode;
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Previews</h1>
          <p class="muted">Each check streams real video through the same path your phone uses (encoder → WebRTC) for a few seconds and reports what arrived.</p>
        </div>
      </header>
      <section class="card">
        <h2>What do you preview?</h2>
        <div class="segmented">
          {(['mobile', 'web', 'both'] as const).map((m) => (
            <button class={mode === m ? 'on' : ''} onClick={async () => setSettings(await rift.setSettings({ previewMode: m }))}>
              {m === 'mobile' ? 'Mobile apps' : m === 'web' ? 'Websites' : 'Both'}
            </button>
          ))}
        </div>
        <p class="muted small">{mode ? 'Tools for this choice are required; the others are optional.' : 'Not chosen yet (the phone app asks too). Until then every preview tool is optional.'}</p>
      </section>
      {TARGETS.filter((t) => !t.mac || app.platform === 'darwin').map((t) => {
        const tools = t.steps.map((id) => steps.get(id)).filter(Boolean) as SetupStep[];
        const r = last[t.id];
        const p = pending[t.id];
        const toolsOk = tools.length > 0 && tools.every((s) => s.status === 'ok');
        const wanted = mode === 'both' || mode === t.mode;
        return (
          <section class={`card ${wanted ? '' : 'dim'}`}>
            <h2>
              {t.title} {!wanted && mode ? <span class="tag">optional</span> : null}
            </h2>
            {tools.length ? tools.map((s) => <StepRow step={s} actions={s.status !== 'ok' && s.url ? <Btn onClick={() => rift.openExternal(s.url!)}>Get it</Btn> : null} />) : <PendingRow />}
            <div class="check">
              {r ? <CheckResult r={r} /> : <p class="muted">Not tested yet.</p>}
              {p ? (
                <div class="row status-waiting">
                  <StatusDot status="waiting" />
                  <div class="row-main">{p.error}</div>
                  <div class="row-actions">
                    {p.code === 'not-booted' ? (
                      <Btn kind="primary" onClick={() => check(t.id, true)}>
                        Start {t.id === 'ios' ? 'simulator' : 'emulator'} and test
                      </Btn>
                    ) : null}
                  </div>
                </div>
              ) : null}
              <Btn kind={r ? 'secondary' : 'primary'} disabled={!!running || !toolsOk} onClick={() => check(t.id)} title={toolsOk ? '' : 'Install the tools above first'}>
                {running === t.id ? 'Testing…' : r ? 'Run again' : 'Run check'}
              </Btn>
            </div>
          </section>
        );
      })}
    </div>
  );
}

function CheckResult({ r }: { r: PreviewCheckResult }) {
  return (
    <div class={`row status-${r.ok ? 'ok' : 'action'}`}>
      <StatusDot status={r.ok ? 'ok' : 'action'} />
      <div class="row-main">
        <div>
          {r.ok ? 'Works' : 'Failed'}
          {r.device ? ` with ${r.device}` : ''}
          {r.at ? <span class="muted"> · {ago(r.at)}</span> : null}
        </div>
        {r.ok ? (
          <div class="muted small">
            {r.frames} frames ({r.keyframes} keyframes), {r.kb} KB over WebRTC{r.width ? `, ${r.width}×${r.height}` : ''}
            {r.startMs != null ? `, started in ${r.startMs < 1000 ? `${r.startMs} ms` : `${(r.startMs / 1000).toFixed(1)} s`}` : ''}
          </div>
        ) : null}
        {r.error ? <div class={r.ok ? 'muted small' : 'error'}>{r.error}</div> : null}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------------------------------------
// dashboard

function Dashboard({ agent, st, go }: { agent?: AgentInfo; st: ReturnType<typeof useSteps>; go: (v: View) => void }) {
  const devices = usePoll(() => rift.devices(), 5000);
  const conns = usePoll(() => rift.connections(), 3000);
  const ts = st.steps.get('tailscale.running');
  const https = st.steps.get('https');
  const s = agent?.status;
  const running = agent?.state === 'running';
  const busy = agent?.state === 'starting' || agent?.state === 'stopping';
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Overview</h1>
          <p class="muted">Your phone's connection to this computer.</p>
        </div>
      </header>
      <section class={`hero ${running ? 'is-live' : ''}`}>
        <div class="hero-art">
          <Orbit size={170} live={running} />
        </div>
        <div class="hero-text">
          <div class="hero-title">{running ? 'Rift is running' : busy ? `Agent ${agent?.state}…` : agent?.state === 'not-installed' ? 'Rift isn\'t installed yet' : 'Rift is stopped'}</div>
          <p class="muted">
            {running
              ? `${s?.connections ?? 0} client${s?.connections === 1 ? '' : 's'} connected${s?.startedAt ? ` · up ${duration(Date.now() - s.startedAt)}` : ''}`
              : 'Start the agent so your phone can reach this computer.'}
          </p>
        </div>
      </section>
      <div class="grid">
        <section class="card">
          <h2>
            <StatusDot status={running ? 'ok' : busy ? 'waiting' : 'action'} /> Agent
          </h2>
          <dl>
            <dt>State</dt>
            <dd>{agent?.state ?? '…'}</dd>
            <dt>Version</dt>
            <dd>
              {agent?.version ?? '—'}
              {agent?.bundledVersion && agent.version && agent.version !== agent.bundledVersion ? <span class="muted"> (this app ships {agent.bundledVersion})</span> : null}
            </dd>
            {s?.startedAt ? (
              <>
                <dt>Up for</dt>
                <dd>{duration(Date.now() - s.startedAt)}</dd>
              </>
            ) : null}
            {s ? (
              <>
                <dt>Clients</dt>
                <dd>{s.connections}</dd>
                <dt>Claude sessions</dt>
                <dd>
                  {s.sessions}
                  {s.running ? ` (${s.running} working)` : ''}
                </dd>
              </>
            ) : null}
          </dl>
          {agent?.error ? <p class="error">{agent.error}</p> : null}
          <div class="actions">
            {running ? (
              <>
                <Btn onClick={() => rift.agentAction('restart')} disabled={busy}>
                  Restart
                </Btn>
                <Btn kind="danger" onClick={() => rift.agentAction('stop')} disabled={busy}>
                  Stop
                </Btn>
              </>
            ) : agent?.state === 'not-installed' ? (
              <Btn kind="primary" onClick={() => rift.agentAction('install')}>
                Install
              </Btn>
            ) : (
              <Btn kind="primary" onClick={() => rift.agentAction('start')} disabled={busy}>
                Start
              </Btn>
            )}
            {agent?.bundledVersion && agent.version && agent.version !== agent.bundledVersion && running ? (
              <Btn onClick={() => rift.agentAction('update')}>Update to {agent.bundledVersion}</Btn>
            ) : null}
            <Btn kind="link" onClick={() => go('logs')}>
              Logs
            </Btn>
          </div>
        </section>
        <section class="card">
          <h2>
            <StatusDot status={done(ts) && done(https) ? 'ok' : 'action'} /> Network
          </h2>
          <p>{ts?.message ?? 'Checking Tailscale…'}</p>
          <p class="muted">{https?.message ?? ''}</p>
          {!(done(ts) && done(https)) ? (
            <Btn kind="primary" onClick={() => go('setup')}>
              Fix in setup
            </Btn>
          ) : null}
        </section>
        {running ? <UsageCard quota={s?.quota} /> : null}
        <section class="card wide">
          <h2>Devices</h2>
          <DeviceList devices={(devices ?? []).filter((d) => !d.name.startsWith('VS Code'))} conns={conns ?? []} />
          <div class="actions">
            <Btn kind="primary" onClick={() => go('phone')}>
              Connect a phone
            </Btn>
          </div>
        </section>
        <section class="card wide">
          <h2>Previews</h2>
          <PreviewSummary steps={st.steps} />
          <div class="actions">
            <Btn onClick={() => go('preview')}>Run preview checks</Btn>
          </div>
        </section>
      </div>
    </div>
  );
}

function until(ms?: number): string {
  if (!ms) return '';
  const m = Math.max(0, Math.round((ms - Date.now()) / 60000));
  if (m < 60) return `resets in ${m} min`;
  if (m < 1440) return `resets in ${Math.floor(m / 60)} h ${m % 60} min`;
  return `resets ${new Date(ms).toLocaleDateString(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' })}`;
}

/** Claude plan usage (same numbers as Claude Code's /usage). Reading it costs no tokens. */
function UsageCard({ quota }: { quota?: QuotaInfo }) {
  const [u, setU] = useState<UsageSnapshot | undefined>();
  const [loading, setLoading] = useState(true);
  const load = useCallback(async (force = false) => {
    setLoading(true);
    try {
      setU(await rift.usage(force));
    } finally {
      setLoading(false);
    }
  }, []);
  useEffect(() => {
    void load();
    const t = setInterval(() => void load(), 60_000);
    return () => clearInterval(t);
  }, [load]);
  const worst = Math.max(0, ...(u?.windows ?? []).map((w) => w.usedPercent));
  const status = quota?.status === 'exhausted' ? 'action' : quota?.status === 'warning' || worst >= 80 ? 'waiting' : 'ok';
  return (
    <section class="card wide">
      <h2>
        <StatusDot status={u?.available ? status : 'optional'} /> Claude usage
        {u?.subscription ? <span class="tag">{u.subscription}</span> : null}
      </h2>
      {quota?.status === 'exhausted' ? (
        <p class="error">
          {quota.reason === 'extra_usage' ? 'Stopped before using extra paid usage.' : 'Plan limit reached: prompting is paused.'} {until(quota.resetsAt)}
        </p>
      ) : null}
      {u?.available && u.windows.length ? (
        <div class="usage">
          {u.windows.map((w) => (
            <div class="usage-row">
              <div class="usage-head">
                <span>{w.label}</span>
                <span class="muted small">
                  {w.usedPercent}% used{w.resetsAt ? ` · ${until(w.resetsAt)}` : ''}
                </span>
              </div>
              <div class="usage-bar">
                <div class={`usage-fill ${w.usedPercent >= 90 ? 'crit' : w.usedPercent >= 75 ? 'warn' : ''}`} style={{ width: `${w.usedPercent}%` }} />
              </div>
            </div>
          ))}
        </div>
      ) : (
        <p class="muted">{loading ? 'Reading usage…' : u?.error ? `Usage unavailable: ${u.error}` : 'Usage unavailable (Claude Code not signed in, or no subscription).'}</p>
      )}
      <div class="actions">
        <Btn onClick={() => load(true)} disabled={loading}>
          {loading ? 'Refreshing…' : 'Refresh'}
        </Btn>
        {u?.fetchedAt ? (
          <span class="muted small">
            Updated {ago(u.fetchedAt)}
            {u.stale ? ' (some numbers kept from an earlier read)' : ''}
            {u.extraUsageEnabled != null ? ` · extra usage ${u.extraUsageEnabled ? 'on' : 'off'}` : ''}
          </span>
        ) : null}
      </div>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// logs

const MAX_LINES = 2000;

function LogsView() {
  const [lines, setLines] = useState<string[]>([]);
  const [filter, setFilter] = useState('');
  const [follow, setFollow] = useState(true);
  const [copied, setCopied] = useState(false);
  const box = useRef<HTMLPreElement>(null);
  useEffect(() => {
    void rift.readLog(MAX_LINES).then((t) => setLines(t.split('\n')));
    return rift.onLogLines((t) => setLines((prev) => [...prev, ...t.replace(/\n$/, '').split('\n')].slice(-MAX_LINES)));
  }, []);
  useEffect(() => {
    if (follow && box.current) box.current.scrollTop = box.current.scrollHeight;
  }, [lines, follow, filter]);
  const shown = useMemo(() => (filter ? lines.filter((l) => l.toLowerCase().includes(filter.toLowerCase())) : lines), [lines, filter]);
  return (
    <div class="page logs-page">
      <header class="page-head">
        <div>
          <h1>Agent log</h1>
        </div>
        <div class="actions">
          <input class="input" placeholder="Filter" value={filter} onInput={(e) => setFilter((e.target as HTMLInputElement).value)} />
          <label class="check-label">
            <input type="checkbox" checked={follow} onChange={(e) => setFollow((e.target as HTMLInputElement).checked)} /> Follow
          </label>
          <Btn onClick={() => rift.openLogFolder()}>Open folder</Btn>
          <Btn
            kind="primary"
            onClick={async () => {
              await rift.copy(await rift.diagnostics());
              setCopied(true);
              setTimeout(() => setCopied(false), 2000);
            }}
          >
            {copied ? 'Copied ✓' : 'Copy diagnostics'}
          </Btn>
        </div>
      </header>
      <pre class="log" ref={box}>
        {shown.map((l) => (
          <div class={/error|failed|exited|✗/i.test(l) ? 'log-err' : /warn/i.test(l) ? 'log-warn' : ''}>{l || ' '}</div>
        ))}
      </pre>
      <p class="muted small">Diagnostics include the setup checks with the commands Rift ran, the last preview checks and recent log lines. Your home folder and pairing codes are hidden.</p>
    </div>
  );
}

// ---------------------------------------------------------------------------------------------
// settings

function SettingsView({ app }: { app: AppInfo }) {
  const [s, setS] = useState<Settings>();
  const [u, setU] = useState<UpdateState>();
  useEffect(() => {
    void rift.settings().then(setS);
    void rift.update().then(setU);
    return rift.onUpdate(setU);
  }, []);
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Settings</h1>
        </div>
      </header>
      <section class="card">
        <h2>General</h2>
        <label class="check-label">
          <input type="checkbox" checked={!!s?.launchAtLogin} onChange={async (e) => setS(await rift.setSettings({ launchAtLogin: (e.target as HTMLInputElement).checked }))} /> Open Rift in the {app.platform === 'darwin' ? 'menu bar' : 'system tray'} when I log in
        </label>
        <p class="muted small">The agent itself always starts at login, whether or not this app is open.</p>
      </section>
      <section class="card">
        <h2>Updates</h2>
        <p>Rift {app.version}</p>
        <UpdateLine u={u} />
        <div class="actions">
          {u?.state === 'ready' ? (
            <Btn kind="primary" onClick={() => rift.installUpdate()}>
              Restart to update
            </Btn>
          ) : u?.state !== 'disabled' ? (
            <Btn onClick={async () => setU(await rift.checkForUpdates())}>Check for updates</Btn>
          ) : null}
        </div>
      </section>
    </div>
  );
}

function UpdateLine({ u }: { u?: UpdateState }) {
  if (!u) return null;
  switch (u.state) {
    case 'disabled':
      return <p class="muted">Automatic updates are off: {u.reason}.</p>;
    case 'checking':
      return <p class="muted">Checking…</p>;
    case 'none':
      return <p class="muted">You have the latest version.</p>;
    case 'available':
    case 'downloading':
      return (
        <p class="muted">
          Downloading {u.version}
          {u.state === 'downloading' && u.percent != null ? ` (${u.percent}%)` : ''}…
        </p>
      );
    case 'ready':
      return <p>Version {u.version} is ready. It installs when you restart Rift; the agent asks before it restarts.</p>;
    case 'error':
      return <p class="error">Update failed: {u.message}</p>;
    default:
      return null;
  }
}

// ---------------------------------------------------------------------------------------------
// shell

function App() {
  const [app, setApp] = useState<AppInfo>();
  const agent = useAgent();
  const st = useSteps();
  const [view, setView] = useState<View>('setup');
  const [chosen, setChosen] = useState(false);
  useEffect(() => {
    void rift.app().then(setApp);
    void st.run(false);
    return rift.onNavigate((v) => {
      setChosen(true);
      setView(v as View);
    });
  }, []);
  // Open on the dashboard once everything required is done (unless the user picked a view).
  const required = ['tailscale.installed', 'tailscale.running', 'tailscale.serve', 'https'];
  const setupDone = agent?.state === 'running' && required.every((id) => done(st.steps.get(id)));
  useEffect(() => {
    if (!chosen && setupDone) setView('dashboard');
  }, [setupDone]);
  const go = (v: View) => {
    setChosen(true);
    setView(v);
  };
  if (!app) return null;
  const nav: Array<[View, string]> = [
    ['dashboard', 'Overview'],
    ['setup', 'Setup'],
    ['chats', 'Chats'],
    ['phone', 'Phones'],
    ['preview', 'Previews'],
    ['logs', 'Logs'],
    ['settings', 'Settings'],
  ];
  return (
    <div class={`shell platform-${app.platform}`}>
      <nav class="side">
        <div class="brand">
          <Orbit size={30} live={agent?.state === 'running'} />
          <span>Rift</span>
        </div>
        {nav.map(([v, label]) => (
          <button class={`nav ${view === v ? 'on' : ''}`} onClick={() => go(v)}>
            <NavIcon v={v} />
            <span class="nav-label">{label}</span>
            {v === 'setup' && !setupDone ? <span class="badge">!</span> : null}
          </button>
        ))}
        <div class="side-foot">
          <StatusDot status={agent?.state === 'running' ? 'ok' : agent?.state === 'starting' || agent?.state === 'stopping' ? 'waiting' : 'action'} />
          <span>{agent?.state === 'running' ? `Agent ${agent.version}` : `Agent ${agent?.state ?? '…'}`}</span>
        </div>
      </nav>
      <main class="main">
        {view === 'setup' ? <SetupView app={app} agent={agent} st={st} go={go} /> : null}
        {view === 'dashboard' ? <Dashboard agent={agent} st={st} go={go} /> : null}
        {view === 'chats' ? <ChatsView app={app} /> : null}
        {view === 'phone' ? <PhoneView /> : null}
        {view === 'preview' ? <PreviewView app={app} st={st} /> : null}
        {view === 'logs' ? <LogsView /> : null}
        {view === 'settings' ? <SettingsView app={app} /> : null}
      </main>
    </div>
  );
}

render(<App />, document.getElementById('app')!);
