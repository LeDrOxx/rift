import { marked } from 'marked';
import DOMPurify from 'dompurify';
import * as I from '../../shared/icons';
import { svg } from '../../shared/icons';
import { imagePath, outsidePath } from '../../shared/filePath';
import { htmlMessage, plainMessage } from './plainMessage';
import { activity, workingLine } from './working';

declare function acquireVsCodeApi(): { postMessage(m: unknown): void };
type RiftHostBridge = { postMessage(json: string): void };
/** VS Code gives acquireVsCodeApi(); the JetBrains plugin defines window.riftHost before this script runs. */
const host: { kind: 'vscode' | 'jetbrains'; postMessage(m: unknown): void } = (() => {
  if (typeof acquireVsCodeApi === 'function') {
    const api = acquireVsCodeApi(); // may only be called once
    return { kind: 'vscode' as const, postMessage: (m: unknown) => api.postMessage(m) };
  }
  const queue: string[] = [];
  let waited = 0;
  const bridge = () => (window as unknown as { riftHost?: RiftHostBridge }).riftHost;
  const flush = () => {
    const b = bridge();
    if (b) return void queue.splice(0).forEach((s) => b.postMessage(s));
    if ((waited += 20) < 5000) setTimeout(flush, 20);
  };
  return {
    kind: 'jetbrains' as const,
    postMessage: (m: unknown) => {
      const s = JSON.stringify(m);
      const b = bridge();
      if (b && !queue.length) b.postMessage(s);
      else {
        queue.push(s);
        if (queue.length === 1) flush();
      }
    },
  };
})();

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

const SETUP_HINT = 'Make sure the Rift desktop app is installed, running, and its setup is complete.';

/** Plain-language text for an agent/transport error; codes whose agent message is already specific pass through. */
function friendly(e: any): string {
  const code: string | undefined = e?.code;
  const raw: string = e?.message ?? String(e ?? 'Something went wrong');
  switch (code) {
    case 'OFFLINE':
      return `Can't reach Rift on this computer. ${SETUP_HINT}`;
    case 'DISCONNECTED':
      return 'Lost the connection to Rift. Reconnecting — try again in a moment.';
    case 'TIMEOUT':
      return 'Rift took too long to answer. Try again; if it keeps happening, restart Rift from the desktop app.';
    case 'NO_CLAUDE':
      return "Claude Code isn't installed or signed in on this computer. Finish setup in the Rift desktop app to chat; devices and previews work without it.";
    case 'CLAUDE_FAILED':
      return "Claude Code couldn't start. Open the Rift desktop app and run Setup to check it.";
    case 'UNAUTHENTICATED':
    case 'BAD_TOKEN':
      return host.kind === 'jetbrains'
        ? 'This IDE is no longer paired with Rift. Use Tools › Rift › Re-pair.'
        : 'VS Code is no longer paired with Rift. Run "Rift: Re-pair" from the command palette.';
    case 'PROTOCOL':
      return 'This extension and the Rift desktop app are different versions. Update both to the latest.';
    case 'QUOTA_EXHAUSTED':
      return `Your Claude ${limitName(S.quota.limitType)} is used up — prompting is paused${resetPhrase(S.quota.resetsAt, ' until it resets')}.`;
    case 'SESSION_CLOSED':
      return 'This session has ended. Start a new one or pick one from history.';
    case 'RATE_LIMITED':
      return 'Too many attempts. Wait a minute and try again.';
    case 'NO_CHROME':
      return 'Web previews need Google Chrome. Install it on this computer and try again.';
    case 'INTERNAL':
      return 'Something went wrong inside Rift. Try again; if it keeps happening, restart Rift from the desktop app.';
    default:
      return /not running|ECONNREFUSED|ENOENT|socket hang up/i.test(raw) ? `Rift isn't running on this computer. ${SETUP_HINT}` : raw;
  }
}

/** "5-hour session limit", "weekly limit"… from the SDK's rate-limit type. */
function limitName(t?: string): string {
  switch (t) {
    case 'five_hour':
      return '5-hour session limit';
    case 'seven_day':
      return 'weekly limit';
    case 'seven_day_opus':
      return 'weekly Opus limit';
    case 'seven_day_sonnet':
      return 'weekly Sonnet limit';
    default:
      return 'plan limit';
  }
}

/** " until it resets Mon 9:00 AM (in 3d 4h)" style suffix; empty without a reset time. */
function resetPhrase(at: number | undefined, lead = 'Resets'): string {
  if (!at) return '';
  const left = at - Date.now();
  if (left <= 0) return `${lead} any moment now`;
  const d = new Date(at);
  const time = d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  const sameDay = d.toDateString() === new Date().toDateString();
  const when = sameDay ? time : `${d.toLocaleDateString([], { weekday: 'short' })} ${time}`;
  const mins = Math.ceil(left / 60000);
  const dur = mins >= 1440 ? `${Math.floor(mins / 1440)}d ${Math.floor((mins % 1440) / 60)}h` : mins >= 60 ? `${Math.floor(mins / 60)}h ${mins % 60}m` : `${mins}m`;
  return `${lead} ${when} (in ${dur})`;
}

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
  /** File-editing tools: the change (see `patch` in PROTOCOL.md). */
  patch?: Patch;
  /** Bash: files the command changed (`tool.files`), and how many more weren't sent. */
  files?: Patch[];
  moreFiles?: number;
  /** Images the tool returned: a screenshot, an image file Claude read. */
  shots?: SentAttachment[];
  /** Task/Agent: the subagent's own tool calls (live only), and when the call started/ended. */
  children?: Item[];
  startedAt?: number;
  endedAt?: number;
  el?: HTMLElement;
}

interface Patch {
  path: string;
  added: number;
  removed: number;
  hunks: Array<{ oldStart: number; newStart: number; lines: string[] }>;
  truncated?: boolean;
  created?: boolean;
  deleted?: boolean;
}

const S = {
  project: undefined as string | undefined,
  /** A free chat in the home folder (Rift Desktop): no project, so no projects.open or file search. */
  general: false,
  /** The computer's home folder. */
  home: undefined as string | undefined,
  projectName: '',
  conn: 'connecting',
  connError: undefined as string | undefined,
  sessionId: undefined as string | undefined,
  title: '' as string,
  sessionState: 'idle',
  items: [] as Item[],
  byId: new Map<string, Item>(),
  /** Subagent steps by id → their parent Task/Agent item. */
  childById: new Map<string, { it: Item; parent: Item }>(),
  streaming: undefined as Item | undefined,
  quota: { status: 'ok' } as any,
  /** Claude Code on this computer (`hello.claude`): `missing` / `signed-out` replace the chat with setup steps. */
  claude: undefined as string | undefined,
  slash: [] as string[],
  loading: false,
  followHint: undefined as { sessionId: string } | undefined,
  // composer: model / effort / mode pickers and attachments
  settings: { permissionMode: 'auto' } as Settings,
  /** The user's usual permission mode (agent setting): what a plain "Approve" continues in. */
  defaultMode: 'auto',
  models: [] as ModelInfo[],
  files: [] as Attachment[],
  images: [] as PastedImage[],
  editorFile: undefined as Attachment | undefined,
  /** Path of the editor file whose chip was removed; it stays hidden while that file is focused. */
  editorDismissed: undefined as string | undefined,
  includeEditor: true,
  menu: undefined as undefined | 'mode' | 'model' | 'mention' | 'slash' | 'usage' | 'subagents',
  mention: { items: [] as Attachment[], index: 0, gen: 0 },
  commands: { forSession: undefined as string | undefined, all: [] as Command[], items: [] as Command[], index: 0 },
};

interface Settings { model?: string; activeModel?: string; effort?: string; permissionMode: string }
interface ModelInfo { value: string; resolvedModel?: string; displayName: string; description: string; supportedEffortLevels?: string[] }
interface PastedImage { mediaType: string; data: string; url: string }
interface Command { name: string; description: string; argumentHint: string }
interface Attachment { path: string; dir?: boolean; startLine?: number; endLine?: number }

const MODES = ['default', 'acceptEdits', 'auto', 'plan'] as const;
const MODE_LABEL: Record<string, string> = { default: 'Ask before edits', acceptEdits: 'Edit automatically', auto: 'Auto mode', plan: 'Plan mode' };
const MODE_DESC: Record<string, string> = {
  default: 'Claude asks before editing files or running commands.',
  acceptEdits: 'Claude edits files without asking. Commands still need approval.',
  auto: 'Claude runs actions a safety check approves and pauses for your OK on anything risky.',
  plan: 'Claude explores and proposes a plan without changing anything.',
};
const effortLabel = (e?: string) => (!e ? 'Auto' : e === 'xhigh' ? 'Extra high' : e[0].toUpperCase() + e.slice(1));

// ---------------------------------------------------------------------------------------------
// DOM skeleton

// Icons: IconMCP outline set shared with the phone app and Desktop (shared/icons.ts).
const ICON_SEND = svg(I.arrowUp, 16);
const ICON_JUMP = svg(I.chevronDown, 16);
const ICON_STOP = svg(I.stop, 15);
const ICON_PLUS = svg(I.plus, 16);
// No IconMCP equivalent: a slash in a rounded square (the phone app draws the same glyph), stroked to match.
const ICON_SLASH = '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"><rect x="2.25" y="2.25" width="11.5" height="11.5" rx="2"/><path d="M9.5 4.8 6.5 11.2"/></svg>';
const ICON_BELL = svg(I.bell, 16);
const ICON_BELL_OFF = svg(I.bellOff, 16);
const ICON_FILE = svg(I.file, 15);
const ICON_FOLDER = svg(I.folder, 15);
const ICON_EDIT = svg(I.edit, 14);
const ICON_CHECKBOX = svg(I.checkbox, 15);
const ICON_CHECKBOX_ON = svg(I.checkboxChecked, 15);
const TOOL_ICONS: Record<string, string> = {
  Read: svg(I.eye, 15),
  Search: svg(I.search, 15),
  Edit: svg(I.edit, 15),
  Bash: svg(I.terminal, 15),
  Web: svg(I.globe, 15),
  Other: svg(I.settings, 15),
};

/** Leading icon of a tool row (replaces the status dot); its colour shows the state: running, error or done. */
function toolIcon(tool: string, state: 'run' | 'err' | 'ok'): HTMLElement {
  const key = tool === 'Read' ? 'Read' : tool === 'Grep' || tool === 'Glob' || tool === 'WebSearch' ? 'Search'
    : ['Edit', 'Write', 'MultiEdit', 'NotebookEdit'].includes(tool) ? 'Edit' : tool === 'Bash' ? 'Bash' : tool === 'WebFetch' ? 'Web' : 'Other';
  const s = el('span', `tool-ico ${state}`);
  s.innerHTML = TOOL_ICONS[key];
  return s;
}

/** File type badges: a short label on a coloured tile. The same table is used by the phone app, so both look alike. */
const FILE_BADGES: Record<string, [label: string, bg: string, fg: string]> = {
  dart: ['D', '#0175C2', '#fff'], ts: ['TS', '#3178C6', '#fff'], tsx: ['TS', '#3178C6', '#fff'], mts: ['TS', '#3178C6', '#fff'], cts: ['TS', '#3178C6', '#fff'],
  js: ['JS', '#F7DF1E', '#1b1b1b'], jsx: ['JS', '#F7DF1E', '#1b1b1b'], mjs: ['JS', '#F7DF1E', '#1b1b1b'], cjs: ['JS', '#F7DF1E', '#1b1b1b'],
  json: ['{}', '#CBB43A', '#1b1b1b'], jsonc: ['{}', '#CBB43A', '#1b1b1b'], yaml: ['Y', '#CB171E', '#fff'], yml: ['Y', '#CB171E', '#fff'], toml: ['T', '#9C4221', '#fff'],
  md: ['M', '#519ABA', '#fff'], mdx: ['M', '#519ABA', '#fff'], kt: ['K', '#7F52FF', '#fff'], kts: ['K', '#7F52FF', '#fff'], java: ['J', '#E76F00', '#fff'],
  gradle: ['G', '#3E8E7E', '#fff'], swift: ['S', '#F05138', '#fff'], py: ['Py', '#3776AB', '#fff'], rb: ['Rb', '#CC342D', '#fff'], go: ['Go', '#00ADD8', '#fff'],
  rs: ['Rs', '#CE422B', '#fff'], html: ['<>', '#E34F26', '#fff'], xml: ['<>', '#E37933', '#fff'], plist: ['<>', '#E37933', '#fff'], css: ['#', '#1572B6', '#fff'],
  scss: ['S', '#CD6799', '#fff'], sh: ['>_', '#4EAA25', '#fff'], zsh: ['>_', '#4EAA25', '#fff'], bash: ['>_', '#4EAA25', '#fff'], sql: ['Q', '#D8A05A', '#1b1b1b'],
  lock: ['L', '#7A7A7A', '#fff'], txt: ['T', '#7A7A7A', '#fff'], png: ['▣', '#26A69A', '#fff'], jpg: ['▣', '#26A69A', '#fff'], jpeg: ['▣', '#26A69A', '#fff'],
  gif: ['▣', '#26A69A', '#fff'], webp: ['▣', '#26A69A', '#fff'], svg: ['▣', '#26A69A', '#fff'],
};
function badgeGlyph(name: string, dir: boolean): HTMLElement {
  if (dir) {
    const s = el('span', 'fglyph');
    s.innerHTML = ICON_FOLDER;
    return s;
  }
  const lower = name.toLowerCase();
  const ext = lower.includes('.') ? lower.slice(lower.lastIndexOf('.') + 1) : '';
  const badge = FILE_BADGES[ext] ?? (lower === 'pubspec.lock' ? FILE_BADGES.yaml : undefined);
  if (badge) {
    const s = el('span', 'fbadge', badge[0]);
    s.style.background = badge[1];
    s.style.color = badge[2];
    return s;
  }
  const s = el('span', 'fglyph');
  s.innerHTML = ICON_FILE;
  return s;
}

/**
 * File icons come from the host: in VS Code the user's file icon theme (Seti, Material Icon Theme, ...),
 * in JetBrains the IDE's file type icons. Until one arrives (or if the host has none) the badge shows.
 */
type HostIcon = { kind: 'img'; src: string } | { kind: 'font'; font: string; char: string; color?: string; size?: string } | null;
const hostIcons = new Map<string, HostIcon>();
const iconWanted = new Set<string>();
let iconTimer = 0;
/** Loaded theme fonts → their size (e.g. Seti asks for 150%). */
const iconFonts = new Map<string, string | undefined>();

function requestIcon(key: string): void {
  iconWanted.add(key);
  if (!iconTimer) {
    iconTimer = window.setTimeout(() => {
      iconTimer = 0;
      const names = [...iconWanted].filter((n) => !hostIcons.has(n));
      iconWanted.clear();
      if (names.length) host.postMessage({ t: 'fileIcons', names });
    }, 30);
  }
}

function paintIcon(slot: HTMLElement): void {
  const key = slot.dataset.icon!;
  const ic = hostIcons.get(key);
  const dir = key.endsWith('/');
  const name = dir ? key.slice(0, -1) : key;
  slot.replaceChildren();
  slot.className = 'ficon';
  if (ic?.kind === 'img') {
    const img = el('img');
    img.src = ic.src;
    img.alt = '';
    slot.append(img);
  } else if (ic?.kind === 'font' && iconFonts.has(ic.font)) {
    const g = el('span', 'fontglyph', ic.char);
    g.style.fontFamily = `"rift-icons-${ic.font}"`;
    if (ic.color) g.style.color = ic.color;
    const size = ic.size ?? iconFonts.get(ic.font);
    if (size) g.style.fontSize = size;
    slot.append(g);
  } else {
    slot.append(badgeGlyph(name, dir));
  }
}

/** Icon for a file (or folder, dir = true) name. */
function fileGlyph(name: string, dir = false): HTMLElement {
  const slot = el('span', 'ficon');
  slot.dataset.icon = dir ? `${name}/` : name;
  paintIcon(slot);
  if (!hostIcons.has(slot.dataset.icon)) requestIcon(slot.dataset.icon);
  return slot;
}

