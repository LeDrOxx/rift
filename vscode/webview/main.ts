import { marked } from 'marked';
import DOMPurify from 'dompurify';

declare function acquireVsCodeApi(): { postMessage(m: unknown): void };
const host = acquireVsCodeApi();

// ---------------------------------------------------------------------------------------------
// bridge to the extension host (RPC to the Rift agent)

let rpcId = 0;
const waiting = new Map<number, { resolve: (v: any) => void; reject: (e: any) => void }>();
function rpc<T = any>(method: string, params: Record<string, unknown> = {}): Promise<T> {
  const id = ++rpcId;
  host.postMessage({ t: 'rpc', id, method, params });
  return new Promise((resolve, reject) => waiting.set(id, { resolve, reject }));
}
const notify = (text: string, level: 'info' | 'error' = 'error') => host.postMessage({ t: 'notify', level, text });

// ---------------------------------------------------------------------------------------------
// state

type Kind = 'user' | 'assistant' | 'tool' | 'permission' | 'question' | 'result' | 'changes' | 'error';
interface Item {
  kind: Kind;
  id?: string;
  text: string;
  data: any;
  output?: string;
  isError?: boolean;
  done?: boolean;
  resolution?: string;
  streaming?: boolean;
  el?: HTMLElement;
}

const S = {
  project: undefined as string | undefined,
  projectName: '',
  conn: 'connecting',
  connError: undefined as string | undefined,
  sessionId: undefined as string | undefined,
  title: '' as string,
  sessionState: 'idle',
  items: [] as Item[],
  byId: new Map<string, Item>(),
  streaming: undefined as Item | undefined,
  quota: { status: 'ok' } as any,
  slash: [] as string[],
  loading: false,
  followHint: undefined as { sessionId: string } | undefined,
};

// ---------------------------------------------------------------------------------------------
// DOM skeleton

const app = document.getElementById('app')!;
app.innerHTML = `
  <div class="banner" id="conn"></div>
  <div class="banner warn" id="quota"></div>
  <div class="banner info" id="follow"></div>
  <div class="header"><span class="title" id="title"></span><span class="state" id="state"></span></div>
  <div class="messages" id="messages"></div>
  <div class="composer">
    <div class="slash" id="slash"></div>
    <textarea id="input" rows="1" placeholder="Ask Claude… (Enter to send, Shift+Enter for a new line)"></textarea>
    <div class="row">
      <span class="hint" id="hint"></span>
      <button class="secondary" id="stop" title="Stop">Stop</button>
      <button id="send" title="Send">Send</button>
    </div>
  </div>`;
const $ = (id: string) => document.getElementById(id)!;
const messages = $('messages');
const input = $('input') as HTMLTextAreaElement;

function el<K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string, text?: string): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}

function md(text: string): string {
  return DOMPurify.sanitize(marked.parse(text, { async: false, gfm: true, breaks: false }) as string);
}

// ---------------------------------------------------------------------------------------------
// rendering

function nearBottom(): boolean {
  return messages.scrollHeight - messages.scrollTop - messages.clientHeight < 80;
}

function scrollToBottom(force = false): void {
  if (force || nearBottom()) requestAnimationFrame(() => (messages.scrollTop = messages.scrollHeight));
}

function renderChrome(): void {
  const conn = $('conn');
  conn.style.display = S.conn === 'connected' ? 'none' : 'block';
  conn.textContent = S.conn === 'connecting' ? 'Connecting to the Rift agent…' : `Offline — ${S.connError ?? 'retrying…'}`;

  const q = $('quota');
  if (S.quota.status === 'ok') q.style.display = 'none';
  else {
    q.style.display = 'block';
    const reset = S.quota.resetsAt ? ` · resets ${new Date(S.quota.resetsAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` : '';
    q.textContent = S.quota.status === 'exhausted'
      ? `${S.quota.reason === 'extra_usage' ? 'Plan quota used up — stopped before extra paid usage' : 'Claude quota reached — prompting paused'}${reset}`
      : `Claude quota running low${S.quota.utilization ? ` · ${Math.round(S.quota.utilization)}% used` : ''}${reset}`;
  }

  const f = $('follow');
  if (S.followHint) {
    f.style.display = 'block';
    f.innerHTML = '';
    f.append('Your iPhone switched to another session. ');
    const b = el('a', 'link', 'Follow');
    b.onclick = () => openSession({ id: S.followHint!.sessionId });
    f.append(b);
  } else f.style.display = 'none';

  $('title').textContent = S.project ? `${S.projectName}${S.title ? ' — ' + S.title : ''}` : 'Open a folder to use Rift';
  const busy = isBusy();
  $('state').textContent = S.sessionState === 'waiting' ? 'waiting for you' : busy ? 'working…' : '';
  $('state').className = `state ${busy ? 'busy' : ''}`;
  ($('stop') as HTMLButtonElement).style.display = busy ? '' : 'none';
  const blocked = S.quota.status === 'exhausted' || S.conn !== 'connected' || !S.sessionId;
  input.disabled = blocked;
  ($('send') as HTMLButtonElement).disabled = blocked;
  $('hint').textContent = S.quota.status === 'exhausted' ? 'Quota reached' : '';
}

