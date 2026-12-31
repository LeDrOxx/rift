/** Types shared by the main process, the preload bridge and the renderer. */

export type StepStatus = 'ok' | 'action' | 'waiting' | 'optional' | 'skipped';

/** One line of `rift setup --json` (see agent/src/setup.ts). */
export interface SetupStep {
  step: string;
  status: StepStatus;
  message: string;
  url?: string;
  code?: string;
  detail?: { command: string[]; output: string };
  preview?: 'web' | 'android' | 'ios';
}

export type AgentState = 'running' | 'stopped' | 'not-installed' | 'starting' | 'stopping' | 'dev';

export interface RunningDevice {
  id: string;
  name: string;
  platform: 'ios' | 'android';
  /** Asked to shut down, not gone yet (an emulator takes a while to save its state). */
  closing?: boolean;
}

export interface AgentInfo {
  state: AgentState;
  version?: string;
  bundledVersion?: string;
  /** From the admin `/status`. */
  status?: {
    agentVersion: string;
    connections: number;
    sessions: number;
    running?: number;
    startedAt?: number;
    port?: number;
    quota?: QuotaInfo;
  };
  /** Phones connected right now (from the admin `/connections`), one per device. */
  phones?: { name: string; viaTailnet: boolean }[];
  /** Simulators and emulators running now (from the admin `/running-devices`). */
  devices?: RunningDevice[];
  error?: string;
}

export interface UsageWindow {
  key: string;
  label: string;
  usedPercent: number;
  resetsAt?: number;
  severity?: string;
}

/** Plan usage from the admin `/usage` (agent/src/usage.ts). */
export interface UsageSnapshot {
  available: boolean;
  subscription?: string;
  windows: UsageWindow[];
  extraUsageEnabled?: boolean;
  fetchedAt: number;
  error?: string;
  stale?: boolean;
}

export interface QuotaInfo {
  status: 'ok' | 'warning' | 'exhausted' | string;
  resetsAt?: number;
  utilization?: number;
  reason?: string;
}

export interface PairLink {
  url: string;
  host: string;
  qrSvg: string;
}

export interface PairedDevice {
  id: string;
  name: string;
  revoked: number;
  created_at: number;
  last_seen?: number;
}

export interface Connection {
  id: string;
  client: 'phone' | 'vscode' | 'jetbrains' | 'desktop';
  deviceId?: string;
  deviceName?: string;
  connectedAt: number;
  viaTailnet: boolean;
  rttMs?: number;
  foreground: boolean;
}

/** A chat with Claude in the home folder (no project), started from the phone or here. */
export interface FreeChat {
  id: string;
  sdkSessionId?: string;
  title?: string;
  state: string;
  updatedAt: number;
  origin: 'rift' | 'desk';
}

export interface StreamPeer {
  connId: string;
  peerId: string;
  deviceId?: string;
  deviceName?: string;
  state: string;
  framesSent: number;
  bytesSent: number;
  rttMs?: number;
  local?: string;
  remote?: string;
}

export interface StreamsInfo {
  source: { kind?: string; device?: string; project?: string; width: number; height: number };
  tailscaleIp?: string;
  peers: StreamPeer[];
}

export type PreviewTarget = 'web' | 'android' | 'ios';

export interface PreviewCheckResult {
  ok: boolean;
  target: PreviewTarget;
  device?: string;
  startMs?: number;
  frames: number;
  keyframes: number;
  rtpPackets: number;
  kb: number;
  width?: number;
  height?: number;
  inputOk?: boolean;
  error?: string;
  code?: string;
  at?: number;
}

export type UpdateState =
  | { state: 'disabled'; reason: string }
  | { state: 'idle' | 'checking' | 'none' }
  | { state: 'available' | 'downloading'; version: string; percent?: number }
  | { state: 'ready'; version: string }
  | { state: 'error'; message: string };

/** A saved action (agent/src/actions.ts). */
export interface Action {
  id: string;
  name: string;
  icon: string;
  kind: 'control' | 'script' | 'shortcut';
  control?: string;
  arg?: string;
  script?: string;
  /** The user's own script file; it runs instead of `script`. */
  file?: string;
  shortcut?: string;
  cwd?: string;
  /** Scripts only; no limit when absent or null. */
  timeoutSec?: number | null;
  /** Scripts only: runs in a terminal window. */
  window?: boolean;
  confirm: boolean;
  pinned: boolean;
  widget: boolean;
  draft?: boolean;
  run?: ActionRun;
}

export interface ScriptFile {
  path: string;
  content: string;
  truncated: boolean;
}

export interface ActionRun {
  state: 'running' | 'done' | 'failed' | 'stopped';
  startedAt: number;
  endedAt?: number;
  error?: string;
  /** What the script turned out to need, also while it still runs. */
  warning?: string;
  /** It runs in a terminal window. */
  window?: boolean;
  /** `actionInput` can type into it. */
  input?: boolean;
  /** It seems to wait for an answer. */
  waiting?: boolean;
}