function onFileIcons(m: { icons?: Record<string, HostIcon>; fonts?: { id: string; data: string; format?: string; weight?: string; style?: string; size?: string }[] }): void {
  const loads: Promise<unknown>[] = [];
  for (const f of m.fonts ?? []) {
    if (iconFonts.has(f.id)) continue;
    const bytes = Uint8Array.from(atob(f.data), (c) => c.charCodeAt(0));
    const face = new FontFace(`rift-icons-${f.id}`, bytes.buffer, { weight: f.weight ?? 'normal', style: f.style ?? 'normal' });
    loads.push(face.load().then((ff) => { document.fonts.add(ff); iconFonts.set(f.id, f.size); }, () => {}));
  }
  for (const [k, v] of Object.entries(m.icons ?? {})) hostIcons.set(k, v);
  void Promise.all(loads).then(() => {
    document.querySelectorAll<HTMLElement>('.ficon[data-icon]').forEach((slot) => {
      if (slot.dataset.icon! in (m.icons ?? {}) || loads.length) paintIcon(slot);
    });
  });
}

function onFileIconsReset(): void {
  hostIcons.clear();
  document.querySelectorAll<HTMLElement>('.ficon[data-icon]').forEach((slot) => {
    paintIcon(slot);
    requestIcon(slot.dataset.icon!);
  });
}

const baseName = (p: string): string => p.split(/[\\/]/).filter(Boolean).pop() ?? p;

/** Claude Code's mark, shown before each of Claude's messages. */
const ICON_CLAUDE = '<svg viewBox="0 0 24 24" width="16" height="16" aria-label="Claude"><path fill="#D97757" fill-rule="evenodd" clip-rule="evenodd" d="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"/></svg>';
const MODE_ICON: Record<string, string> = {
  default: svg(I.handStop, 16),
  acceptEdits: svg(I.shield, 16),
  auto: svg(I.bolt, 16),
  plan: svg(I.map, 16),
};

const app = document.getElementById('app')!;
app.innerHTML = `
  <div class="banner" id="conn"></div>
  <div class="banner quota" id="quota"></div>
  <div class="banner info" id="follow"></div>
  <div class="header"><span class="title" id="title"></span></div>
  <div class="stage">
    <div class="messages" id="messages"></div>
    <div class="welcome" id="welcome"></div>
    <button class="jump" id="jump" title="Jump to latest"><span>Scroll to bottom</span>${ICON_JUMP}</button>
  </div>
  <div class="subagents" id="subagents"></div>
  <div class="working" id="working" aria-hidden="true"></div>
  <div class="composer" id="composer">
    <div class="menu" id="menu"></div>
    <div class="box">
      <div class="attachments" id="attachments"></div>
      <textarea id="input" rows="1" placeholder="Ask Claude…  @ to attach files, / for commands"></textarea>
      <div class="toolbar">
        <button class="tb icon" id="attachBtn" title="Attach files">${ICON_PLUS}</button>
        <button class="tb icon" id="slashBtn" title="Slash commands">${ICON_SLASH}</button>
        <button class="tb hidden" id="usageBtn"></button>
        <button class="pill" id="modelBtn" title="Model and effort"></button>
        <span class="spacer"></span>
        <button class="tb icon" id="muteBtn"></button>
        <button class="tb" id="modeBtn" title="Mode (Shift+Tab to cycle)"></button>
        <button class="sq stop" id="stop" title="Stop">${ICON_STOP}</button>
        <button class="sq send" id="send" title="Send (Enter)">${ICON_SEND}</button>
      </div>
    </div>
    <div class="hint" id="hint"></div>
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

// Images that are files on the computer (`![](/tmp/shot.png)`) come from the agent: see showImages.
DOMPurify.addHook('beforeSanitizeAttributes', (n) => {
  if (n.nodeName !== 'IMG') return;
  const src = n.getAttribute('src') ?? '';
  if (!src || /^(?:https?|data):/i.test(src)) return;
  n.setAttribute('data-image', imagePath(src));
  n.removeAttribute('src');
});

function md(text: string): string {
  return DOMPurify.sanitize(marked.parse(text, { async: false, gfm: true, breaks: false }) as string);
}

// ---------------------------------------------------------------------------------------------
// rendering

function nearBottom(): boolean {
  return messages.scrollHeight - messages.scrollTop - messages.clientHeight < 80;
}

/**
 * Whether the chat follows new content. Decided by the user's own scrolling, not by measuring
 * after content is added: a tall reply or tool card lands >80px below the fold and would
 * otherwise look like the user scrolled away.
 */
let stick = true;
let scrollQueued = false;

function scrollToBottom(force = false): void {
  if (force) stick = true;
  if (!stick || scrollQueued) return;
  scrollQueued = true;
  requestAnimationFrame(() => {
    scrollQueued = false;
    if (stick) messages.scrollTop = messages.scrollHeight;
    updateJump();
  });
}

function updateJump(): void {
  $('jump').classList.toggle('on', !nearBottom() && S.items.length > 0);
}
// The browser fires scroll events on its own too (scroll anchoring, clamping when content shrinks),
// so only user input may release the chat. Reaching the bottom again always re-attaches it.
let userScrollUntil = 0;
const markUserScroll = (): void => { userScrollUntil = performance.now() + 600; };
messages.addEventListener('scroll', () => {
  if (nearBottom()) stick = true;
  else if (performance.now() < userScrollUntil) stick = false;
  updateJump();
}, { passive: true });
// Scrolling up releases the chat immediately, even within the 80px "near bottom" band.
messages.addEventListener('wheel', (e) => { markUserScroll(); if (e.deltaY < 0) stick = false; }, { passive: true });
messages.addEventListener('touchmove', markUserScroll, { passive: true });
messages.addEventListener('pointerdown', markUserScroll, { passive: true }); // scrollbar drag
messages.addEventListener('keydown', markUserScroll);
// Streaming text, markdown, images and expanding cards grow the list without new items.
new MutationObserver(() => scrollToBottom()).observe(messages, { childList: true, subtree: true, characterData: true });
new ResizeObserver(() => scrollToBottom()).observe(messages);

// ---- empty chat: what Rift can do, with starter prompts

const STARTERS: { icon: string; title: string; detail: string; prompt: string }[] = [
  { icon: I.map, title: 'Tour this project', detail: 'What it does and where things live', prompt: 'Give me a quick tour of this project' },
  { icon: I.gitDiff, title: 'Review my changes', detail: 'A second look before you commit', prompt: 'Review my uncommitted changes' },
  { icon: I.wrench, title: 'Hunt a bug', detail: 'Find and fix one in the open file', prompt: 'Find and fix a bug in the file I have open' },
];

/** The Rift logo as a small living system: the orbits draw themselves in, then the moons circle the core. */
const ORBIT = `
  <div class="stars"></div><div class="glow"></div>
  <svg class="orbit outer" viewBox="0 0 39.6 39.6"><path class="ring" pathLength="1" d="M13.714,3.075A17.8,17.8,0,1,1,3.075,13.714"/><circle class="moon" cx="7.2" cy="7.2" r="1.63"/></svg>
  <svg class="orbit inner" viewBox="0 0 39.6 39.6"><path class="ring" pathLength="1" d="M20.771,30.885A11.125,11.125,0,1,1,30.885,20.771"/><circle class="moon" cx="27.67" cy="27.67" r="1.63"/></svg>
  <svg class="core" viewBox="0 0 39.6 39.6"><circle class="ripple" cx="19.8" cy="19.8" r="4.45"/><circle class="sun" cx="19.8" cy="19.8" r="4.45"/></svg>`;

const calm = matchMedia('(prefers-reduced-motion: reduce)');

/** The welcome's changing part, below the logo. The logo stays put, so its intro doesn't restart. */
function welcomeBody(): HTMLElement {
  const w = $('welcome');
  if (!w.firstChild) {
    const hero = el('div', 'hero');
    hero.setAttribute('aria-hidden', 'true');
    hero.innerHTML = ORBIT;
    hero.onclick = () => {
      hero.classList.remove('ping');
      void hero.offsetWidth; // restarts the ripple
      hero.classList.add('ping');
      spin(9);
    };
    w.append(hero);
    // The system leans gently towards the pointer.
    w.addEventListener('pointermove', (e) => {
      if (calm.matches) return;
      const r = hero.getBoundingClientRect();
      const lean = (d: number, size: number) => Math.max(-1, Math.min(1, d / size)) * 14;
      hero.style.setProperty('--ry', `${lean(e.clientX - r.left - r.width / 2, w.clientWidth / 2)}deg`);
      hero.style.setProperty('--rx', `${-lean(e.clientY - r.top - r.height / 2, w.clientHeight / 2)}deg`);
    });
    w.addEventListener('pointerleave', () => {
      hero.style.setProperty('--rx', '0deg');
      hero.style.setProperty('--ry', '0deg');
    });
  }
  w.querySelector('.wbody')?.remove();
  const body = el('div', 'wbody');
  w.append(body);
  return body;
}

let orbitRate = 1;
let orbitFrame = 0;
/** Speeds the moons up, then lets them glide back to their usual pace. */
function spin(rate: number): void {
  if (calm.matches || !$('welcome').classList.contains('on')) return;
  orbitRate = Math.max(orbitRate, rate);
  if (orbitFrame) return;
  const step = () => {
    orbitRate = 1 + (orbitRate - 1) * 0.97;
    const done = orbitRate < 1.02;
    if (done) orbitRate = 1;
    for (const o of $('welcome').querySelectorAll('.orbit')) for (const a of o.getAnimations()) a.playbackRate = orbitRate;
    orbitFrame = done ? 0 : requestAnimationFrame(step);
  };
  orbitFrame = requestAnimationFrame(step);
}

function greeting(): string {
  const h = new Date().getHours();
  return h < 5 ? 'Up late?' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
}

function starter(icon: string, title: string, detail: string, run: () => void): HTMLButtonElement {
  const b = el('button', 'starter');
  const ic = el('span', 'sicon');
  ic.innerHTML = svg(icon, 16);
  const t = el('span', 'stext');
  t.append(el('span', 'stitle', title));
  if (detail) t.append(el('span', 'sdetail', detail));
  b.append(ic, t);
  b.onclick = run;
  return b;
}

function claudeProblem(): 'missing' | 'signed-out' | undefined {
  return S.claude === 'missing' || S.claude === 'signed-out' ? S.claude : undefined;
}

/** Replaces the chat when Claude Code isn't installed or signed in: what to do, with buttons. */
function renderNoClaude(): boolean {
  const w = $('welcome');
  const problem = S.conn === 'connected' ? claudeProblem() : undefined;
  $('composer').style.display = problem ? 'none' : '';
  if (!problem) {
    if (w.dataset.claude) {
      delete w.dataset.claude;
      delete w.dataset.view;
    }
    return false;
  }
  w.classList.add('on');
  if (w.dataset.claude === problem) return true;
  w.dataset.claude = problem;
  delete w.dataset.view;
  const body = welcomeBody();
  const missing = problem === 'missing';
  body.append(el('div', 'wtitle', missing ? 'Claude Code isn\'t installed' : 'Sign in to Claude Code'));
  body.append(
    el(
      'div',
      'wtext',
      missing
        ? 'Rift chats through your own Claude Code and Claude subscription. Install it on this computer, then sign in.'
        : 'Claude Code is installed but not signed in to a Claude subscription (Pro or Max). Rift never uses an API key.',
    ),
  );
  const steps = el('div', 'starters');
  const action = (icon: string, label: string, run: () => void) => steps.append(starter(icon, label, '', run));
  if (missing) action(I.cloudDownload, 'Install Claude Code', () => host.postMessage({ t: 'command', id: 'rift.setup.installClaude' }));
  action(I.terminal, missing ? 'Sign in (after installing)' : 'Sign in', () => host.postMessage({ t: 'command', id: 'rift.setup.claudeLogin' }));
  action(I.refresh, 'Check again', () => void checkClaude(true));
  body.append(steps);
  body.append(el('div', 'wtext dim', 'Your phone can still use device and web previews and see changes without Claude Code.'));
  return true;
}

let claudeTimer: ReturnType<typeof setTimeout> | undefined;
/** Asks the agent again (it rechecks the account every 30 s); polls while Claude isn't ready. */
async function checkClaude(clicked = false): Promise<void> {
  clearTimeout(claudeTimer);
  if (S.conn !== 'connected') return;
  try {
    const st = await rpc('status.get');
    if (st.claude) S.claude = st.claude;
  } catch {
    /* retried below */
  }
  const problem = claudeProblem();
  if (clicked && problem) notify(problem === 'missing' ? 'Claude Code is still not found on this computer.' : 'Claude Code is still not signed in.', 'info');
  renderChrome();
  if (problem || S.claude === 'unknown') claudeTimer = setTimeout(() => void checkClaude(), 10_000);
}

/** Rift Desktop's downloads (the latest GitHub release). */
const DOWNLOAD_URL = 'https://github.com/LeDrOxx/rift/releases/latest';

const agentDown = (): boolean => /not running|ECONNREFUSED|ENOENT/i.test(S.connError ?? '');

/** Which welcome to show on an empty chat, if any. */
function welcomeView(): 'connecting' | 'offline' | 'unreachable' | 'no-folder' | 'ready' | undefined {
  if (S.items.length) return undefined;
  if (S.conn !== 'connected') return agentDown() ? 'offline' : S.connError ? 'unreachable' : 'connecting';
  if (!S.project) return 'no-folder';
  return S.sessionId && !S.loading ? 'ready' : undefined;
}

function renderWelcome(): void {
  if (renderNoClaude()) return;
  const w = $('welcome');
  const view = welcomeView();
  w.classList.toggle('on', !!view);
  w.classList.toggle('waiting', view === 'connecting');
  w.classList.toggle('asleep', view === 'offline' || view === 'unreachable');
  const key = `${view}:${S.project ?? ''}:${view === 'unreachable' ? S.connError : ''}`;
  if (!view || w.dataset.view === key) return;
  w.dataset.view = key;
  const body = welcomeBody();
  const title = (text: string) => body.append(el('div', 'wtitle', text));
  const text = (t: string) => body.append(el('div', 'wtext dim', t));
  const list = el('div', 'starters');
  const command = (id: string) => () => host.postMessage({ t: 'command', id });

  if (view === 'connecting') return title('Connecting to Rift…');
  if (view === 'no-folder') {
    title('Open a folder to start');
    return text('Rift chats about the project you have open.');
  }
  if (view === 'offline' || view === 'unreachable') {
    title(view === 'offline' ? 'Rift is asleep' : 'Can\'t reach Rift');
    text(view === 'offline' ? `Rift isn't running on this computer. ${SETUP_HINT} This panel wakes up by itself.` : `${friendly({ message: S.connError })} Retrying…`);
    if (view === 'offline') list.append(starter(I.desktopComputer, 'Open Rift Desktop', 'Start Rift or finish its setup', command('rift.openDesktop')));
    list.append(starter(I.refresh, 'Retry now', '', command('rift.reconnect')));
    body.append(list);
    // Not in Rift Desktop's own chat window (`general`), which is the app this offers.
    if (view === 'offline' && !S.general) {
      const get = el('div', 'wget dim', "Don't have Rift Desktop? ");
      const a = el('a', 'link', 'Get it now');
      a.title = DOWNLOAD_URL;
      a.tabIndex = 0;
      a.setAttribute('role', 'link');
      a.onclick = () => host.postMessage({ t: 'openExternal', url: DOWNLOAD_URL });
      a.onkeydown = (e) => e.key === 'Enter' && a.click();
      get.append(a);
      body.append(get);
    }
    return;
  }

  body.append(el('div', 'wgreet', greeting()));
  title(S.projectName ? `What should we build in ${S.projectName}?` : 'What should we build?');
  for (const s of STARTERS) {
    list.append(starter(s.icon, s.title, s.detail, () => {
      input.value = s.prompt;
      autosize();
      updateSend();
      input.focus();
      spin(6);
    }));
  }
  body.append(list);
  const keys = el('div', 'wkeys');
  keys.innerHTML = '<span><kbd>@</kbd> attach files</span><span><kbd>/</kbd> commands</span><span><kbd>⇧</kbd><kbd>Tab</kbd> switch mode</span>';
  body.append(keys);
}

// ---- copy buttons (clipboard goes through the extension host)