const isBusy = () => ['running', 'waiting', 'starting'].includes(S.sessionState);

function renderItem(it: Item): HTMLElement {
  const old = it.el;
  const e = buildItem(it);
  it.el = e;
  if (old && old.parentElement) old.replaceWith(e);
  else messages.append(e);
  return e;
}

function buildItem(it: Item): HTMLElement {
  switch (it.kind) {
    case 'user':
      return el('div', 'msg user', it.text);
    case 'assistant': {
      const d = el('div', `msg assistant${it.streaming ? ' streaming' : ''}`);
      d.innerHTML = md(it.text);
      linkify(d);
      return d;
    }
    case 'tool':
      return toolCard(it);
    case 'permission':
      return permissionCard(it);
    case 'question':
      return questionCard(it);
    case 'result': {
      const d = el('div', `turn ${it.data.isError ? 'error' : ''}`);
      d.textContent = it.data.isError ? `Stopped: ${it.data.error ?? it.data.subtype}` : `Done in ${Math.round((it.data.durationMs ?? 0) / 1000)}s`;
      return d;
    }
    case 'changes': {
      const files: any[] = it.data.files ?? [];
      const d = el('div', 'card changes');
      d.append(el('div', 'card-title', `${files.length} file${files.length === 1 ? '' : 's'} changed in this prompt`));
      for (const f of files) {
        const row = el('a', 'file');
        row.innerHTML = '';
        row.append(el('span', `st st-${f.status === '?' ? 'A' : f.status}`, f.status === '?' ? 'A' : f.status), el('span', 'path', f.path));
        if (f.added != null) row.append(el('span', 'add', `+${f.added}`));
        if (f.removed) row.append(el('span', 'del', `−${f.removed}`));
        row.onclick = () => host.postMessage({ t: 'openChange', path: f.path });
        d.append(row);
      }
      return d;
    }
    case 'error':
      return el('div', 'msg error', it.text);
  }
}