/** Sound, lock and display now; a field is missing when the computer can't tell. */
export interface ControlState {
  muted?: boolean;
  volume?: number;
  locked?: boolean;
  displayOff?: boolean;
}

export interface ActionList {
  actions: Action[];
  /** Missing from agents before 0.3.8. */
  state?: ControlState;
  /** Built-in controls this computer supports. */
  controls: string[];
  shell: 'zsh' | 'bash' | 'powershell';
  shortcuts: boolean;
  /** Whether scripts can run in a terminal window. */
  window?: boolean;
}

export interface Settings {
  launchAtLogin: boolean;
  previewMode?: 'mobile' | 'web' | 'both';
  /** Let Claude start subagents in new chats (agent setting). */
  subagents?: boolean;
}

export interface AppInfo {
  version: string;
  platform: NodeJS.Platform;
  /** Shown in the UI as "your Mac" / "your PC". */
  computer: 'Mac' | 'PC';
}

/** What the preload script exposes as `window.rift`. */
export interface RiftApi {
  app(): Promise<AppInfo>;
  agent(): Promise<AgentInfo>;
  agentAction(action: 'install' | 'start' | 'stop' | 'restart' | 'update'): Promise<AgentInfo>;
  runSetup(fix: boolean | 'reset-serve'): Promise<SetupStep[]>;
  /** Asks first (the dialog explains what a reset removes), then resets and turns Serve on. */
  resetServe(): Promise<SetupStep[] | undefined>;
  onSetupStep(cb: (s: SetupStep) => void): () => void;
  pairLink(): Promise<PairLink>;
  tailscaleQr(): Promise<string>;
  devices(): Promise<PairedDevice[]>;
  revoke(id: string): Promise<void>;
  connections(): Promise<Connection[]>;
  streams(): Promise<StreamsInfo>;
  usage(force?: boolean): Promise<UsageSnapshot | undefined>;
  previewCheck(target: PreviewTarget, boot: boolean): Promise<PreviewCheckResult>;
  lastPreviewChecks(): Promise<Partial<Record<PreviewTarget, PreviewCheckResult>>>;
  readLog(lines: number): Promise<string>;
  onLogLines(cb: (lines: string) => void): () => void;
  openLogFolder(): Promise<void>;
  diagnostics(): Promise<string>;
  copy(text: string): Promise<void>;
  openExternal(url: string): Promise<void>;
  openTailscale(): Promise<boolean>;
  settings(): Promise<Settings>;
  setSettings(s: Partial<Settings>): Promise<Settings>;
  update(): Promise<UpdateState>;
  checkForUpdates(): Promise<UpdateState>;
  installUpdate(): Promise<void>;
  onUpdate(cb: (u: UpdateState) => void): () => void;
  onAgent(cb: (a: AgentInfo) => void): () => void;
  /** Main asks the renderer to show a view (tray menu items). */
  onNavigate(cb: (view: string) => void): () => void;
  actions(): Promise<ActionList>;
  saveAction(a: Partial<Action>): Promise<Action>;
  /** Asks whether a script should really run where it can't be answered. */
  confirmBackground(): Promise<boolean>;
  /** Asks first; false when the user cancels. */
  deleteAction(id: string): Promise<boolean>;
  /** Asks first when the action wants that; false when the user cancels. `on`: the state Mute should end up in. */
  runAction(id: string, on?: boolean): Promise<boolean>;
  /** For one in a terminal window, asks first whether that should close too. */
  stopAction(id: string): Promise<void>;
  /** `partial`: the line it hasn't finished, often a question; `hidden`: the answer won't be shown. */
  actionLog(id: string): Promise<{ lines: string[]; partial?: string; hidden?: boolean; run?: ActionRun }>;
  /** Types into a script in a terminal window. */
  actionInput(id: string, text: string): Promise<void>;
  installedApps(): Promise<{ id: string; name: string }[]>;
  appleShortcuts(): Promise<string[]>;
  /** Folder dialog for a script; the folder becomes one of Rift's allowed folders. */
  pickActionFolder(): Promise<string | undefined>;
  pickScriptFile(): Promise<string | undefined>;
  /** What a script file says now, read by the agent: it's the one that needs permission to. */
  scriptFile(path: string): Promise<ScriptFile>;
  /** Where a file dropped on the window is. */
  droppedPath(file: File): string;
  chats(): Promise<FreeChat[]>;
  openChat(sessionId?: string): Promise<void>;
  continueInTerminal(sessionId: string, sdkSessionId: string): Promise<void>;
  /** Hands a chat to Anthropic's Claude Desktop app (`claude --resume <id> --desktop`). */
  continueInDesktopApp(sessionId: string, sdkSessionId: string): Promise<void>;
  /** The free chats changed (a reply arrived, a chat started or stopped). */
  onChatsChanged(cb: () => void): () => void;
}