function copyButton(text: () => string, cls = 'copy'): HTMLButtonElement {
  const b = el('button', cls, 'Copy');
  b.title = 'Copy';
  b.onclick = (e) => {
    e.stopPropagation();
    host.postMessage({ t: 'copy', text: text() });
    b.textContent = 'Copied';
    setTimeout(() => (b.textContent = 'Copy'), 1200);
  };
  return b;
}

/** The icons left of a quote: Claude writes messages to send as quotes. */
function quoteActions(text: string, html: string): HTMLElement {
  const box = el('span', 'quote-actions');
  const button = (title: string, icon: string, copy: () => void) => {
    const b = el('button');
    b.dataset.tip = title; // shown at once by the stylesheet, unlike `title`
    b.setAttribute('aria-label', title);
    b.innerHTML = svg(icon, 14);
    b.onclick = (e) => {
      e.stopPropagation();
      copy();
      b.innerHTML = svg(I.check, 14);
      b.dataset.tip = 'Copied';
      setTimeout(() => {
        b.innerHTML = svg(icon, 14);
        b.dataset.tip = title;
      }, 1200);
    };
    box.append(b);
  };
  button('Copy with formatting', I.copy, () => copyFormatted(text, html));
  button('Copy plain text', I.pastePlain, () => host.postMessage({ t: 'copy', text }));
  return box;
}

/** VS Code's own clipboard API only takes plain text, so the page writes the HTML itself there. */
function copyFormatted(text: string, html: string): void {
  if (host.kind !== 'vscode') return host.postMessage({ t: 'copy', text, html });
  const blob = (type: string, data: string) => new Blob([data], { type });
  navigator.clipboard
    .write([new ClipboardItem({ 'text/plain': blob('text/plain', text), 'text/html': blob('text/html', html) })])
    .catch(() => host.postMessage({ t: 'copy', text }));
}

// ---- the working line

/** When the current work started; unset when idle, or when it was already going on when we joined. */
let busySince: number | undefined;
const working = workingLine($('working'));
function renderWorking(): void {
  // No Claude Code: nothing can be running, whatever an old session state says.
  const busy = isBusy() && !claudeProblem();
  working.update(busy ? activity(S.sessionState, S.items[S.items.length - 1], currentSubagents().filter((x) => !x.done).length) : undefined, busySince);
}
setInterval(() => isBusy() && renderWorking(), 1000);

function renderConn(): void {
  const conn = $('conn');
  // An empty chat says this in its welcome instead.
  conn.style.display = S.conn === 'connected' || !S.items.length ? 'none' : 'block';
  conn.innerHTML = '';
  if (S.conn === 'connecting') return void conn.append('Connecting to Rift…');
  const notRunning = agentDown();
  conn.append(
    notRunning
      ? `Rift isn't running on this computer. ${SETUP_HINT} This panel reconnects by itself.`
      : `Can't connect to Rift${S.connError ? ` (${friendly({ message: S.connError })})` : ''}. Retrying… `,
    ' ',
  );
  const link = (label: string, id: string) => {
    const a = el('a', 'link', label);
    a.onclick = () => host.postMessage({ t: 'command', id });
    conn.append(a, ' ');
  };
  if (notRunning) link('Open Rift Desktop', 'rift.openDesktop');
  link('Retry now', 'rift.reconnect');
}

/** Closed quota banners, keyed by status + window + reset time, so the next window shows again. */
const dismissedQuota = new Set<string>();

function renderQuota(): void {
  const q = $('quota');
  const st = S.quota;
  const key = `${st.status}:${st.limitType ?? ''}:${st.resetsAt ?? ''}`;
  if (st.status === 'ok' || dismissedQuota.has(key)) return void (q.style.display = 'none');
  const exhausted = st.status === 'exhausted';
  const weekly = /^seven_day/.test(st.limitType ?? '');
  const name = limitName(st.limitType);
  const pct = st.utilization ? Math.round(st.utilization) : undefined;
  let title: string;
  let detail: string;
  if (exhausted && st.reason === 'extra_usage') {
    title = 'Plan limit used up — Rift stopped before paid extra usage';
    detail = `${resetPhrase(st.resetsAt)}. Previews and devices keep working.`;
  } else if (exhausted) {
    title = `${name[0].toUpperCase()}${name.slice(1)} reached — prompting paused`;
    detail = `${resetPhrase(st.resetsAt) || 'Resumes when the limit resets'}. Previews and devices keep working.`;
  } else {
    title = pct ? `${pct}% of your ${name} used` : `Your ${name} is running low`;
    detail = weekly
      ? `${resetPhrase(st.resetsAt) || 'Resets weekly'}. The weekly limit is shared by Claude apps and Claude Code, so plan bigger tasks around it.`
      : `${resetPhrase(st.resetsAt) || 'Resets within 5 hours'}. Shorter, focused prompts stretch what's left.`;
  }
  q.className = `banner quota ${exhausted ? 'err' : 'warn'}`;
  q.style.display = 'flex';
  q.innerHTML = '';
  const body = el('div', 'q-body');
  body.append(el('div', 'q-title', title), el('div', 'q-detail', detail.replace(/^\. /, '')));
  if (pct !== undefined && !exhausted) {
    const bar = el('div', 'q-bar');
    const fill = el('span');
    fill.style.width = `${Math.min(100, pct)}%`;
    bar.append(fill);
    body.append(bar);
  }
  const close = el('button', 'q-close', '×') as HTMLButtonElement;
  close.title = 'Dismiss';
  close.setAttribute('aria-label', 'Dismiss');
  close.onclick = () => {
    dismissedQuota.add(key);
    renderQuota();
  };
  const qIcon = el('span', 'q-icon');
  qIcon.innerHTML = svg(exhausted ? I.pause : I.gauge, 16);
  q.append(qIcon, body, close);
}
setInterval(() => S.quota.status !== 'ok' && renderQuota(), 30_000);

function renderChrome(): void {
  renderConn();
  renderQuota();
  renderSubagents();

  const f = $('follow');
  if (S.followHint) {
    f.style.display = 'block';
    f.innerHTML = '';
    f.append('Your phone switched to another session. ');
    const b = el('a', 'link', 'Follow');
    b.onclick = () => openSession({ id: S.followHint!.sessionId });
    f.append(b);
  } else f.style.display = 'none';

  $('title').textContent = S.project ? `${S.projectName}${S.title ? ' — ' + S.title : ''}` : 'Open a folder to use Rift';
  const busy = isBusy();
  renderWorking();
  renderWelcome();
  ($('stop') as HTMLButtonElement).style.display = busy ? '' : 'none';
  const blocked = S.quota.status === 'exhausted' || S.conn !== 'connected' || !S.sessionId;
  input.disabled = blocked;
  updateSend();
  $('hint').textContent = S.quota.status === 'exhausted' ? `${limitName(S.quota.limitType)[0].toUpperCase()}${limitName(S.quota.limitType).slice(1)} reached — prompting paused${resetPhrase(S.quota.resetsAt, ' · resets')}` : '';
  renderToolbar();
}

// ---------------------------------------------------------------------------------------------
// composer: mode / model pickers, attachments, @-mentions

function currentModel(): ModelInfo | undefined {
  const want = S.settings.model ?? 'default';
  return S.models.find((m) => m.value === want) ?? S.models.find((m) => S.settings.activeModel && m.resolvedModel === S.settings.activeModel);
}

function modelLabel(): string {
  const m = currentModel();
  if (m) return m.displayName.replace(' (recommended)', '');
  return prettyModel(S.settings.model ?? S.settings.activeModel);
}

/** `claude-opus-5-5` → `Opus 5.5`, `sonnet[1m]` → `Sonnet (1M)`; a fallback until the model list loads. */
function prettyModel(id?: string): string {
  if (!id) return 'Default';
  const m = /^(?:claude-)?([a-z]+)(?:-(\d+(?:-\d{1,2})*))?(?:-\d{8})?(\[1m\])?$/i.exec(id);
  if (!m) return id;
  const name = m[1][0].toUpperCase() + m[1].slice(1);
  return [name, m[2]?.replace(/-/g, '.'), m[3] ? '(1M)' : ''].filter(Boolean).join(' ');
}

/** Loads the picker list once per connection so the toolbar can show display names. */
let modelsLoading = false;
async function ensureModels(): Promise<void> {
  if (S.models.length || !S.sessionId || S.conn !== 'connected' || modelsLoading) return;
  modelsLoading = true;
  try {
    S.models = await rpc('session.models', { id: S.sessionId });
    renderToolbar();
  } catch {
    /* the label falls back to prettyModel; retried on the next render */
  } finally {
    modelsLoading = false;
  }
}

function renderToolbar(): void {
  const mode = S.settings.permissionMode;
  const modeBtn = $('modeBtn');
  modeBtn.innerHTML = MODE_ICON[mode] ?? MODE_ICON.default;
  modeBtn.title = `${MODE_LABEL[mode] ?? mode} (Shift+Tab to cycle)`;
  modeBtn.setAttribute('aria-label', MODE_LABEL[mode] ?? mode);
  modeBtn.className = `tb icon${mode !== 'default' ? ' on' : ''}`;
  const modelBtn = $('modelBtn');
  modelBtn.innerHTML = '';
  modelBtn.append(el('span', 'model-name', modelLabel()), el('span', 'effort', effortLabel(S.settings.effort)));
  const disabled = !S.sessionId || S.conn !== 'connected';
  for (const b of [modeBtn, modelBtn, $('attachBtn'), $('slashBtn')] as HTMLButtonElement[]) b.disabled = disabled;
  renderUsage();
  renderAttachments();
  void ensureModels();
}

// ---------------------------------------------------------------------------------------------
// plan usage: a ring for the 5-hour session window; click it for every window (the phone's usage sheet)

interface UsageWindow { key: string; label: string; usedPercent: number; resetsAt?: number }
let usage: { available: boolean; windows: UsageWindow[]; fetchedAt: number; stale?: boolean; subscription?: string; extraUsageEnabled?: boolean; error?: string } | undefined;
let usageRefreshing = false;

/** Small usage ring: track plus an arc for the used share, starting at 12 o'clock. */
function usageRing(usedPercent: number): string {
  const r = 6;
  const c = 2 * Math.PI * r;
  const used = Math.max(0, Math.min(100, usedPercent));
  return `<svg class="ring" viewBox="0 0 16 16" width="16" height="16"><circle cx="8" cy="8" r="${r}" fill="none" stroke="currentColor" stroke-opacity=".25" stroke-width="2.2"/><circle cx="8" cy="8" r="${r}" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-dasharray="${((used / 100) * c).toFixed(2)} ${c.toFixed(2)}" transform="rotate(-90 8 8)"/></svg>`;
}

function renderUsage(): void {
  const b = $('usageBtn');
  const w = usage?.available ? usage.windows.find((x) => x.key === 'five_hour') : undefined;
  if (!usage?.available) {
    b.className = 'tb hidden';
    return;
  }
  // No live 5-hour window means nothing used in it yet.
  const live = w?.resetsAt && w.resetsAt > Date.now() ? w : undefined;
  const used = S.quota.status === 'exhausted' ? 100 : (live?.usedPercent ?? 0);
  b.className = `tb icon usage${used >= 90 ? ' err' : used >= 70 ? ' warn' : ''}`;
  b.innerHTML = usageRing(used);
  const reset = live?.resetsAt ? ` · resets ${new Date(live.resetsAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}` : '';
  b.title = `Plan usage (5-hour window): ${used}% used${reset}${usage.stale ? ' · may be out of date' : ''}. Click for details.`;
  if (S.menu === 'usage') renderUsageMenu();
}

const usageLevel = (used: number): string => (used >= 90 ? 'err' : used >= 70 ? 'warn' : 'ok');

/** "resets 14:30 (2h 5m)" / "resets Fri 09:00 (3d 4h)", as on the phone. */
function resetText(resetsAt?: number): string {
  if (!resetsAt) return '';
  const at = new Date(resetsAt);
  const left = resetsAt - Date.now();
  if (left <= 0) return 'resetting…';
  const hm = at.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  const when = at.toDateString() === new Date().toDateString() ? hm : `${at.toLocaleDateString([], { weekday: 'short' })} ${hm}`;
  const m = Math.floor(left / 60_000);
  const dur = m >= 1440 ? `${Math.floor(m / 1440)}d ${Math.floor(m / 60) % 24}h` : m >= 60 ? `${Math.floor(m / 60)}h ${m % 60}m` : m >= 1 ? `${m}m` : '< 1m';
  return `resets ${when} (${dur})`;
}

function showUsageMenu(): void {
  if (S.menu === 'usage') return closeMenu();
  renderUsageMenu();
  void refreshUsage();
}

async function refreshUsage(): Promise<void> {
  if (usageRefreshing) return;
  usageRefreshing = true;
  if (S.menu === 'usage') renderUsageMenu();
  await loadUsage(true);
  usageRefreshing = false;
  if (S.menu === 'usage') renderUsageMenu();
}

function renderUsageMenu(): void {
  const m = openMenu('usage');
  m.onclick = (e) => e.stopPropagation(); // clicks inside keep it open
  const head = el('div', 'mhead usage-head');
  const sub = usage?.subscription ? ` · Claude ${usage.subscription[0].toUpperCase()}${usage.subscription.slice(1)}` : '';
  head.append(el('span', '', `Plan usage${sub}`));
  const refresh = el('button', `tb icon${usageRefreshing ? ' spin' : ''}`);
  refresh.title = 'Refresh';
  refresh.innerHTML = svg(I.refresh, 15);
  refresh.disabled = usageRefreshing;
  refresh.onclick = () => void refreshUsage();
  head.append(refresh);
  m.append(head);
  if (S.quota.status === 'exhausted') m.append(el('div', 'usage-note err', 'Limit reached. Prompting is paused until the reset below.'));
  if (!usage) {
    m.append(el('div', 'mdesc pad', 'Loading usage…'));
    return;
  }
  if (!usage.available) {
    m.append(el('div', 'mdesc pad', usage.error ?? 'Usage isn’t available for this account.'));
    return;
  }
  for (const w of usage.windows) {
    const row = el('div', `usage-row ${usageLevel(w.usedPercent)}`);
    const top = el('div', 'usage-top');
    top.append(el('span', 'usage-label', w.label), el('span', 'usage-left', `${100 - w.usedPercent}% left`));
    const bar = el('div', 'usage-bar');
    const fill = el('span');
    fill.style.width = `${w.usedPercent}%`;
    bar.append(fill);
    const reset = resetText(w.resetsAt);
    row.append(top, bar, el('div', 'usage-sub', `${w.usedPercent}% used${reset ? ` · ${reset}` : ''}`));
    m.append(row);
  }
  if (usage.extraUsageEnabled !== undefined) {
    const extra = el('div', `usage-extra ${usage.extraUsageEnabled ? 'warn' : 'ok'}`);
    extra.innerHTML = svg(usage.extraUsageEnabled ? I.alert : I.circleCheck, 15);
    extra.append(el('span', '', usage.extraUsageEnabled
      ? 'Extra usage is ON. Rift still stops when the plan runs out, but other Claude apps could spend credits.'
      : 'Extra usage is off. Nothing is charged beyond your plan.'));
    m.append(extra);
  }
  const mins = Math.floor((Date.now() - usage.fetchedAt) / 60_000);
  m.append(el('div', 'mfoot', usage.stale
    ? 'Some numbers may be out of date (the last reading looked incomplete). Refresh to retry.'
    : `Updated ${mins < 1 ? 'just now' : `${mins}m ago`} · shared with Claude Code, the Rift app and claude.ai`));
}

function acceptUsage(u: any): void {
  if (!u || (usage && u.fetchedAt < usage.fetchedAt)) return;
  usage = u;
  renderUsage();
}

/** Push notifications on/off, agent-wide (the phone's bell and Settings use the same switch). */
let notificationsOn: boolean | undefined;

function renderMute(): void {
  const b = $('muteBtn') as HTMLButtonElement;
  b.style.display = notificationsOn === undefined ? 'none' : '';
  b.innerHTML = notificationsOn === false ? ICON_BELL_OFF : ICON_BELL;
  b.className = `tb icon${notificationsOn === false ? ' on' : ''}`;
  b.title = notificationsOn === false ? 'Phone notifications muted (click to unmute)' : 'Mute phone notifications';
  b.setAttribute('aria-pressed', String(notificationsOn === false));
  b.disabled = S.conn !== 'connected';
}