/** Relative file paths in markdown links open in the editor. */
function linkify(root: HTMLElement): void {
  root.querySelectorAll('a').forEach((a) => {
    a.addEventListener('click', (e) => {
      const href = a.getAttribute('href') ?? '';
      if (/^https?:/.test(href)) return; // webview hands http(s) links to VS Code
      e.preventDefault();
      host.postMessage({ t: 'openFile', path: href.replace(/^file:\/\//, '').replace(/#.*$/, '') });
    });
  });
}

function toolSummary(name: string, input: any): string {
  const s = (k: string) => String(input?.[k] ?? '');
  switch (name) {
    case 'Bash': return s('command');
    case 'Edit': case 'MultiEdit': case 'Write': case 'Read': case 'NotebookEdit': return s('file_path');
    case 'Grep': return s('pattern') + (input?.path ? `  in ${s('path')}` : '');
    case 'Glob': return s('pattern');
    case 'WebFetch': return s('url');
    case 'WebSearch': return s('query');
    case 'Task': case 'Agent': return s('description');
    case 'TodoWrite': return `${(input?.todos ?? []).length} todos`;
    default: return name.startsWith('mcp__') ? name.split('__').slice(1).join(' › ') : '';
  }
}

function toolCard(it: Item): HTMLElement {
  const d = el('details', `card tool${it.isError ? ' error' : ''}`);
  const sum = el('summary');
  const name = it.text.startsWith('mcp__') ? 'Rift' : it.text;
  sum.append(el('span', 'tool-name', name), el('span', 'tool-sum', toolSummary(it.text, it.data)));
  if (!it.done) sum.append(el('span', 'spinner'));
  const path = it.data?.file_path;
  if (path) {
    const open = el('a', 'link small', 'open');
    open.onclick = (e) => {
      e.preventDefault();
      host.postMessage({ t: it.text === 'Read' ? 'openFile' : 'openChange', path });
    };
    sum.append(open);
  }
  d.append(sum);
  if (it.text === 'TodoWrite' && Array.isArray(it.data?.todos)) {
    const ul = el('ul', 'todos');
    for (const t of it.data.todos) ul.append(el('li', `todo ${t.status}`, t.content));
    d.open = true;
    d.append(ul);
  } else if (it.text === 'Edit' && it.data?.old_string !== undefined) {
    const pre = el('pre', 'diff');
    for (const l of String(it.data.old_string).split('\n')) pre.append(el('div', 'del', `- ${l}`));
    for (const l of String(it.data.new_string ?? '').split('\n')) pre.append(el('div', 'add', `+ ${l}`));
    d.append(pre);
  } else {
    d.append(el('pre', 'mono', JSON.stringify(it.data, null, 2)));
  }
  if (it.output) d.append(el('pre', `mono out${it.isError ? ' error' : ''}`, it.output));
  return d;
}

function permissionCard(it: Item): HTMLElement {
  const d = it.data;
  const isPlan = d.kind === 'plan';
  const c = el('div', `card permission${it.resolution ? ' resolved' : ''}`);
  const head = el('div', 'card-title', isPlan ? 'Plan ready for review' : `Allow ${it.text.startsWith('mcp__') ? toolSummary(it.text, {}) : it.text}?`);
  if (it.resolution) head.append(el('span', `badge ${it.resolution === 'deny' ? 'deny' : 'allow'}`, it.resolution === 'deny' ? 'Denied' : 'Allowed'));
  c.append(head);
  if (isPlan) {
    const p = el('div', 'plan');
    p.innerHTML = md(String(d.input?.plan ?? ''));
    c.append(p);
  } else {
    c.append(el('pre', 'mono', toolSummary(it.text, d.input) || JSON.stringify(d.input, null, 2)));
    if (d.decisionReason) c.append(el('div', 'dim', d.decisionReason));
  }
  if (!it.resolution) {
    const row = el('div', 'actions');
    const respond = async (decision: string, message?: string) => {
      row.querySelectorAll('button').forEach((b) => ((b as HTMLButtonElement).disabled = true));
      try {
        await rpc('permission.respond', { sessionId: S.sessionId, id: it.id, decision, message });
        it.resolution = decision === 'deny' ? 'deny' : 'allow';
        renderItem(it);
      } catch (e: any) {
        notify(e.message);
        row.querySelectorAll('button').forEach((b) => ((b as HTMLButtonElement).disabled = false));
      }
    };
    if (isPlan) {
      const fb = el('textarea', 'feedback') as HTMLTextAreaElement;
      fb.placeholder = 'What should change? (for Revise)';
      c.append(fb);
      row.append(button('Revise', 'secondary', () => respond('deny', fb.value.trim() || 'Please revise the plan.')), button('Approve', '', () => respond('allow')));
    } else {
      row.append(button('Deny', 'secondary', () => respond('deny')));
      if (d.canAlways) row.append(button('Always allow', 'secondary', () => respond('always')));
      row.append(button('Allow', '', () => respond('allow')));
    }
    c.append(row);
  }
  return c;
}

function questionCard(it: Item): HTMLElement {
  const qs: any[] = it.data.questions ?? [];
  const c = el('div', `card question${it.resolution ? ' resolved' : ''}`);
  const chosen = new Map<string, Set<string>>();
  const others = new Map<string, HTMLInputElement>();
  for (const q of qs) {
    c.append(el('div', 'q-header', String(q.header ?? '').toUpperCase()), el('div', 'card-title', q.question));
    if (it.resolution) {
      c.append(el('div', 'answer', `→ ${it.data.answers?.[q.question] ?? ''}`));
      continue;
    }
    const opts = el('div', 'options');
    for (const o of q.options ?? []) {
      const b = button(o.label, 'option', () => {
        const set = chosen.get(q.question) ?? new Set<string>();
        if (!q.multiSelect) {
          set.clear();
          opts.querySelectorAll('button').forEach((x) => x.classList.remove('on'));
        }
        if (set.has(o.label)) {
          set.delete(o.label);
          b.classList.remove('on');
        } else {
          set.add(o.label);
          b.classList.add('on');
        }
        chosen.set(q.question, set);
      });
      b.title = o.description ?? '';
      opts.append(b);
    }
    const other = el('input', 'other') as HTMLInputElement;
    other.placeholder = 'Other…';
    others.set(q.question, other);
    c.append(opts, other);
  }
  if (!it.resolution) {
    const row = el('div', 'actions');
    row.append(button('Answer', '', async () => {
      const answers: Record<string, string> = {};
      for (const q of qs) answers[q.question] = others.get(q.question)!.value.trim() || [...(chosen.get(q.question) ?? [])].join(', ');
      try {
        await rpc('question.answer', { sessionId: S.sessionId, id: it.id, answers });
        it.resolution = 'allow';
        it.data = { ...it.data, answers };
        renderItem(it);
      } catch (e: any) {
        notify(e.message);
      }
    }));
    c.append(row);
  }
  return c;
}

function button(label: string, cls: string, onClick: () => void): HTMLButtonElement {
  const b = el('button', cls, label);
  b.onclick = onClick;
  return b;
}

// ---------------------------------------------------------------------------------------------
// chat model (same rules as the iPhone app's ChatController)

function add(it: Item): void {
  if (it.id) {
    if (S.byId.has(it.id)) return;
    S.byId.set(it.id, it);
  }
  S.items.push(it);
  renderItem(it);
}

function apply(ev: any): void {
  const d = ev.data ?? {};
  switch (ev.type) {
    case 'session.state':
      S.sessionState = d.state;
      if (d.state === 'idle' && S.streaming) {
        S.streaming.streaming = false;
        renderItem(S.streaming);
        S.streaming = undefined;
      }
      break;
    case 'session.init':
      S.slash = d.slashCommands ?? [];
      break;
    case 'user.message':
      add({ kind: 'user', text: d.text ?? '', data: {} });
      scrollToBottom(true);
      break;
    case 'assistant.delta':
      if (!S.streaming) {
        S.streaming = { kind: 'assistant', text: '', data: {}, streaming: true };
        S.items.push(S.streaming);
      }
      S.streaming.text += d.text ?? '';
      renderItem(S.streaming);
      break;
    case 'assistant.message':
      if (d.subagent) break;
      if (S.streaming) {
        S.streaming.text = d.text ?? '';
        S.streaming.streaming = false;
        renderItem(S.streaming);
        S.streaming = undefined;
      } else add({ kind: 'assistant', text: d.text ?? '', data: {} });
      break;
    case 'tool.start':
      if (d.subagent) break;
      S.streaming = undefined;
      add({ kind: 'tool', id: d.id, text: d.name ?? 'tool', data: d.input ?? {} });
      break;
    case 'tool.result': {
      const it = S.byId.get(d.id);
      if (it) {
        it.output = d.output;
        it.isError = !!d.isError;
        it.done = true;
        renderItem(it);
      }
      break;
    }
    case 'permission.request':
      add({ kind: 'permission', id: d.id, text: d.toolName ?? '', data: d });
      break;
    case 'question.request':
      add({ kind: 'question', id: d.id, text: '', data: d });
      break;
    case 'permission.resolved': {
      const it = S.byId.get(d.id);
      if (it && !it.resolution) {
        it.resolution = d.behavior;
        renderItem(it);
      }
      break;
    }
    case 'turn.result':
      S.streaming = undefined;
      add({ kind: 'result', text: '', data: d });
      break;
    case 'turn.changes':
      if ((d.files ?? []).length) add({ kind: 'changes', text: '', data: d });
      break;
    case 'session.error':
      add({ kind: 'error', text: d.message ?? 'Error', data: {} });
      break;
  }
  scrollToBottom();
  renderChrome();
}

function resetChat(): void {
  S.items = [];
  S.byId.clear();
  S.streaming = undefined;
  messages.innerHTML = '';
}

/** Loads a session: full conversation from Claude Code's transcript, then pending requests. */
async function loadSession(summary: any): Promise<void> {
  resetChat();
  S.sessionId = summary.id;
  S.title = summary.title ?? '';
  S.sessionState = summary.state ?? 'idle';
  S.followHint = undefined;
  S.loading = true;
  renderChrome();
  try {
    const t: any[] = await rpc('session.transcript', { id: summary.id });
    if (t.length) {
      for (const m of t) {
        if (m.kind === 'tool') add({ kind: 'tool', id: m.id, text: m.name, data: m.input ?? {}, output: m.output, isError: m.isError, done: true });
        else add({ kind: m.kind, text: m.text ?? '', data: {} });
      }
    } else {
      const h: any[] = await rpc('session.history', { id: summary.id, limit: 300 });
      for (const ev of h) apply(ev);
    }
    for (const p of summary.pending ?? []) apply({ type: p.type, data: p });
  } catch (e: any) {
    notify(`Rift: ${e.message}`);
  } finally {
    S.loading = false;
    renderChrome();
    scrollToBottom(true);
  }
}

async function openProject(): Promise<void> {
  if (!S.project || S.conn !== 'connected') return;
  try {
    await rpc('projects.open', { path: S.project });
    const s = await rpc('session.resumeLast', { project: S.project });
    await loadSession(s);
  } catch (e: any) {
    resetChat();
    const msg = e.code === 'FORBIDDEN' ? `${e.message}. Add its parent folder to "allowedRoots" in ~/.rift/config.json.` : e.message;
    add({ kind: 'error', text: msg, data: {} });
  }
}

async function openSession(s: any): Promise<void> {
  try {
    const summary = String(s.id).startsWith('desk:')
      ? await rpc('session.start', { project: S.project, resumeSdkId: s.sdkSessionId })
      : await rpc('session.open', { id: s.id });
    await loadSession({ ...summary, title: s.title ?? summary.title });
  } catch (e: any) {
    notify(e.message);
  }
}

async function newSession(): Promise<void> {
  if (!S.project) return;
  try {
    const s = await rpc('session.start', { project: S.project });
    await loadSession(s);
  } catch (e: any) {
    notify(e.message);
  }
}

async function send(): Promise<void> {
  const text = input.value.trim();
  if (!text || !S.sessionId) return;
  input.value = '';
  autosize();
  try {
    await rpc('session.send', { id: S.sessionId, text });
  } catch (e: any) {
    input.value = text;
    notify(e.message);
  }
}

// ---------------------------------------------------------------------------------------------
// composer

function autosize(): void {
  input.style.height = 'auto';
  input.style.height = `${Math.min(input.scrollHeight, 240)}px`;
}

input.addEventListener('input', () => {
  autosize();
  const t = input.value;
  const box = $('slash');
  box.innerHTML = '';
  if (t.startsWith('/') && !t.includes(' ')) {
    for (const c of S.slash.filter((c) => `/${c}`.startsWith(t)).slice(0, 8)) {
      box.append(button(`/${c}`, 'chip', () => {
        input.value = `/${c} `;
        box.innerHTML = '';
        input.focus();
      }));
    }
  }
});
input.addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
    e.preventDefault();
    void send();
  }
});
$('send').onclick = () => void send();
$('stop').onclick = () => S.sessionId && rpc('session.interrupt', { id: S.sessionId }).catch((e) => notify(e.message));