$('muteBtn').onclick = async () => {
  try {
    const s = await rpc('settings.set', { notifications: notificationsOn === false });
    notificationsOn = s.notifications;
    renderMute();
  } catch (e: any) {
    notify(friendly(e));
  }
};

async function loadUsage(force = false): Promise<void> {
  try {
    acceptUsage(await rpc('usage.get', { force }));
  } catch {
    /* usage is best-effort */
  }
}
setInterval(renderUsage, 30_000);

function openSlash(): void {
  if (!input.value.startsWith('/')) input.value = '/' + input.value;
  input.focus();
  input.setSelectionRange(1, 1);
  input.dispatchEvent(new Event('input'));
}

function fileLabel(a: Attachment): string {
  const name = a.path.split('/').pop() || a.path;
  return a.startLine ? `${name}:${a.startLine}${a.endLine && a.endLine !== a.startLine ? `-${a.endLine}` : ''}` : name;
}

const sameFile = (a: Attachment, b: Attachment) => a.path === b.path && a.startLine === b.startLine && a.endLine === b.endLine;

function fileChip(a: Attachment, opts: { onRemove?: () => void; onToggle?: () => void; off?: boolean; title?: string } = {}): HTMLElement {
  const c = el('span', `fchip${opts.off ? ' off' : ''}${opts.onToggle ? ' editor' : ''}`);
  c.title = opts.title ?? a.path + (a.startLine ? ` (lines ${a.startLine}-${a.endLine ?? a.startLine})` : '');
  c.append(fileGlyph(baseName(a.path), !!a.dir));
  c.append(el('span', 'fname', fileLabel(a)));
  c.onclick = (e) => {
    if ((e.target as HTMLElement).closest('.x')) return;
    if (opts.onToggle) opts.onToggle();
    else host.postMessage({ t: 'openFile', path: a.path });
  };
  if (opts.onRemove) {
    const x = el('span', 'x', '×');
    x.title = 'Remove';
    x.onclick = opts.onRemove;
    c.append(x);
  }
  return c;
}

// ---- previews of images and phone files sent with a prompt (fetched by ref from the agent)

interface SentAttachment {
  ref: string;
  kind: 'image' | 'pdf' | 'text';
  name: string;
  mediaType: string;
  size: number;
}

const sentData = new Map<string, Promise<string>>();

/** `data:` URL of a sent image; the last few are cached. */
function sentImageUrl(a: SentAttachment): Promise<string> {
  const key = `${S.sessionId}:${a.ref}`;
  let p = sentData.get(key);
  if (!p) {
    p = rpc<{ mediaType: string; data: string }>('session.attachment', { id: S.sessionId, ref: a.ref }).then((r) => `data:${r.mediaType};base64,${r.data}`);
    p.catch(() => sentData.delete(key));
    sentData.set(key, p);
    while (sentData.size > 40) sentData.delete(sentData.keys().next().value!);
  }
  return p;
}

function sentThumb(a: SentAttachment, onOpen: () => void): HTMLElement {
  const t = el('span', 'ithumb sent loading');
  t.title = a.name;
  const img = el('img');
  img.alt = a.name;
  t.append(img);
  t.onclick = onOpen;
  thumbLoads.set(t, () => sentImageUrl(a).then(
    (url) => {
      img.src = url;
      t.classList.remove('loading');
    },
    () => {
      t.classList.replace('loading', 'broken');
      t.title = `${a.name} (unavailable)`;
    },
  ));
  thumbSeen.observe(t);
  return t;
}

/** Thumbnails load when they come near the screen: a long chat can hold hundreds of screenshots. */
const thumbLoads = new WeakMap<Element, () => void>();
const thumbSeen = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    thumbSeen.unobserve(e.target);
    thumbLoads.get(e.target)?.();
  }
}, { rootMargin: '400px' });

/** A tool row with small thumbnails of the images the tool returned below it; click to enlarge. */
function withShots(card: HTMLElement, it: Item): HTMLElement {
  if (!it.shots?.length) return card;
  const path = it.data?.file_path;
  const shots = it.shots.map((a) => (it.shots!.length === 1 && typeof path === 'string' && path ? { ...a, name: baseName(path) } : a));
  const boxed = shots.map((a) => ({ name: a.name, url: () => sentImageUrl(a) }));
  const wrap = el('div', 'bash-wrap');
  const row = el('div', 'shots');
  shots.forEach((a, i) => row.append(sentThumb(a, () => openLightbox(boxed, i))));
  wrap.append(card, row);
  return wrap;
}

/** PDFs and text files from the phone; the extension opens them (editor tab / system viewer). */
function uploadChip(a: SentAttachment): HTMLElement {
  const c = el('span', 'fchip upload');
  c.title = `Open ${a.name}`;
  c.append(fileGlyph(a.name), el('span', 'fname', a.name));
  c.onclick = () => host.postMessage({ t: 'openAttachment', session: S.sessionId, ref: a.ref, name: a.name, kind: a.kind });
  return c;
}

const replyImages = new WeakMap<Item, Map<string, Promise<string>>>();

/** `data:` URL of an image file on the computer. Kept per message: a later one can reuse the path for another image. */
function fileImageUrl(it: Item, path: string): Promise<string> {
  const known = replyImages.get(it) ?? new Map<string, Promise<string>>();
  replyImages.set(it, known);
  let p = known.get(path);
  if (!p) {
    const outside = outsidePath(path, S.project ?? '', S.home);
    const raw = outside ? rpc('host.raw', { path: outside }) : rpc('fs.raw', { project: S.project, path });
    p = raw.then((r: { mediaType: string; data: string }) => {
      if (!r.mediaType.startsWith('image/')) throw new Error('Not an image');
      return `data:${r.mediaType};base64,${r.data}`;
    });
    p.catch(() => known.delete(path));
    known.set(path, p);
  }
  return p;
}

/** Shows the image files in a reply; click to enlarge. One that can't be shown becomes a file link. */
function showImages(root: HTMLElement, it: Item): void {
  const imgs = [...root.querySelectorAll<HTMLImageElement>('img[data-image]')];
  const images = imgs.map((img) => {
    const path = img.dataset.image!;
    return { name: img.alt || baseName(path), url: () => fileImageUrl(it, path) };
  });
  imgs.forEach((img, i) => {
    const path = img.dataset.image!;
    img.classList.add('file-image', 'loading');
    img.title = path;
    img.onload = () => img.classList.remove('loading');
    img.onerror = () => {
      const a = fileLink(path, document.createTextNode(images[i].name));
      a.onclick = (e) => {
        e.preventDefault();
        host.postMessage({ t: 'openFileRef', ref: path });
      };
      img.replaceWith(a);
    };
    img.onclick = (e) => {
      e.preventDefault(); // also when the image is inside a link
      e.stopPropagation();
      openLightbox(images, i);
    };
    images[i].url().then((u) => { img.src = u; }, () => img.onerror?.(new Event('error')));
  });
}

function openLightbox(images: { name: string; url: () => Promise<string> }[], start: number): void {
  let i = start;
  const box = el('div', 'lightbox');
  box.tabIndex = -1;
  const img = el('img');
  const cap = el('div', 'lb-cap');
  const prev = el('button', 'lb-nav prev', '‹');
  const next = el('button', 'lb-nav next', '›');
  const close = el('button', 'lb-close', '×');
  close.title = 'Close (Esc)';
  const show = () => {
    img.removeAttribute('src');
    cap.textContent = images.length > 1 ? `${images[i].name} · ${i + 1} of ${images.length}` : images[i].name;
    const want = i;
    images[i].url().then((u) => { if (want === i) img.src = u; }, () => { cap.textContent = `${images[i].name} (unavailable)`; });
    prev.style.visibility = i > 0 ? '' : 'hidden';
    next.style.visibility = i < images.length - 1 ? '' : 'hidden';
  };
  const done = () => {
    box.remove();
    input.focus();
  };
  prev.onclick = (e) => { e.stopPropagation(); if (i > 0) { i--; show(); } };
  next.onclick = (e) => { e.stopPropagation(); if (i < images.length - 1) { i++; show(); } };
  close.onclick = done;
  box.onclick = (e) => { if (e.target === box) done(); };
  box.onkeydown = (e) => {
    if (e.key === 'Escape') done();
    else if (e.key === 'ArrowLeft') prev.click();
    else if (e.key === 'ArrowRight') next.click();
    else return;
    e.preventDefault();
  };
  box.append(img, cap, prev, next, close);
  document.body.append(box);
  box.focus();
  show();
}

function renderAttachments(): void {
  const box = $('attachments');
  box.innerHTML = '';
  const ed = S.editorFile;
  if (ed && ed.path !== S.editorDismissed && !S.files.some((f) => sameFile(f, ed))) {
    box.append(fileChip(ed, {
      off: !S.includeEditor,
      title: S.includeEditor ? `Current file ${ed.path} is shared with Claude. Click to pause, × to remove` : `Click to share ${ed.path} with Claude`,
      onToggle: () => {
        S.includeEditor = !S.includeEditor;
        renderAttachments();
      },
      onRemove: () => {
        S.editorDismissed = ed.path;
        renderAttachments();
      },
    }));
  }
  for (const f of S.files) box.append(fileChip(f, { onRemove: () => { S.files = S.files.filter((x) => x !== f); renderAttachments(); } }));
  for (const img of S.images) {
    const t = el('span', 'ithumb');
    const i = el('img');
    i.src = img.url;
    const x = el('span', 'x', '×');
    x.title = 'Remove';
    x.onclick = () => {
      S.images = S.images.filter((y) => y !== img);
      renderAttachments();
      updateSend();
    };
    t.append(i, x);
    box.append(t);
  }
  box.style.display = box.childElementCount ? '' : 'none';
}

// ---- pasted images (sent as base64; the agent takes up to 8 per message in a 16 MB frame)

const MAX_IMAGES = 8;
const MAX_IMAGE_B64 = 3_500_000;
const MAX_IMAGE_EDGE = 2000;

const readDataUrl = (b: Blob) => new Promise<string>((res, rej) => {
  const r = new FileReader();
  r.onload = () => res(String(r.result));
  r.onerror = () => rej(new Error('Could not read the pasted image'));
  r.readAsDataURL(b);
});

const loadImage = (url: string) => new Promise<HTMLImageElement>((res, rej) => {
  const i = new Image();
  i.onload = () => res(i);
  i.onerror = () => rej(new Error('Unsupported image'));
  i.src = url;
});