// ---------------------------------------------------------------------------------------------
// messages from the extension host

window.addEventListener('message', (e) => {
  const m = e.data;
  switch (m.t) {
    case 'rpcResult': {
      const w = waiting.get(m.id);
      if (!w) return;
      waiting.delete(m.id);
      if (m.error) w.reject(Object.assign(new Error(m.error.message), { code: m.error.code, data: m.error.data }));
      else w.resolve(m.result);
      return;
    }
    case 'init': {
      const projectChanged = m.project !== S.project;
      const reconnected = m.state === 'connected' && S.conn !== 'connected';
      S.project = m.project;
      S.projectName = m.projectName ?? '';
      S.conn = m.state;
      S.connError = m.error;
      if (m.hello?.quota) S.quota = m.hello.quota;
      renderChrome();
      if (S.conn === 'connected' && (projectChanged || reconnected || !S.sessionId)) void openProject();
      return;
    }
    case 'event': {
      const ev = m.ev;
      if (ev.type === 'quota.state') {
        S.quota = ev.data;
        renderChrome();
        return;
      }
      if (ev.type === 'session.focus' && ev.project === S.project && ev.data?.sessionId !== S.sessionId) {
        // The iPhone switched sessions: follow automatically when we're idle, else offer.
        if (!isBusy() && !input.value.trim()) void openSession({ id: ev.data.sessionId });
        else {
          S.followHint = { sessionId: ev.data.sessionId };
          renderChrome();
        }
        return;
      }
      if (ev.sessionId && ev.sessionId === S.sessionId) apply(ev);
      return;
    }
    case 'action':
      if (m.name === 'newSession') void newSession();
      if (m.name === 'openSession') void openSession(m.session);
      return;
  }
});

renderChrome();
host.postMessage({ t: 'ready' });