async function encodeImage(f: Blob): Promise<PastedImage> {
  let url = await readDataUrl(f);
  const img = await loadImage(url);
  const scale = Math.min(1, MAX_IMAGE_EDGE / Math.max(img.naturalWidth, img.naturalHeight));
  if (scale < 1 || url.length > MAX_IMAGE_B64 || !['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(f.type)) {
    const c = document.createElement('canvas');
    c.width = Math.round(img.naturalWidth * scale);
    c.height = Math.round(img.naturalHeight * scale);
    c.getContext('2d')!.drawImage(img, 0, 0, c.width, c.height);
    url = c.toDataURL('image/png');
    if (url.length > MAX_IMAGE_B64) url = c.toDataURL('image/jpeg', 0.85);
  }
  const m = /^data:([^;,]+);base64,(.*)$/s.exec(url);
  if (!m || url.length > MAX_IMAGE_B64) throw new Error('Image is too large to send');
  return { mediaType: m[1], data: m[2], url };
}

async function addImages(blobs: Blob[]): Promise<void> {
  for (const b of blobs) {
    if (S.images.length >= MAX_IMAGES) return notify(`Up to ${MAX_IMAGES} images per message`);
    try {
      S.images.push(await encodeImage(b));
    } catch (e: any) {
      notify(friendly(e));
    }
    renderAttachments();
    updateSend();
  }
}

function addFiles(files: Attachment[]): void {
  for (const f of files) if (!S.files.some((x) => sameFile(x, f)) && S.files.length < 10) S.files.push(f);
  renderAttachments();
  input.focus();
}

/** Files sent with the next prompt: explicit attachments plus the editor's file/selection if shared. */
function outgoingFiles(): Attachment[] {
  const out = [...S.files];
  if (S.includeEditor && S.editorFile && S.editorFile.path !== S.editorDismissed && !out.some((f) => sameFile(f, S.editorFile!))) out.unshift(S.editorFile);
  return out.map(({ path, startLine, endLine }) => ({ path, startLine, endLine }));
}

async function configure(p: Record<string, unknown>): Promise<boolean> {
  if (!S.sessionId) return false;
  try {
    S.settings = await rpc('session.configure', { id: S.sessionId, ...p });
    renderToolbar();
    return true;
  } catch (e: any) {
    notify(friendly(e));
    return false;
  }
}

function closeMenu(): void {
  S.menu = undefined;
  const m = $('menu');
  m.className = 'menu';
  m.innerHTML = '';
}

function openMenu(kind: 'mode' | 'model' | 'mention' | 'slash' | 'usage' | 'subagents'): HTMLElement {
  S.menu = kind;
  const m = $('menu');
  m.innerHTML = '';
  m.className = `menu open ${kind}`;
  m.onclick = null;
  return m;
}

function menuRow(title: string, desc: string, selected: boolean, onPick: () => void, icon?: string): HTMLElement {
  const r = el('button', `mrow${selected ? ' sel' : ''}`);
  if (icon) r.insertAdjacentHTML('beforeend', `<span class="mic">${icon}</span>`);
  const t = el('span', 'mtext');
  t.append(el('span', 'mtitle', title));
  if (desc) t.append(el('span', 'mdesc', desc));
  r.append(t);
  if (selected) r.append(el('span', 'check', '✓'));
  r.onclick = (e) => {
    e.stopPropagation();
    onPick();
  };
  return r;
}

function showModeMenu(): void {
  if (S.menu === 'mode') return closeMenu();
  const m = openMenu('mode');
  m.append(el('div', 'mhead', 'Mode'));
  for (const mode of MODES) {
    m.append(menuRow(MODE_LABEL[mode], MODE_DESC[mode], S.settings.permissionMode === mode, () => {
      closeMenu();
      void configure({ permissionMode: mode });
    }, MODE_ICON[mode]));
  }
  m.append(el('div', 'mfoot', 'Shift+Tab cycles modes'));
}

async function showModelMenu(): Promise<void> {
  if (S.menu === 'model') return closeMenu();
  const m = openMenu('model');
  m.append(el('div', 'mhead', 'Model'));
  if (!S.models.length) {
    m.append(el('div', 'mdesc pad', 'Loading models…'));
    try {
      S.models = await rpc('session.models', { id: S.sessionId });
    } catch (e: any) {
      m.lastElementChild!.textContent = `Could not load models: ${e.message}`;
      return;
    }
    if ((S.menu as string | undefined) !== 'model') return; // closed while loading
  }
  renderModelMenu();
  renderToolbar();
}

function renderModelMenu(): void {
  const m = openMenu('model');
  m.append(el('div', 'mhead', 'Model'));
  const list = el('div', 'mlist');
  const cur = currentModel();
  for (const mi of S.models) {
    list.append(menuRow(mi.displayName.replace(' (recommended)', ''), mi.description, mi === cur, () => {
      closeMenu();
      void configure({ model: mi.value });
    }));
  }
  m.append(list);
  const efforts = cur?.supportedEffortLevels ?? [];
  if (efforts.length) {
    m.append(el('div', 'mhead', 'Effort'));
    const seg = el('div', 'seg');
    for (const e of [undefined, ...efforts]) {
      const b = el('button', `segb${S.settings.effort === e ? ' on' : ''}`, effortLabel(e));
      b.onclick = (ev) => {
        ev.stopPropagation();
        closeMenu();
        void configure({ effort: e ?? null }).then((ok) => ok && notify(`Effort set to ${effortLabel(S.settings.effort)} — applies from the next reply`, 'info'));
      };
      seg.append(b);
    }
    m.append(seg, el('div', 'mfoot', 'Higher effort thinks longer and uses more of your plan. Auto uses the model default.'));
  }
}

/** `@query` right before the cursor. */
function mentionAt(): { start: number; query: string } | undefined {
  const upto = input.value.slice(0, input.selectionStart ?? input.value.length);
  const m = /(^|\s)@([^\s@]*)$/.exec(upto);
  return m ? { start: m.index + m[1].length, query: m[2] } : undefined;
}

async function updateMention(): Promise<void> {
  const at = mentionAt();
  if (!at || !S.project || S.general) {
    if (S.menu === 'mention') closeMenu();
    return;
  }
  const gen = ++S.mention.gen;
  let items: Attachment[];
  try {
    items = await rpc('fs.search', { project: S.project, query: at.query, limit: 12 });
  } catch {
    return;
  }
  if (gen !== S.mention.gen || !mentionAt()) return;
  S.mention.items = items;
  S.mention.index = 0;
  renderMentionMenu();
}

function renderMentionMenu(): void {
  const m = openMenu('mention');
  if (!S.mention.items.length) {
    m.append(el('div', 'mdesc pad', 'No matching files'));
    return;
  }
  S.mention.items.forEach((a, i) => {
    const r = el('button', `frow${i === S.mention.index ? ' active' : ''}`);
    r.append(fileGlyph(baseName(a.path), !!a.dir));
    const slash = a.path.lastIndexOf('/');
    r.append(el('span', 'fname', a.path.slice(slash + 1)), el('span', 'fdir', slash > 0 ? a.path.slice(0, slash) : ''));
    r.onmousedown = (e) => {
      e.preventDefault(); // keep focus in the textarea
      pickMention(a);
    };
    m.append(r);
  });
}

function pickMention(a: Attachment): void {
  const at = mentionAt();
  if (at) {
    const end = input.selectionStart ?? input.value.length;
    input.value = input.value.slice(0, at.start) + input.value.slice(end);
    input.setSelectionRange(at.start, at.start);
  }
  closeMenu();
  addFiles([a]);
  autosize();
  updateSend();
}

// ---------------------------------------------------------------------------------------------
// slash commands: real list from Claude Code (built-ins, skills, plugins), filtered as you type

async function updateSlash(): Promise<void> {
  const t = input.value;
  if (!t.startsWith('/') || /\s/.test(t) || !S.sessionId) {
    if (S.menu === 'slash') closeMenu();
    return;
  }
  const C = S.commands;
  if (C.forSession !== S.sessionId || !C.all.length) {
    try {
      C.all = await rpc('session.commands', { id: S.sessionId });
      C.forSession = S.sessionId;
    } catch {
      C.all = S.slash.map((name) => ({ name, description: '', argumentHint: '' }));
    }
    if (!input.value.startsWith('/')) return;
  }
  const q = input.value.slice(1).toLowerCase();
  const starts = C.all.filter((c) => c.name.toLowerCase().startsWith(q) || c.name.toLowerCase().split(':').pop()!.startsWith(q));
  const contains = C.all.filter((c) => !starts.includes(c) && c.name.toLowerCase().includes(q));
  C.items = [...starts, ...contains].slice(0, 60);
  C.index = 0;
  renderSlashMenu();
}

function renderSlashMenu(): void {
  const m = openMenu('slash');
  const C = S.commands;
  if (!C.items.length) {
    m.append(el('div', 'mdesc pad', 'No matching commands'));
    return;
  }
  C.items.forEach((c, i) => {
    const r = el('button', `crow${i === C.index ? ' active' : ''}`);
    const name = el('span', 'cname', `/${c.name}`);
    if (c.argumentHint) name.append(el('span', 'chint', ` ${c.argumentHint}`));
    r.append(name, el('span', 'cdesc', c.description));
    r.title = c.description;
    r.onmousedown = (e) => {
      e.preventDefault();
      pickSlash(c);
    };
    m.append(r);
  });
  m.querySelector('.active')?.scrollIntoView({ block: 'nearest' });
}

function pickSlash(c: Command): void {
  input.value = `/${c.name} `;
  input.setSelectionRange(input.value.length, input.value.length);
  closeMenu();
  autosize();
  updateSend();
  input.focus();
}

function updateSend(): void {
  const send = $('send') as HTMLButtonElement;
  const empty = !input.value.trim() && !S.images.length;
  send.disabled = input.disabled || empty;
  send.style.display = isBusy() && empty ? 'none' : '';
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
    case 'user': {
      const d = el('div', 'msg user');
      const files: string[] = it.data?.files ?? [];
      const atts: SentAttachment[] = it.data?.attachments ?? [];
      if (files.length || atts.length) {
        const row = el('div', 'ufiles');
        const images = atts.filter((a) => a.kind === 'image');
        const boxed = images.map((a) => ({ name: a.name, url: () => sentImageUrl(a) }));
        images.forEach((a, i) => row.append(sentThumb(a, () => openLightbox(boxed, i))));
        for (const a of atts) if (a.kind !== 'image') row.append(uploadChip(a));
        for (const f of files) {
          const m = /^(.*)#(\d+)-(\d+)$/.exec(f);
          row.append(fileChip(m ? { path: m[1], startLine: +m[2], endLine: +m[3] } : { path: f.replace(/\/$/, ''), dir: f.endsWith('/') }));
        }
        d.append(row);
      }
      // Older messages (before attachment refs) only know counts and names.
      const nImages: number = atts.length ? 0 : (it.data?.images ?? 0);
      const legacy: string[] = atts.length ? [] : (it.data?.uploads ?? []);
      if (nImages || legacy.length) {
        const parts = [...(nImages ? [nImages === 1 ? '1 image' : `${nImages} images`] : []), ...legacy];
        d.append(el('div', 'uimages', `${parts.join(', ')} attached`));
      }
      d.append(document.createTextNode(it.text));
      return d;
    }
    case 'assistant': {
      const d = el('div', `msg assistant${it.streaming ? ' streaming' : ''}`);
      d.innerHTML = md(it.text);
      // Read before linkify and the code blocks' own buttons change the content.
      const quotes = it.streaming ? [] : [...d.querySelectorAll('blockquote')].filter((q) => !q.parentElement?.closest('blockquote'));
      const messages = quotes.map((q) => [plainMessage(q), htmlMessage(q)] as const);
      linkify(d);
      showImages(d, it);
      quotes.forEach((q, i) => q.append(quoteActions(...messages[i])));
      if (!it.streaming) {
        d.querySelectorAll('pre').forEach((pre) => {
          const code = pre.querySelector('code') ?? pre;
          pre.append(copyButton(() => code.textContent ?? '', 'copy code-copy'));
        });
      }
      const row = el('div', 'bullet claude');
      const mark = el('span', 'claude-mark');
      mark.innerHTML = ICON_CLAUDE;
      row.append(mark, d);
      if (!it.streaming && it.text.trim()) row.append(copyButton(() => it.text, 'copy msg-copy'));
      return row;
    }
    case 'tool':
      return withShots(isSubagentTool(it.text) && it.children?.length ? subagentRow(it) : toolCard(it), it);
    case 'permission':
      return permissionCard(it);
    case 'question':
      return questionCard(it);
    case 'result': {
      const stopped = it.data.stopped === true; // by the user: not an error
      const failed = it.data.isError && !stopped;
      const d = el('div', `turn ${failed ? 'error' : ''}`);
      d.textContent = stopped ? 'Stopped' : failed ? `Stopped: ${it.data.error ?? it.data.subtype}` : `Done in ${Math.round((it.data.durationMs ?? 0) / 1000)}s`;
      return d;
    }
    case 'changes': {
      const files: any[] = it.data.files ?? [];
      const d = el('div', 'card changes');
      d.append(el('div', 'card-title', `${files.length} file${files.length === 1 ? '' : 's'} changed`));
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
      return bulleted(el('div', 'msg error', it.text), 'dot err');
  }
}

/** Timeline row: status dot + content, like Claude Code's transcript. */
function bulleted(content: HTMLElement, dotCls: string): HTMLElement {
  const row = el('div', 'bullet');
  row.append(el('span', dotCls), content);
  return row;
}

/** Source-file extensions that make a word in Claude's text a file link (same list as the app). */
const FILE_EXTS = 'dart|ts|tsx|mts|cts|js|jsx|mjs|cjs|json|jsonc|yaml|yml|toml|md|mdx|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|hpp|m|mm|cs|'
  + 'css|scss|html|xml|plist|xib|storyboard|sh|zsh|bash|lock|txt|sql|vue|svelte|php|arb|ini|cfg|conf|properties|pbxproj|xcconfig|podspec|lua|ex|exs|proto|graphql|env|'
  + 'png|jpg|jpeg|gif|webp|bmp|heic|svg|pdf|csv|tsv|mp4|mov|webm|mp3|wav|m4a|docx|xlsx|pptx';
/** Relative, absolute (`/tmp/shot.png`) or under the home folder (`~/notes.md`). */
const FILE_PATH = `(?:~?/)?(?:[\\w@.\\-]+/)*[\\w@\\-][\\w@.\\-]*\\.(?:${FILE_EXTS})(?::\\d+(?:-\\d+)?)?`;
const FILE_WHOLE = new RegExp(`^${FILE_PATH}$`);
/** Must start a word, so it never fires inside URLs (after `/`, `.` or `:`). */
const FILE_IN_TEXT = new RegExp(`(?<![\\w/.:@\\-])${FILE_PATH}(?![\\w/\\-])`, 'g');

function fileLink(ref: string, child: Node): HTMLAnchorElement {
  const a = document.createElement('a');
  a.className = 'file-link';
  a.href = '#';
  a.title = `Open ${ref}`;
  a.dataset.file = ref;
  a.append(child);
  return a;
}

/** Turns file names in rendered markdown (`main.dart`, app/lib/x.ts:12) into links. */
function linkFiles(root: HTMLElement): void {
  // Inline code that is exactly a file name.
  root.querySelectorAll('code').forEach((code) => {
    if (code.closest('pre, a')) return;
    const t = code.textContent ?? '';
    if (!FILE_WHOLE.test(t)) return;
    const a = fileLink(t, code.cloneNode(true));
    code.replaceWith(a);
  });
  // File names in prose.
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode: (n) => (n.parentElement?.closest('pre, code, a') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT),
  });
  const nodes: Text[] = [];
  while (walker.nextNode()) nodes.push(walker.currentNode as Text);
  for (const node of nodes) {
    const text = node.data;
    FILE_IN_TEXT.lastIndex = 0;
    if (!FILE_IN_TEXT.test(text)) continue;
    FILE_IN_TEXT.lastIndex = 0;
    const frag = document.createDocumentFragment();
    let at = 0;
    for (const m of text.matchAll(FILE_IN_TEXT)) {
      if (m.index! > at) frag.append(text.slice(at, m.index));
      frag.append(fileLink(m[0], document.createTextNode(m[0])));
      at = m.index! + m[0].length;
    }
    if (at < text.length) frag.append(text.slice(at));
    node.replaceWith(frag);
  }
}

/** File names and relative paths in Claude's text open in the editor; web links go to the host IDE or system browser. */
function linkify(root: HTMLElement): void {
  linkFiles(root);
  root.querySelectorAll('a').forEach((a) => {
    a.addEventListener('click', (e) => {
      const ref = a.dataset.file;
      const href = a.getAttribute('href') ?? '';
      if (!ref && /^[a-z][a-z0-9+.-]*:/i.test(href) && !/^file:/i.test(href) && !/^[\w@.-]+\.[a-z0-9]+:\d/i.test(href)) {
        if (host.kind === 'jetbrains') {
          e.preventDefault();
          if (/^(?:https?|mailto):/i.test(href)) {
            host.postMessage({ t: 'openExternal', url: href });
          }
        }
        return; // web/app links: VS Code opens them itself; JetBrains routes via openExternal
      }
      e.preventDefault();
      host.postMessage({ t: 'openFileRef', ref: ref ?? decodeURIComponent(href.replace(/^file:\/\//, '')) });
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
    case 'AskUserQuestion': { const n = (input?.questions ?? []).length; return `${n} question${n === 1 ? '' : 's'}`; }
    case 'ExitPlanMode': return 'plan';
    default: return name.startsWith('mcp__') ? name.split('__').slice(1).join(' › ') : '';
  }
}

/** Bash cards remember whether the user opened/closed them across re-renders. */
const bashOpen = new WeakMap<Item, boolean>();
const stripAnsi = (t: string) => t.replace(/\x1b\[[0-9;?]*[ -\/]*[@-~]/g, '');

const CMD_FILE = /(?<![\w/.@-])((?:\/|\.{1,2}\/)?(?:[\w@.-]+\/)*[\w@-][\w@.-]*\.(?:dart|ts|tsx|mts|js|jsx|mjs|cjs|json|yaml|yml|toml|md|swift|kt|kts|java|gradle|py|rb|go|rs|c|h|cc|cpp|m|mm|css|scss|html|xml|plist|sh|lock|txt|sql|arb|proto|env))(?![\w/-])/g;
const WRITE_CMD = /(?:^|[;&|(]\s*|\s)(?:sed\s+(?:-\w*\s+)*-i|perl\s+(?:-\w*\s+)*-\w*i|tee\b|mv\b|cp\b|rm\b|touch\b|patch\b|git\s+(?:apply|checkout|restore|mv|rm)\b|dart\s+format\b|prettier\b.*--write)|[^<>&2]>{1,2}\s*[\w./]/;

function relToProject(p: string): string {
  const root = S.project ? (S.project.endsWith('/') ? S.project : `${S.project}/`) : '';
  return root && p.startsWith(root) ? p.slice(root.length) : p;
}

/** Files a Bash command names (`sed -n 1,9p lib/a.dart`), relative to the project; as in the app. */
function commandFiles(cmd: string): string[] {
  // `cd dir && …`, `cd dir; …` or `cd dir` on its own line: later relative names are inside dir.
  const cd = /^\s*cd\s+([^\s&;|]+)\s*(?:&&|;|\n)/.exec(cmd)?.[1];
  const out = new Set<string>();
  for (const m of cmd.matchAll(CMD_FILE)) {
    let p = m[1];
    if (p.startsWith('./')) p = p.slice(2);
    if (cd && !p.startsWith('/') && !p.startsWith('..')) p = `${cd.replace(/\/$/, '')}/${p}`;
    p = relToProject(p);
    if (p.startsWith('/') || p.startsWith('..') || p.startsWith('~')) continue; // outside the project
    out.add(p);
  }
  return [...out];
}

const writesFiles = (cmd: string) => WRITE_CMD.test(cmd.replace(/[12]?>\s*\/dev\/null|2>&1/g, ''));

/** The first few files as chips (tap to open), then "+N more". */
function fileChips(files: string[]): HTMLElement {
  const box = el('div', 'file-chips');
  const shown = 5;
  for (const f of files.slice(0, shown)) {
    const c = el('a', 'file-chip', f.split('/').pop() ?? f);
    c.title = f;
    c.onclick = (e) => { e.preventDefault(); host.postMessage({ t: 'openFile', path: f }); };
    box.append(c);
  }
  if (files.length > shown) {
    // As in the app, "+N more" lists every file; here the list opens in place.
    const more = el('a', 'file-chip dim', `+${files.length - shown} more`);
    more.onclick = (e) => {
      e.preventDefault();
      const list = el('div', 'file-list');
      for (const f of files) {
        const row = el('a', 'file-link', f);
        row.onclick = (ev) => { ev.preventDefault(); host.postMessage({ t: 'openFile', path: f }); };
        list.append(row);
      }
      box.replaceWith(list);
    };
    box.append(more);
  }
  return box;
}

/** Terminal-style card: IN (the command) and OUT (its output), open while it runs. Commands that
 * read or edit files are labelled Read/Edit with the files as chips, like the app. */
/** "2 files · via python3" for a shell command that changed files. */
function editSummary(it: Item, cmd: string): string {
  const n = (it.files?.length ?? 0) + (it.moreFiles ?? 0);
  return `${n} file${n === 1 ? '' : 's'} · via ${program(cmd)}`;
}

/** The program a shell command really runs: `cd x; python3 - <<EOF …` → `python3`. */
function program(cmd: string): string {
  for (const seg of cmd.split(/&&|\|\||;|\n/)) {
    const words = seg.trim().split(/\s+/).filter((w) => w && !/^\w+=/.test(w));
    if (!words.length || ['cd', 'set', 'export'].includes(words[0])) continue;
    return words[0].slice(words[0].lastIndexOf('/') + 1);
  }
  return 'shell';
}

function bashCard(it: Item): HTMLElement {
  const d = el('details', `tool bash${it.isError ? ' error' : ''}${it.done ? '' : ' running'}`);
  const edited = !!it.files?.length;
  const cmdText = String(it.data?.command ?? '');
  const named = commandFiles(cmdText).filter((f) => !it.files?.some((c) => c.path === f));
  const label = edited || (named.length && writesFiles(cmdText)) ? 'Edit' : named.length ? 'Read' : 'Bash';
  // Commands that changed files read as edits: collapsed, the diffs below say what happened.
  // Read/Edit cards stay collapsed even while running; only plain Bash shows its live output.
  d.open = bashOpen.get(it) ?? (!it.done && label === 'Bash');
  // Remember only user toggles: setting `open` above also fires 'toggle', which used to pin the
  // running-state "open" so the card stayed expanded after it turned into an Edit.
  d.addEventListener('click', (e) => {
    if ((e.target as HTMLElement).closest('summary')?.parentElement === d) bashOpen.set(it, !d.open);
  });
  const cmd = String(it.data?.command ?? '');
  const desc = String(it.data?.description ?? '');
  const sum = el('summary');
  sum.append(toolIcon(label, !it.done ? 'run' : it.isError ? 'err' : 'ok'), el('span', 'tool-name', label), el('span', `tool-sum${edited && !desc ? ' prose' : ''}`, desc || (edited ? editSummary(it, cmd) : cmd)));
  if (it.data?.run_in_background) sum.append(el('span', 'bash-tag', 'background'));
  sum.append(el('span', 'chev'));
  d.append(sum);

  const term = el('div', 'tool-body term');
  const inRow = el('div', 'term-row');
  const inCode = el('pre', 'term-code cmd');
  inCode.append(el('span', 'prompt', '$ '), document.createTextNode(cmd));
  const copy = el('button', 'term-copy', 'Copy');
  copy.title = 'Copy command';
  copy.onclick = (e) => {
    e.preventDefault();
    void navigator.clipboard.writeText(cmd).then(() => { copy.textContent = 'Copied'; setTimeout(() => (copy.textContent = 'Copy'), 1200); });
  };
  inRow.append(el('span', 'term-label', 'IN'), inCode, copy);
  term.append(inRow);

  const outRow = el('div', 'term-row out');
  outRow.append(el('span', 'term-label', 'OUT'));
  if (!it.done) {
    outRow.append(el('pre', 'term-code dim running-text', 'Running…'));
  } else {
    const text = stripAnsi(it.output ?? '').replace(/\s+$/, '');
    outRow.append(el('pre', `term-code${it.isError ? ' error' : ''}${text ? '' : ' dim'}`, text || '(no output)'));
  }
  term.append(outRow);
  d.append(term);
  // Files stay visible with the card collapsed, as in the app.
  if (!named.length && !it.files?.length) return d;
  const wrap = el('div', 'bash-wrap');
  wrap.append(d);
  if (it.files?.length) wrap.append(changedFiles(it.files, it.moreFiles ?? 0));
  if (named.length && !edited) wrap.append(fileChips(named));
  return wrap;
}

/** Files a Bash command changed: one collapsible diff each. */
function changedFiles(files: Patch[], more: number): HTMLElement {
  const box = el('div', 'changed-files');
  for (const f of files) {
    const fd = el('details', 'changed-file');
    const sum = el('summary');
    // The file's type icon, then the name in bold with its folder dimmed; a deleted file is struck through.
    const kind = f.created ? 'created' : f.deleted ? 'deleted' : 'modified';
    const icon = fileGlyph(baseName(f.path));
    icon.title = kind === 'created' ? 'New file' : kind === 'deleted' ? 'Deleted' : 'Edited';
    const slash = f.path.lastIndexOf('/');
    const name = el('a', 'file-link');
    name.append(el('b', '', f.path.slice(slash + 1)));
    if (slash > 0) name.append(el('span', 'file-dir', f.path.slice(0, slash)));
    if (f.deleted) name.classList.add('deleted');
    name.title = f.deleted ? f.path : `Open ${f.path}`;
    name.onclick = (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!f.deleted) host.postMessage({ t: 'openChange', path: f.path });
      else fd.open = !fd.open;
    };
    sum.append(icon, name);
    sum.append(patchCounts(f), el('span', 'chev'));
    fd.append(sum, patchView(f));
    box.append(fd);
  }
  if (more > 0) box.append(el('div', 'dim', `+${more} more file${more === 1 ? '' : 's'}`));
  return box;
}

/** "+12 −3" for a patch. */
function patchCounts(p: Patch): HTMLElement {
  const s = el('span', 'patch-counts');
  if (p.added || !p.removed) s.append(el('span', 'add', `+${p.added}`));
  if (p.removed) s.append(el('span', 'del', ` −${p.removed}`));
  return s;
}

/** Unified diff of a patch: line numbers when known, a separator between hunks. */
function patchView(p: Patch): HTMLElement {
  const pre = el('pre', 'diff');
  const nums = p.hunks.some((h) => h.oldStart > 0 || h.newStart > 0);
  p.hunks.forEach((h, i) => {
    if (i > 0) pre.append(el('div', 'hunk', nums ? `@@ -${h.oldStart} +${h.newStart} @@` : '⋯'));
    let o = h.oldStart;
    let n = h.newStart;
    for (const raw of h.lines) {
      const kind = raw.startsWith('+') ? 'add' : raw.startsWith('-') ? 'del' : 'ctx';
      const row = el('div', kind);
      if (nums) {
        row.append(el('span', 'ln', kind === 'add' ? '' : String(o++)), el('span', 'ln', kind === 'del' ? '' : String(n++)));
      }
      row.append(el('span', 'mark', kind === 'add' ? '+' : kind === 'del' ? '−' : ' '), document.createTextNode(raw.slice(1)));
      pre.append(row);
    }
  });
  if (p.truncated) pre.append(el('div', 'hunk', 'Diff shortened. Open the file to see everything.'));
  return pre;
}

/**
 * Answers to an AskUserQuestion call, by question index. Prefers `answers` on the input; otherwise
 * parses Claude Code's result text: `User has answered your questions: "Q"="A", "Q2"="A2". …`.
 */
function questionAnswers(input: any, output?: string): string[] {
  const qs: any[] = input?.questions ?? [];
  return qs.map((q) => {
    const direct = input?.answers?.[q.question];
    if (typeof direct === 'string') return direct;
    if (!output) return '';
    const key = `"${q.question}"="`;
    const i = output.indexOf(key);
    if (i < 0) return '';
    const start = i + key.length;
    for (let j = output.indexOf('"', start); j >= 0; j = output.indexOf('"', j + 1)) {
      const rest = output.slice(j + 1);
      if (rest === '' || rest.startsWith(', "') || rest.startsWith('.')) return output.slice(start, j);
    }
    return output.slice(start);
  });
}

function toolCard(it: Item): HTMLElement {
  if (it.text === 'Bash') return bashCard(it);
  const email = emailInfo(it);
  if (email) return emailCard(it, email);
  const d = el('details', `tool${it.isError ? ' error' : ''}`);
  const sum = el('summary');
  const name = it.text.startsWith('mcp__') ? 'Rift' : it.text;
  const path = it.data?.file_path;
  const hasFile = typeof path === 'string' && !!path;
  // A row that shows a file icon doesn't also need the tool icon; the state shows on the name instead.
  if (!hasFile) sum.append(toolIcon(it.text, !it.done ? 'run' : it.isError ? 'err' : 'ok'));
  sum.append(el('span', `tool-name${hasFile && !it.done ? ' run' : ''}`, name));
  if (hasFile) {
    // A file name with its type icon instead of the full path; ranged reads add "lines a-b".
    const f = el('span', 'tool-sum file');
    const ref = el('span', 'fileref');
    ref.append(fileGlyph(baseName(path)), el('span', 'fname', baseName(path)));
    f.append(ref);
    const off = Number(it.data?.offset), lim = Number(it.data?.limit);
    if (it.text === 'Read' && lim > 0) f.append(el('span', 'range', `lines ${off > 0 ? off : 1}-${(off > 0 ? off : 1) + lim - 1}`));
    f.title = path;
    sum.append(f);
  } else {
    sum.append(el('span', 'tool-sum', toolSummary(it.text, it.data)));
  }
  if (path) {
    const open = el('a', 'link small', 'open');
    open.onclick = (e) => {
      e.preventDefault();
      host.postMessage({ t: it.text === 'Read' ? 'openFile' : 'openChange', path });
    };
    sum.append(open);
  }
  if (it.patch) sum.append(patchCounts(it.patch));
  sum.append(el('span', 'chev'));
  d.append(sum);
  const body = el('div', 'tool-body');
  if (it.text === 'TodoWrite' && Array.isArray(it.data?.todos)) {
    const ul = el('ul', 'todos');
    for (const t of it.data.todos) ul.append(el('li', `todo ${t.status}`, t.content));
    d.open = true;
    d.append(ul);
    return d;
  }
  if (it.text === 'AskUserQuestion' && Array.isArray(it.data?.questions)) {
    const answers = questionAnswers(it.data, it.output);
    const box = el('div', 'card question resolved');
    it.data.questions.forEach((q: any, i: number) => {
      const row = el('div', 'q-done');
      row.append(el('span', 'q-header', String(q.header ?? '')), el('span', 'q-text', String(q.question ?? '')),
        el('span', 'answer', answers[i] ? `→ ${answers[i]}` : it.done ? '(no answer)' : 'Waiting for your answer…'));
      box.append(row);
    });
    d.open = true;
    d.append(box);
    return d;
  }
  if (it.text === 'ExitPlanMode' && typeof it.data?.plan === 'string') {
    const p = el('div', 'plan');
    p.innerHTML = md(it.data.plan);
    body.append(p);
    if (it.isError && it.output) body.append(el('pre', 'mono out error', it.output));
    d.append(body);
    return d;
  }
  if (it.patch) {
    body.append(patchView(it.patch));
    if (!it.isError) d.open = true;
  } else {
    body.append(el('pre', 'mono', JSON.stringify(it.data, null, 2)));
  }
  if (it.output) body.append(el('pre', `mono out${it.isError ? ' error' : ''}`, it.output));
  d.append(body);
  return d;
}

/** An email Claude sent, replied to, forwarded or drafted through a mail connector (Gmail). Same card as the app's `EmailInfo`. */
type EmailInfo = { kind: string; to: string[]; cc: string[]; bcc: string[]; subject: string; body: string; attachments: { name: string; size?: number }[] };
const EMAIL_TOOL = /^mcp__.*gmail[^_]*__(send_message|reply|forward|create_draft|update_draft)$/i;

function emailInfo(it: Item): EmailInfo | null {
  const m = EMAIL_TOOL.exec(it.text);
  const d = it.data ?? {};
  if (!m || d._truncated) return null;
  const list = (k: string): string[] => (Array.isArray(d[k]) ? d[k].map(String).filter(Boolean) : []);
  const op = m[1].toLowerCase();
  const kind = op === 'reply' ? (d.replyAll ? 'Reply all' : 'Reply') : op === 'forward' ? 'Forward' : op.endsWith('draft') ? 'Draft'
    : d.draftId ? 'Sent draft' : d.replyThreadId || d.replyToMessageId ? 'Reply' : 'Sent';
  const text = String(d.body ?? d.forwardText ?? '').trim();
  return {
    kind,
    to: list('to'), cc: list('cc'), bcc: list('bcc'),
    subject: String(d.subject ?? '').trim(),
    body: text || htmlToText(String(d.htmlBody ?? '')),
    attachments: (Array.isArray(d.attachments) ? d.attachments : []).filter((a: any) => a && typeof a === 'object')
      .map((a: any) => ({ name: String(a.filename ?? 'attachment'), size: typeof a.size === 'number' ? a.size : undefined })),
  };
}

/** Plain text of an HTML email body, via an inert document (nothing runs or loads). */
function htmlToText(html: string): string {
  if (!html) return '';
  const doc = new DOMParser().parseFromString(html.replace(/<br\s*\/?>|<\/(p|div|li|h\d|tr)>/gi, '$&\n'), 'text/html');
  doc.querySelectorAll('script,style').forEach((n) => n.remove());
  doc.querySelectorAll('li').forEach((n) => n.prepend('• '));
  return (doc.body.textContent ?? '').replace(/\n{3,}/g, '\n\n').trim();
}

const fileSize = (b: number) => (b < 1024 ? `${b} B` : b < 1024 * 1024 ? `${Math.round(b / 1024)} KB` : `${(b / 1024 / 1024).toFixed(1)} MB`);

/** The email as Markdown, for the full-screen view (the same editor tab as a plan). */
function emailMarkdown(it: Item, e: EmailInfo): string {
  const esc = (t: string) => t.replace(/([\\`*_[\]<>#|])/g, '\\$1');
  const lines = [`# ${esc(e.subject || '(no subject)')}`, '', `*${!it.done ? 'Sending…' : it.isError ? 'Failed' : e.kind}*`, ''];
  for (const [label, who] of [['To', e.to], ['Cc', e.cc], ['Bcc', e.bcc]] as const) if (who.length) lines.push(`**${label}:** ${esc(who.join(', '))}  `);
  if (e.attachments.length) lines.push(`**Attachments:** ${e.attachments.map((a) => esc(a.name) + (a.size !== undefined ? ` (${fileSize(a.size)})` : '')).join(', ')}  `);
  // Plain-text body: escaped, every line break kept.
  lines.push('', '---', '', e.body ? e.body.split('\n').map((l) => esc(l) + '  ').join('\n') : '*(no body)*');
  if (it.isError && it.output) lines.push('', '---', '', `**Error:** ${esc(it.output)}`);
  return lines.join('\n') + '\n';
}

/** Mail-style card: status, To/Cc/Bcc, subject, body preview, attachments. */
function emailCard(it: Item, e: EmailInfo): HTMLElement {
  const state = !it.done ? 'run' : it.isError ? 'err' : e.kind === 'Draft' ? 'draft' : 'ok';
  const card = el('div', `email ${state}`);
  const top = el('div', 'email-top');
  const ico = el('span', 'email-ico');
  ico.innerHTML = svg(e.kind === 'Draft' ? I.noteEdit : I.send, 15);
  top.append(ico, el('span', 'email-status', !it.done ? (e.kind === 'Draft' ? 'Saving…' : 'Sending…') : it.isError ? 'Failed' : e.kind));
  const full = el('button', 'email-full');
  full.title = 'Open the email in an editor tab';
  full.innerHTML = svg(I.maximize, 13);
  full.onclick = () => openPlan(emailMarkdown(it, e), 'Email');
  top.append(full);
  card.append(top);
  const head = el('div', 'email-head');
  if (e.subject) head.append(el('div', 'email-subject', e.subject));
  for (const [label, who] of [['To', e.to], ['Cc', e.cc], ['Bcc', e.bcc]] as const) {
    if (!who.length) continue;
    const row = el('div', 'email-row');
    row.append(el('span', 'email-label', label), el('span', 'email-who', who.join(', ')));
    head.append(row);
  }
  card.append(head);
  if (e.body) {
    const long = e.body.split('\n').length > 4 || e.body.length > 280;
    const body = el('div', `email-body${long ? ' clamped' : ''}`, e.body);
    card.append(body);
    if (long) {
      const more = el('button', 'email-more', 'Show more');
      more.onclick = () => {
        const open = body.classList.toggle('clamped');
        more.textContent = open ? 'Show more' : 'Show less';
      };
      card.append(more);
    }
  }
  if (e.attachments.length) {
    const box = el('div', 'email-atts');
    for (const a of e.attachments) {
      const chip = el('span', 'email-att');
      chip.innerHTML = svg(I.file, 13);
      chip.append(el('span', '', a.name));
      if (a.size !== undefined) chip.append(el('span', 'dim', fileSize(a.size)));
      box.append(chip);
    }
    card.append(box);
  }
  if (it.isError && it.output) card.append(el('div', 'email-error', it.output));
  return card;
}

/** Label shown on a decided permission/plan card. */
function outcomeLabel(decision: string, plan: boolean, mode?: string, feedback = false): string {
  if (decision === 'deny') return plan ? (feedback ? 'Feedback sent' : 'Rejected') : 'Denied';
  if (plan) return `Approved${mode ? ` · ${MODE_LABEL[mode] ?? mode}` : ''}`;
  return decision === 'always' ? "Allowed · won't ask again" : 'Allowed';
}

/** A full-width action button: `primary`, `tonal`, `outline`, `danger`, `danger-fill` or `text`. */
function action(label: string, kind: string, onClick: () => void, opts: { sub?: string; n?: number } = {}): HTMLButtonElement {
  const b = el('button', `act ${kind}`);
  const main = el('span', 'act-label', label);
  if (opts.n !== undefined) b.append(el('span', 'n', String(opts.n)));
  const col = el('span', 'act-col');
  col.append(main);
  if (opts.sub) col.append(el('span', 'act-sub', opts.sub));
  b.append(col);
  b.onclick = onClick;
  return b;
}

/** Opens the plan in an editor tab (VS Code: Markdown preview; JetBrains: a scratch file). */
function openPlan(markdown: string, title?: string): void {
  host.postMessage({ t: 'openPlan', markdown, title });
}

function permissionCard(it: Item): HTMLElement {
  const d = it.data;
  const isPlan = d.kind === 'plan';
  const plan = String(d.input?.plan ?? '');
  const c = el('div', `card permission${it.resolution ? ' resolved' : ''}`);
  const head = el('div', 'card-title', isPlan ? (it.resolution ? 'Plan' : 'Plan ready for review') : `Allow ${it.text.startsWith('mcp__') ? toolSummary(it.text, {}) : it.text}?`);
  if (it.resolution) {
    const label = d.outcome ?? (it.resolution === 'deny' ? (isPlan ? 'Not approved' : 'Denied') : isPlan ? 'Approved' : 'Allowed');
    head.append(el('span', `status-chip ${it.resolution === 'deny' ? 'deny' : 'allow'}`, label));
  }
  if (isPlan) {
    const open = el('button', 'link open-plan', 'Open full plan');
    open.title = 'Open the plan in an editor tab';
    open.onclick = () => openPlan(plan);
    head.append(open);
  }
  c.append(head);
  if (isPlan) {
    const p = el('div', `plan${it.resolution ? ' collapsed' : ''}`);
    p.innerHTML = md(plan);
    c.append(p);
  } else {
    c.append(d.patch ? patchView(d.patch) : el('pre', 'mono', toolSummary(it.text, d.input) || JSON.stringify(d.input, null, 2)));
    if (d.decisionReason) c.append(el('div', 'dim', d.decisionReason));
  }
  if (it.resolution) return c;

  const box = el('div', 'choices');
  c.append(box);
  const respond = async (decision: string, message?: string, mode?: string) => {
    box.querySelectorAll('button, textarea').forEach((b) => ((b as HTMLButtonElement).disabled = true));
    try {
      await rpc('permission.respond', { sessionId: S.sessionId, id: it.id, decision, message, mode });
      it.resolution = decision === 'deny' ? 'deny' : 'allow';
      it.data = { ...it.data, outcome: outcomeLabel(decision, isPlan, mode, decision === 'deny' && !!message && !message.startsWith('The user rejected')) };
      renderItem(it);
    } catch (e: any) {
      notify(friendly(e));
      box.querySelectorAll('button, textarea').forEach((b) => ((b as HTMLButtonElement).disabled = false));
    }
  };
  /** Number keys pick the numbered buttons while the card has focus. */
  let keys: Array<() => void> = [];

  const feedbackStep = (placeholder: string, sendLabel: string, required: boolean, send: (text: string) => void) => {
    box.innerHTML = '';
    keys = [];
    const fb = el('textarea', 'feedback') as HTMLTextAreaElement;
    fb.placeholder = placeholder;
    const row = el('div', 'choice-row');
    const cancel = action('Cancel', 'text', () => (isPlan ? planStep() : permStep()));
    const go = action(sendLabel, required ? 'primary' : 'danger-fill', () => send(fb.value.trim()));
    go.disabled = required;
    fb.oninput = () => (go.disabled = required && !fb.value.trim());
    fb.onkeydown = (e) => {
      e.stopPropagation();
      if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && !go.disabled) go.click();
      if (e.key === 'Escape') cancel.click();
    };
    row.append(cancel, go);
    box.append(fb, row);
    fb.focus();
  };

  const planStep = () => {
    box.innerHTML = '';
    const def = !S.defaultMode || S.defaultMode === 'plan' ? 'acceptEdits' : S.defaultMode;
    const alt = def === 'default' ? 'acceptEdits' : 'default';
    const approve = () => respond('allow', undefined, def);
    const approveAlt = () => respond('allow', undefined, alt);
    const revise = () => feedbackStep('What should change in the plan?', 'Send feedback', true, (t) => respond('deny', t));
    const reject = () => {
      box.innerHTML = '';
      keys = [];
      box.append(el('div', 'confirm-title', 'Stop and discard this plan?'), el('div', 'dim', 'Claude stops and waits for new instructions.'));
      const row = el('div', 'choice-row');
      row.append(action('Keep it', 'outline', planStep), action('Reject plan', 'danger-fill', () => respond('deny', 'The user rejected the plan. Stop and wait for new instructions.')));
      box.append(row);
    };
    keys = [approve, approveAlt, revise, reject];
    const row = el('div', 'choice-row');
    row.append(action('Revise…', 'outline', revise, { n: 3 }), action('Reject', 'danger', reject, { n: 4 }));
    box.append(
      action('Approve', 'primary', approve, { n: 1, sub: `then: ${MODE_LABEL[def] ?? def}` }),
      action(alt === 'default' ? 'Approve, ask before each edit' : 'Approve, edit automatically', 'tonal', approveAlt, { n: 2 }),
      row,
    );
  };

  const permStep = () => {
    box.innerHTML = '';
    const allow = () => respond('allow');
    const always = () => respond('always');
    const deny = () => respond('deny');
    const explain = () => feedbackStep('Tell Claude what to do instead (optional)', 'Deny', false, (t) => respond('deny', t || undefined));
    keys = d.canAlways ? [allow, always, deny] : [allow, deny];
    box.append(action('Yes', 'primary', allow, { n: 1 }));
    if (d.canAlways) box.append(action("Yes, and don't ask again", 'tonal', always, { n: 2 }));
    const row = el('div', 'choice-row');
    row.append(action('No', 'danger', deny, { n: d.canAlways ? 3 : 2 }), action('No, explain…', 'outline', explain));
    box.append(row);
  };

  isPlan ? planStep() : permStep();
  c.tabIndex = 0;
  c.onkeydown = (e) => {
    const n = Number(e.key);
    if (Number.isInteger(n) && n >= 1 && n <= keys.length) {
      e.preventDefault();
      keys[n - 1]();
    }
  };
  return c;
}

/** Per-card answer state, kept across re-renders of the same question item. */
interface QuestionState { tab: number; chosen: Array<Set<string>>; other: string[]; sending: boolean }
const questionState = new WeakMap<Item, QuestionState>();

/**
 * AskUserQuestion, one question at a time like Claude Code: header tabs (✓ once answered), then a
 * Submit tab that reviews the answers. Single-select picks advance to the next tab; number keys pick
 * options and ←/→ switch tabs while the card has focus.
 */
function questionCard(it: Item): HTMLElement {
  const qs: any[] = it.data.questions ?? [];
  const c = el('div', `card question${it.resolution ? ' resolved' : ''}`);
  if (it.resolution) {
    // The AskUserQuestion row above already shows the answers: don't repeat them.
    if (S.items.some((x) => x.kind === 'tool' && x.text === 'AskUserQuestion')) {
      c.hidden = true;
      return c;
    }
    if (it.resolution === 'deny') c.append(el('span', 'status-chip deny', 'Skipped'));
    for (const q of qs) {
      const row = el('div', 'q-done');
      row.append(el('span', 'q-header', String(q.header ?? '')), el('span', 'q-text', q.question), el('span', 'answer', `→ ${it.data.answers?.[q.question] || '(no answer)'}`));
      c.append(row);
    }
    return c;
  }

  let st = questionState.get(it);
  if (!st) {
    st = { tab: 0, chosen: qs.map(() => new Set<string>()), other: qs.map(() => ''), sending: false };
    questionState.set(it, st);
  }
  const s = st;
  const single = qs.length === 1;
  const submitTab = single ? -1 : qs.length;
  const answerOf = (i: number) => s.other[i].trim() || [...s.chosen[i]].join(', ');
  const answered = (i: number) => answerOf(i) !== '';
  const allAnswered = () => qs.every((_, i) => answered(i));

  const submit = async () => {
    if (s.sending || !allAnswered()) return;
    s.sending = true;
    render();
    const answers: Record<string, string> = {};
    qs.forEach((q, i) => (answers[q.question] = answerOf(i)));
    try {
      await rpc('question.answer', { sessionId: S.sessionId, id: it.id, answers });
      it.resolution = 'allow';
      it.data = { ...it.data, answers };
      // Show the answers on the AskUserQuestion row right away (its result arrives later).
      const row = [...S.items].reverse().find((x) => x.kind === 'tool' && x.text === 'AskUserQuestion' && !x.done);
      if (row) {
        row.data = { ...row.data, answers };
        renderItem(row);
      }
      renderItem(it);
    } catch (e: any) {
      s.sending = false;
      render();
      notify(friendly(e));
    }
  };
  const go = (tab: number) => {
    s.tab = Math.max(0, Math.min(single ? 0 : submitTab, tab));
    render();
    c.focus({ preventScroll: true });
  };
  const next = () => (single ? void submit() : go(s.tab + 1));
  const skip = async () => {
    if (s.sending) return;
    s.sending = true;
    try {
      await rpc('question.decline', { sessionId: S.sessionId, id: it.id });
      it.resolution = 'deny';
      renderItem(it);
    } catch (e: any) {
      s.sending = false;
      notify(friendly(e));
    }
  };

  function render(): void {
    c.innerHTML = '';
    const top = el('div', 'q-top');
    top.append(el('span', 'q-top-title', single ? 'Claude has a question' : `Claude has ${qs.length} questions`));
    const sk = button('Skip', 'link', () => void skip());
    sk.title = 'Skip: Claude continues with its best judgment';
    top.append(sk);
    c.append(top);
    if (!single) {
      const tabs = el('div', 'q-tabs');
      qs.forEach((q, i) => {
        const t = el('button', `q-tab${i === s.tab ? ' on' : ''}${answered(i) ? ' done' : ''}`);
        t.append(el('span', 'tick', answered(i) ? '✓' : String(i + 1)), el('span', '', String(q.header || `Question ${i + 1}`)));
        t.onclick = () => go(i);
        tabs.append(t);
      });
      const t = el('button', `q-tab submit${s.tab === submitTab ? ' on' : ''}`, 'Submit');
      t.onclick = () => go(submitTab);
      tabs.append(t);
      c.append(tabs);
    }

    if (s.tab === submitTab) {
      c.append(el('div', 'card-title', 'Review your answers'));
      const list = el('div', 'q-review');
      qs.forEach((q, i) => {
        const row = el('button', `q-done${answered(i) ? '' : ' missing'}`);
        row.append(el('span', 'q-header', String(q.header ?? '')), el('span', 'q-text', q.question), el('span', 'answer', answered(i) ? `→ ${answerOf(i)}` : 'Not answered yet'));
        row.onclick = () => go(i);
        list.append(row);
      });
      const actions = el('div', 'actions');
      const back = button('Back', 'secondary', () => go(s.tab - 1));
      const send = button(s.sending ? 'Submitting…' : 'Submit answers', '', () => void submit());
      send.disabled = s.sending || !allAnswered();
      actions.append(back, send);
      c.append(list, actions);
      return;
    }

    const i = s.tab;
    const q = qs[i];
    if (single && q.header) c.append(el('div', 'q-header', String(q.header).toUpperCase()));
    c.append(el('div', 'card-title', q.question));
    const list = el('div', 'choices');
    (q.options ?? []).forEach((o: any, n: number) => {
      const on = s.chosen[i].has(o.label);
      const b = el('button', `choice q-opt${on ? ' on' : ''}${q.multiSelect ? ' multi' : ''}`);
      const num = el('span', 'n');
      if (q.multiSelect) num.innerHTML = on ? ICON_CHECKBOX_ON : ICON_CHECKBOX;
      else num.textContent = String(n + 1);
      b.append(num);
      const txt = el('span', 'label');
      const rec = /\s*\(recommended\)\s*$/i;
      const lab = el('span', 'q-label', String(o.label).replace(rec, ''));
      if (rec.test(String(o.label))) {
        lab.append(el('span', 'pill recommended', 'Recommended'));
        b.classList.add('rec');
      }
      txt.append(lab);
      if (o.description) txt.append(el('span', 'q-desc', o.description));
      b.append(txt);
      b.onclick = () => {
        if (q.multiSelect) {
          if (on) s.chosen[i].delete(o.label);
          else s.chosen[i].add(o.label);
          s.other[i] = '';
          render();
          c.focus({ preventScroll: true });
        } else {
          s.chosen[i] = new Set([o.label]);
          s.other[i] = '';
          next();
        }
      };
      list.append(b);
    });
    const other = el('input', 'other') as HTMLInputElement;
    other.placeholder = 'Type your own answer (Enter to continue)';
    // Collapsed to a row until clicked, so the options stay the focus.
    const otherRow = el('button', 'other-row');
    otherRow.innerHTML = `${ICON_EDIT}<span>Type your own answer</span>`;
    const showOther = !!s.other[i];
    other.hidden = !showOther;
    otherRow.hidden = showOther;
    otherRow.onclick = () => {
      otherRow.hidden = true;
      other.hidden = false;
      other.focus();
    };
    other.value = s.other[i];
    other.oninput = () => {
      s.other[i] = other.value;
      if (other.value.trim()) s.chosen[i].clear();
      if (s.chosen[i].size) return;
      list.querySelectorAll('.q-opt.on').forEach((x) => {
        x.classList.remove('on');
        if (q.multiSelect) x.querySelector('.n')!.innerHTML = ICON_CHECKBOX;
      });
    };
    other.onkeydown = (e) => {
      e.stopPropagation(); // keep number keys / arrows for typing
      if (e.key === 'Enter' && other.value.trim()) {
        e.preventDefault();
        next();
      }
    };
    const actions = el('div', 'actions');
    if (!single && i > 0) actions.append(button('Back', 'secondary', () => go(i - 1)));
    if (single) {
      const send = button(s.sending ? 'Submitting…' : 'Submit', '', () => void submit());
      send.disabled = s.sending || !answered(0);
      actions.append(send);
    } else {
      const nb = button(i === qs.length - 1 ? 'Review' : 'Next', q.multiSelect ? '' : 'secondary', () => go(i + 1));
      nb.disabled = !answered(i);
      actions.append(nb);
    }
    c.append(list, otherRow, other, actions);
  }

  c.tabIndex = 0;
  c.onkeydown = (e) => {
    if (s.tab === submitTab) {
      if (e.key === 'ArrowLeft') go(s.tab - 1);
      else if (e.key === 'Enter') void submit();
      return;
    }
    const q = qs[s.tab];
    const n = Number(e.key);
    if (Number.isInteger(n) && n >= 1 && n <= (q.options ?? []).length) {
      e.preventDefault();
      (c.querySelectorAll('.q-opt')[n - 1] as HTMLButtonElement | undefined)?.click();
    } else if (e.key === 'ArrowRight' && !single && answered(s.tab)) go(s.tab + 1);
    else if (e.key === 'ArrowLeft' && !single) go(s.tab - 1);
  };
  render();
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
  renderWelcome();
}

function apply(ev: any): void {
  const d = ev.data ?? {};
  switch (ev.type) {
    case 'session.state': {
      const wasBusy = isBusy();
      S.sessionState = d.state;
      if (!isBusy()) busySince = undefined;
      else if (!wasBusy) busySince = Date.now();
      if (d.state === 'idle' && S.streaming) {
        S.streaming.streaming = false;
        renderItem(S.streaming);
        S.streaming = undefined;
      }
      break;
    }
    case 'session.init':
      S.slash = d.slashCommands ?? [];
      break;
    case 'session.settings':
      S.settings = d;
      break;
    case 'user.message':
      add({ kind: 'user', text: d.text ?? '', data: { files: d.files, images: d.images, uploads: d.uploads, attachments: d.attachments } });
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
      if (d.subagent) {
        // A subagent's step: kept under its Task/Agent row (dropped if that row isn't here).
        const parent = S.byId.get(d.parentId);
        if (!parent || !d.id || S.childById.has(d.id)) break;
        const child: Item = { kind: 'tool', id: d.id, text: d.name ?? 'tool', data: d.input ?? {}, patch: d.patch, startedAt: Date.now() };
        (parent.children ??= []).push(child);
        if (typeof d.model === 'string') parent.data._runModel = d.model;
        S.childById.set(d.id, { it: child, parent });
        renderItem(parent);
        break;
      }
      S.streaming = undefined;
      add({ kind: 'tool', id: d.id, text: d.name ?? 'tool', data: d.input ?? {}, patch: d.patch, startedAt: Date.now() });
      break;
    case 'tool.result': {
      const sub = S.childById.get(d.id);
      const it = S.byId.get(d.id) ?? sub?.it;
      if (it) {
        it.output = d.output;
        it.isError = !!d.isError;
        it.done = true;
        it.endedAt = Date.now();
        if (d.patch) it.patch = d.patch;
        it.shots = d.attachments;
        renderItem(sub ? sub.parent : it);
      }
      break;
    }
    case 'tool.files': {
      const sub = S.childById.get(d.id);
      const it = S.byId.get(d.id) ?? sub?.it;
      if (it) {
        it.files = d.files ?? [];
        it.moreFiles = d.more ?? 0;
        if (!sub) renderItem(it);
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
  S.childById.clear();
  S.streaming = undefined;
  messages.innerHTML = '';
  renderWelcome();
  updateJump();
}

/** Loads a session: full conversation from Claude Code's transcript, then pending requests. */
let loads = 0;
async function loadSession(summary: any): Promise<void> {
  // The host can send `init` twice while the panel opens: only the latest load fills the chat,
  // otherwise both replies land in it and every message shows twice.
  const load = ++loads;
  resetChat();
  S.sessionId = summary.id;
  S.title = summary.title ?? '';
  S.sessionState = summary.state ?? 'idle';
  busySince = undefined;
  if (summary.settings) S.settings = summary.settings;
  S.followHint = undefined;
  S.loading = true;
  renderChrome();
  try {
    const t: any[] = await rpc('session.transcript', { id: summary.id });
    if (load !== loads) return;
    if (t.length) {
      for (const m of t) {
        if (m.kind === 'tool') add({ kind: 'tool', id: m.id, text: m.name, data: m.input ?? {}, output: m.output, isError: m.isError, done: true, patch: m.patch, files: m.changed, moreFiles: m.more, shots: m.attachments });
        else add({ kind: m.kind, text: m.text ?? '', data: { files: m.files, images: m.images, uploads: m.uploads, attachments: m.attachments } });
      }
    } else {
      const h: any[] = await rpc('session.history', { id: summary.id, limit: 300 });
      if (load !== loads) return;
      for (const ev of h) apply(ev);
    }
    for (const p of summary.pending ?? []) apply({ type: p.type, data: p });
  } catch (e: any) {
    if (load === loads) notify(`Rift: ${friendly(e)}`);
  } finally {
    if (load === loads) {
      S.loading = false;
      renderChrome();
      scrollToBottom(true);
    }
  }
}

async function openProject(): Promise<void> {
  if (!S.project || S.conn !== 'connected') return;
  try {
    if (!S.general) await rpc('projects.open', { path: S.project });
    const s = await rpc('session.resumeLast', { project: S.project });
    await loadSession(s);
  } catch (e: any) {
    resetChat();
    const msg = e.code === 'FORBIDDEN' ? `Rift isn't allowed to open this folder. Add it (or a parent folder) to the allowed folders in the Rift desktop app, or to "allowedRoots" in ~/.rift/config.json.` : friendly(e);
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
    notify(friendly(e));
  }
}

async function newSession(): Promise<void> {
  if (!S.project) return;
  try {
    const s = await rpc('session.start', { project: S.project });
    await loadSession(s);
  } catch (e: any) {
    notify(friendly(e));
  }
}

async function send(): Promise<void> {
  const text = input.value.trim();
  if ((!text && !S.images.length) || !S.sessionId) return;
  const files = outgoingFiles();
  const kept = S.files;
  const keptImages = S.images;
  const images = S.images.map(({ mediaType, data }) => ({ mediaType, data }));
  input.value = '';
  S.files = [];
  S.images = [];
  closeMenu();
  autosize();
  updateSend();
  renderAttachments();
  try {
    await rpc('session.send', { id: S.sessionId, text, images: images.length ? images : undefined, files: files.length ? files : undefined });
  } catch (e: any) {
    S.files = kept;
    S.images = keptImages;
    renderAttachments();
    input.value = text;
    updateSend();
    if (e.code === 'NO_CLAUDE') {
      S.claude = 'missing';
      renderChrome();
      void checkClaude();
    } else notify(friendly(e));
  }
}

// ---------------------------------------------------------------------------------------------
// composer

function autosize(): void {
  input.style.height = 'auto';
  input.style.height = `${Math.min(input.scrollHeight, 240)}px`;
}

input.addEventListener('input', () => {
  spin(4);
  autosize();
  updateSend();
  void updateMention();
  void updateSlash();
});
input.addEventListener('keydown', (e) => {
  if (S.menu === 'slash' && S.commands.items.length) {
    const C = S.commands;
    const n = C.items.length;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      C.index = (C.index + (e.key === 'ArrowDown' ? 1 : n - 1)) % n;
      renderSlashMenu();
      return;
    }
    if ((e.key === 'Enter' && !e.shiftKey) || e.key === 'Tab') {
      e.preventDefault();
      pickSlash(C.items[C.index]);
      return;
    }
  }
  if (S.menu === 'mention' && S.mention.items.length) {
    const n = S.mention.items.length;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      S.mention.index = (S.mention.index + (e.key === 'ArrowDown' ? 1 : n - 1)) % n;
      renderMentionMenu();
      return;
    }
    if (e.key === 'Enter' || e.key === 'Tab') {
      e.preventDefault();
      pickMention(S.mention.items[S.mention.index]);
      return;
    }
  }
  if (e.key === 'Escape' && S.menu) {
    e.preventDefault();
    closeMenu();
    return;
  }
  if (e.key === 'Tab' && e.shiftKey) {
    // Shift+Tab cycles modes, like Claude Code.
    e.preventDefault();
    const i = MODES.indexOf(S.settings.permissionMode as any);
    void configure({ permissionMode: MODES[(i + 1) % MODES.length] });
    return;
  }
  if (e.key === 'Backspace' && !input.value && (S.files.length || S.images.length)) {
    if (S.images.length) S.images.pop();
    else S.files.pop();
    renderAttachments();
    updateSend();
    return;
  }
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
    e.preventDefault();
    void send();
  }
});
$('send').onclick = () => void send();
// Text pastes natively; screenshots and copied images become attachments.
input.addEventListener('paste', (e) => {
  const blobs = [...(e.clipboardData?.items ?? [])]
    .filter((i) => i.kind === 'file' && i.type.startsWith('image/'))
    .map((i) => i.getAsFile())
    .filter((f): f is File => !!f);
  if (!blobs.length) return;
  e.preventDefault();
  void addImages(blobs);
});
$('attachBtn').onclick = () => host.postMessage({ t: 'pickFiles' });
$('slashBtn').onclick = openSlash;
$('usageBtn').onclick = (e) => {
  e.stopPropagation();
  showUsageMenu();
};
$('modeBtn').onclick = (e) => {
  e.stopPropagation();
  showModeMenu();
};
$('modelBtn').onclick = (e) => {
  e.stopPropagation();
  void showModelMenu();
};
$('menu').onclick = (e) => e.stopPropagation();
document.addEventListener('click', () => S.menu && S.menu !== 'mention' && S.menu !== 'slash' && closeMenu());
input.addEventListener('blur', () => (S.menu === 'mention' || S.menu === 'slash') && setTimeout(closeMenu, 100));
$('jump').onclick = () => scrollToBottom(true);
$('stop').onclick = () => S.sessionId && rpc('session.interrupt', { id: S.sessionId }).catch((e) => notify(friendly(e)));

// ---------------------------------------------------------------------------------------------
// messages from the extension host

window.addEventListener('message', (e) => {
  const m = e.data;
  switch (m.t) {
    case 'fileIcons':
      onFileIcons(m);
      return;
    case 'fileIconsReset':
      onFileIconsReset();
      return;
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
      S.general = m.general === true;
      S.projectName = m.projectName ?? '';
      if (m.hello?.host?.home) S.home = m.hello.host.home;
      S.conn = m.state;
      S.connError = m.error;
      if (m.hello?.quota) S.quota = m.hello.quota;
      if (m.hello && 'claude' in m.hello) S.claude = m.hello.claude;
      if (typeof m.hello?.settings?.permissionMode === 'string') S.defaultMode = m.hello.settings.permissionMode;
      if (S.conn === 'connected' && (claudeProblem() || S.claude === 'unknown')) void checkClaude();
      if (notificationsOn === undefined && typeof m.hello?.settings?.notifications === 'boolean') notificationsOn = m.hello.settings.notifications;
      renderMute();
      renderChrome();
      if (S.conn === 'connected' && (projectChanged || reconnected || !S.sessionId)) void openProject();
      if (reconnected) {
        S.models = [];
        void loadUsage();
        rpc('settings.get').then((st) => { notificationsOn = st.notifications; renderMute(); }, () => {});
      }
      return;
    }
    case 'event': {
      const ev = m.ev;
      if (ev.type === 'quota.state') {
        S.quota = ev.data;
        renderChrome();
        return;
      }
      if (ev.type === 'settings.changed') {
        notificationsOn = ev.data?.notifications;
        renderMute();
        return;
      }
      if (ev.type === 'usage.updated') {
        acceptUsage(ev.data);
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
    case 'editor':
      S.editorFile = m.file ?? undefined;
      if (S.editorFile?.path !== S.editorDismissed) S.editorDismissed = undefined;
      renderAttachments();
      return;
    case 'attach':
      addFiles(m.files ?? []);
      return;
    case 'action':
      if (m.name === 'newSession') void newSession();
      if (m.name === 'openSession') void openSession(m.session);
      return;
  }
});

renderChrome();
host.postMessage({ t: 'ready' });

// ---------------------------------------------------------------------------
// subagents: steps under the Task/Agent row, a strip above the composer and a popover

const isSubagentTool = (name: string): boolean => name === 'Agent' || name === 'Task';

/** Task/Agent calls since the user's last message: the current turn's subagents. */
function currentSubagents(): Item[] {
  const out: Item[] = [];
  for (let i = S.items.length - 1; i >= 0; i--) {
    const it = S.items[i];
    if (it.kind === 'user') break;
    if (it.kind === 'tool' && isSubagentTool(it.text)) out.unshift(it);
  }
  return out;
}

function stepLabel(c: Item): string {
  const p = c.patch?.path ?? c.data?.file_path ?? c.data?.notebook_path;
  switch (c.text) {
    case 'Read':
      return `Read ${baseName(p ?? '')}`;
    case 'Edit': case 'MultiEdit': case 'Write': case 'NotebookEdit':
      return `${c.text} ${baseName(p ?? '')}${c.patch ? `  +${c.patch.added} −${c.patch.removed}` : ''}`;
    case 'Grep': case 'Glob':
      return `${c.text} ${c.data?.pattern ?? ''}`;
    case 'Bash':
      return `$ ${String(c.data?.description ?? c.data?.command ?? '').split('\n')[0]}`;
    default:
      return `${c.text.startsWith('mcp__') ? 'Rift' : c.text} ${toolSummary(c.text, c.data)}`;
  }
}

/** Last steps while running, a count summary once done. */
function subagentSteps(it: Item): HTMLElement {
  const steps = it.children ?? [];
  const box = el('div', 'sub-steps');
  if (it.done) {
    const n = (f: (c: Item) => boolean) => steps.filter(f).length;
    const reads = n((c) => c.text === 'Read');
    const searches = n((c) => c.text === 'Grep' || c.text === 'Glob');
    const edits = n((c) => ['Edit', 'MultiEdit', 'Write', 'NotebookEdit'].includes(c.text));
    const other = steps.length - reads - searches - edits;
    const parts = [
      reads ? `Read ${reads} file${reads === 1 ? '' : 's'}` : '',
      searches ? `${searches} search${searches === 1 ? '' : 'es'}` : '',
      edits ? `${edits} edit${edits === 1 ? '' : 's'}` : '',
      other ? `${other} other step${other === 1 ? '' : 's'}` : '',
    ].filter(Boolean);
    box.append(el('div', 'sub-step dim', `└ ${parts.join(' · ')}`));
    return box;
  }
  const recent = steps.slice(-6);
  if (steps.length > recent.length) box.append(el('div', 'sub-step dim', `… ${steps.length - recent.length} earlier steps`));
  for (const c of recent) {
    const r = el('div', `sub-step${c.done ? ' dim' : ''}`);
    r.append(toolIcon(c.text, !c.done ? 'run' : c.isError ? 'err' : 'ok'), el('span', '', stepLabel(c)));
    box.append(r);
  }
  return box;
}

function subagentRow(it: Item): HTMLElement {
  const w = el('div', 'subagent');
  w.append(toolCard(it), subagentSteps(it));
  return w;
}

function elapsed(it: Item): string {
  if (!it.startedAt) return '';
  const s = Math.floor(((it.endedAt ?? (it.done ? it.startedAt : Date.now())) - it.startedAt) / 1000);
  if (it.done && !it.endedAt) return '';
  return s >= 60 ? `${Math.floor(s / 60)}m ${s % 60}s` : `${s}s`;
}

let subTimer: ReturnType<typeof setInterval> | undefined;

function renderSubagents(): void {
  const bar = $('subagents');
  const all = currentSubagents();
  const running = all.filter((x) => !x.done).length;
  if (!all.length) {
    bar.style.display = 'none';
    if (S.menu === 'subagents') closeMenu();
  } else {
    bar.style.display = 'flex';
    bar.innerHTML = `<span class="sub-ic${running ? ' run' : ''}">${svg(I.multiAgent, 15)}</span>`;
    bar.append(el('b', '', `${all.length} subagent${all.length === 1 ? '' : 's'}`), el('span', 'dim', running ? ` · ${running} running` : ' · all done'), el('span', 'spacer'), el('span', 'link small', 'View'));
    bar.onclick = (e) => {
      e.stopPropagation();
      if (S.menu === 'subagents') closeMenu();
      else renderSubagentsMenu();
    };
  }
  if (S.menu === 'subagents') renderSubagentsMenu();
  // Elapsed times tick while the popover is open and something runs.
  const tick = S.menu === 'subagents' && running > 0;
  if (tick && !subTimer) subTimer = setInterval(() => (S.menu === 'subagents' ? renderSubagentsMenu() : undefined), 1000);
  if (!tick && subTimer) {
    clearInterval(subTimer);
    subTimer = undefined;
  }
}

function renderSubagentsMenu(): void {
  const all = currentSubagents();
  const list = [...all.filter((x) => !x.done), ...all.filter((x) => x.done)];
  const m = openMenu('subagents');
  m.onclick = (e) => e.stopPropagation();
  m.append(el('div', 'mhead', `Subagents · ${all.length - all.filter((x) => x.done).length} running`));
  for (const s of list) {
    const card = el('div', 'sub-card');
    const top = el('div', 'sub-top');
    top.append(el('span', `sub-dot ${!s.done ? 'run' : s.isError ? 'err' : 'ok'}`), el('span', 'sub-type', String(s.data?.subagent_type ?? 'general-purpose')));
    const subModel = s.data?._runModel ?? s.data?.model;
    if (typeof subModel === 'string' && subModel) top.append(el('span', 'dim', prettyModel(subModel)));
    top.append(el('span', 'spacer'));
    const steps = s.children?.length ?? 0;
    top.append(el('span', 'dim', [elapsed(s), `${steps} step${steps === 1 ? '' : 's'}`].filter(Boolean).join(' · ')));
    card.append(top, el('div', 'sub-desc', String(s.data?.description ?? s.data?.prompt ?? 'Subagent').split('\n')[0]));
    const last = s.children?.[s.children.length - 1];
    if (!s.done && last) card.append(el('div', 'sub-now', `▸ ${stepLabel(last)}`));
    if (s.done && s.output) {
      const summary = s.output.trim().split('\n').filter((l) => l.trim()).slice(0, 3).join('\n');
      if (summary) card.append(el('div', 'sub-sum', summary));
    }
    m.append(card);
  }
}
