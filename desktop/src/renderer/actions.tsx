import { useCallback, useEffect, useRef, useState } from 'preact/hooks';
import * as I from '../../../shared/icons';
import type { Action, ActionList, AppInfo, ControlState, ScriptFile } from '../common/api';
import { ago, Btn, errorText, Icon, rift } from './ui';

// The phone's one-tap actions. The setup asks the same questions, in the same words, as the phone app
// (app/lib/features/actions/action_steps.dart).

const CONTROL_NAMES: Record<string, string> = {
  lock: 'Lock',
  displayOff: 'Display off',
  sleep: 'Sleep',
  volume: 'Set volume',
  volumeUp: 'Volume up',
  volumeDown: 'Volume down',
  mute: 'Mute or unmute',
  openApp: 'Open app',
  openUrl: 'Open web page',
  restart: 'Restart',
  shutdown: 'Shut down',
};
const CONTROL_ICONS: Record<string, string> = { lock: 'lock', displayOff: 'monitor', sleep: 'power', volume: 'volume', volumeUp: 'volume-plus', volumeDown: 'volume-minus', mute: 'volume-off', openApp: 'external-link', openUrl: 'globe', restart: 'refresh', shutdown: 'power' };
/** The same names as the phone app's icon picker (app/lib/features/actions/actions_model.dart). */
const ACTION_ICONS: Record<string, string> = {
  bolt: I.bolt, terminal: I.terminal, play: I.play, refresh: I.refresh, trash: I.trash, wrench: I.wrench, 'cloud-upload': I.cloudUpload, 'cloud-download': I.cloudDownload,
  archive: I.archive, folder: I.folder, globe: I.globe, 'external-link': I.externalLink, layers: I.layers, shield: I.shield, camera: I.camera, bell: I.bell, home: I.home,
  lock: I.lock, monitor: I.monitor, power: I.power, volume: I.volume, 'volume-minus': I.volumeMinus, 'volume-plus': I.volumePlus, 'volume-off': I.volumeOff,
};

/** What each icon stands for (the same words as the phone app). */
const ICON_NAMES: Record<string, string> = {
  bolt: 'Quick', terminal: 'Terminal', play: 'Start', refresh: 'Restart', trash: 'Clean up', wrench: 'Fix', 'cloud-upload': 'Upload', 'cloud-download': 'Download',
  archive: 'Backup', folder: 'Files', globe: 'Web', 'external-link': 'Open', layers: 'Build', shield: 'Security', camera: 'Capture', bell: 'Alert', home: 'Home',
  lock: 'Lock', monitor: 'Display', power: 'Power', volume: 'Sound', 'volume-minus': 'Quieter', 'volume-plus': 'Louder', 'volume-off': 'Mute',
};

const shortPath = (p: string) => p.replace(/^(\/Users\/[^/]+|\/home\/[^/]+|[A-Za-z]:\\Users\\[^\\]+)(?=[\\/])/, '~');

function actionSummary(a: Action): string {
  if (a.kind === 'shortcut') return `Shortcut: ${a.shortcut}`;
  if (a.kind === 'script') return a.file ? shortPath(a.file) : a.cwd ? `Script in ${a.cwd}` : 'Script';
  return a.control === 'openUrl' ? (a.arg ?? '') : a.control === 'volume' ? `Set the volume to ${a.arg}%` : (CONTROL_NAMES[a.control ?? ''] ?? 'Control');
}

/** The terminal scripts open in. */
const terminalWord = (l?: ActionList) => (l?.shell === 'powershell' ? 'PowerShell' : 'Terminal');

/** What a control changes, as it is now (the same words as the phone app). */
function liveText(a: Action, s: ControlState = {}): string | undefined {
  if (a.control === 'mute' && s.muted !== undefined) return s.muted ? 'Muted' : 'Sound on';
  if (a.control === 'lock' && s.locked !== undefined) return s.locked ? 'Locked' : 'Unlocked';
  if (a.control === 'displayOff' && s.displayOff !== undefined) return s.displayOff ? 'Display off' : 'Display on';
  if (['volume', 'volumeUp', 'volumeDown'].includes(a.control ?? '') && s.volume !== undefined) return s.muted ? 'Now muted' : `Now at ${s.volume}%`;
  return undefined;
}

function runText(a: Action, s?: ControlState): string {
  const r = a.run;
  if (r?.state === 'running') return r.waiting ? 'Waiting for your answer' : 'Running…';
  // A control shows the state it controls, not that it once worked.
  if (!r || (a.kind === 'control' && r.state !== 'failed')) return liveText(a, s) ?? actionSummary(a);
  const what = r.state === 'done' ? 'Done' : r.state === 'failed' ? 'Failed' : 'Stopped';
  return `${what} · ${ago(r.endedAt)}`;
}

/** The phone's one-tap actions: write scripts here with a real keyboard, and review Claude's drafts. */
export function ActionsView({ app }: { app: AppInfo }) {
  const [list, setList] = useState<ActionList>();
  const [error, setError] = useState<string>();
  const [editing, setEditing] = useState<Partial<Action>>();
  const [open, setOpen] = useState<string>();
  const [lines, setLines] = useState<string[]>([]);
  const [hidden, setHidden] = useState(false);
  const load = useCallback(
    () =>
      rift.actions().then(
        (l) => {
          setList(l);
          setError(undefined);
        },
        (e) => setError(errorText(e)),
      ),
    [],
  );
  const running = !!list?.actions.some((a) => a.run?.state === 'running');
  // Often enough to follow a run; slower otherwise, for changes made on the phone.
  useEffect(() => {
    void load();
    const t = setInterval(load, running ? 1000 : 5000);
    return () => clearInterval(t);
  }, [running]);
  const shown = list?.actions.find((a) => a.id === open);
  const readLog = useCallback(() => {
    if (!open) return;
    rift.actionLog(open).then(
      (r) => {
        setLines(r.partial ? [...r.lines, r.partial] : r.lines);
        setHidden(!!r.hidden);
      },
      () => setLines([]),
    );
  }, [open]);
  useEffect(readLog, [readLog, list]);
  // Someone may be answering its questions: keep up.
  const takesInput = !!shown?.run?.input;
  useEffect(() => {
    if (!takesInput) return;
    const t = setInterval(readLog, 300);
    return () => clearInterval(t);
  }, [takesInput, readLog]);
  const act = async (fn: () => Promise<unknown>) => {
    try {
      await fn();
      await load();
    } catch (e) {
      setError(errorText(e));
    }
  };
  if (editing && list) {
    return (
      <ActionSetup
        app={app}
        list={list}
        action={editing}
        done={() => {
          setEditing(undefined);
          void load();
        }}
      />
    );
  }
  const row = (a: Action) => (
    <div class="action-item" key={a.id}>
      <div class="chat-row">
        <Icon i={ACTION_ICONS[a.icon] ?? I.bolt} size={18} />
        <div class="chat-main">
          <div class="chat-title">{a.name}</div>
          <div class={a.run?.state === 'failed' ? 'error small' : a.run?.waiting ? 'waiting small' : 'muted small'}>
            {a.draft || (a.run?.state !== 'running' && a.run?.state !== 'failed') ? null : <span class={`run-dot ${a.run.waiting ? 'waiting' : a.run.state}`} />}
            {a.draft ? 'Written by Claude. Read it before it can run.' : runText(a, list?.state)}
          </div>
          {!a.draft && a.run?.warning ? <div class="error small">{a.run.warning}</div> : null}
        </div>
        {a.draft ? (
          <Btn kind="primary" onClick={() => setEditing(a)}>
            Review
          </Btn>
        ) : (
          <>
            <Btn kind="link" onClick={() => setOpen(open === a.id ? undefined : a.id)}>
              {open === a.id ? 'Hide output' : 'Output'}
            </Btn>
            <Btn onClick={() => setEditing(a)}>Edit</Btn>
            {a.run?.state === 'running' ? (
              <Btn kind="danger" onClick={() => act(() => rift.stopAction(a.id))}>
                Stop
              </Btn>
            ) : (
              <Btn
                kind="primary"
                onClick={() =>
                  act(async () => {
                    if (await rift.runAction(a.id, a.control === 'mute' && list?.state?.muted !== undefined ? !list.state.muted : undefined)) setOpen(a.kind === 'control' ? undefined : a.id);
                  })
                }
              >
                {a.control === 'mute' && list?.state?.muted ? 'Unmute' : a.control === 'mute' && list?.state?.muted === false ? 'Mute' : 'Run'}
              </Btn>
            )}
          </>
        )}
      </div>
      {shown?.id === a.id ? <pre class="action-log">{lines.join('\n') || (a.run?.error ?? (a.run?.window && list?.shell === 'powershell' ? 'Its output is in the PowerShell window.' : a.run?.state === 'running' ? 'No output yet' : 'No output'))}</pre> : null}
      {shown?.id === a.id && a.run?.input ? <Reply hidden={hidden} send={(t) => act(() => rift.actionInput(a.id, t))} /> : null}
    </div>
  );
  const drafts = list?.actions.filter((a) => a.draft) ?? [];
  const saved = list?.actions.filter((a) => !a.draft) ?? [];
  return (
    <div class="page">
      <header class="page-head">
        <div>
          <h1>Actions</h1>
          <p class="muted">Controls and scripts your phone can run on this {app.computer} with one tap.</p>
        </div>
        <Btn kind="primary" disabled={!list} onClick={() => setEditing({})}>
          New action
        </Btn>
      </header>
      {error ? <section class="card"><p class="error">{error}</p></section> : null}
      {drafts.length ? (
        <section class="card">
          <h2>To review</h2>
          {drafts.map(row)}
        </section>
      ) : null}
      {saved.length ? (
        // The same two groups, in the same order, as on the phone.
        ([['On Home', saved.filter((a) => a.pinned)], ['Not on Home', saved.filter((a) => !a.pinned)]] as const).map(([title, items]) =>
          items.length ? (
            <section class="card" key={title}>
              <h2>{title}</h2>
              {items.map(row)}
            </section>
          ) : null,
        )
      ) : (
        <section class="card"><p class="muted">{list ? 'No actions yet.' : 'Loading…'}</p></section>
      )}
    </div>
  );
}

/** Types into a running script. */
function Reply({ hidden, send }: { hidden: boolean; send: (text: string) => void }) {
  const [value, setValue] = useState('');
  return (
    <form
      class="reply-line"
      onSubmit={(e) => {
        e.preventDefault();
        send(`${value}\r`);
        setValue('');
      }}
    >
      <input type={(hidden ? 'password' : 'text') as 'text'} autocomplete="off" spellcheck={false} maxLength={4000} aria-label="Answer the script" placeholder={hidden ? 'Hidden answer, such as a password' : 'Answer the script'} value={value} onInput={(e) => setValue(text(e))} />
      <button type="submit" class="btn btn-primary">Send</button>
      <button type="button" class="btn btn-secondary" onClick={() => send('\x03')}>Ctrl-C</button>
    </form>
  );
}

/** "clean-docker.sh" → "Clean docker" */
const nameFromFile = (path: string) => {
  const s = (path.split(/[\\/]/).pop() ?? '').replace(/\.[^.]+$/, '').replace(/[-_]+/g, ' ').trim();
  return (s.charAt(0).toUpperCase() + s.slice(1)).slice(0, 60);
};

/**
 * A script typed here, or a link to the user's own file, which is only previewed: Rift runs the file
 * itself, so it is edited wherever they usually do.
 */
function ScriptBox({ shell, form: { a, set, suggest } }: { shell: ActionList['shell']; form: Form }) {
  const [file, setFile] = useState<ScriptFile>();
  const [error, setError] = useState<string>();
  const [over, setOver] = useState(false);
  // Claude's draft is there to be read; it can't be swapped for a file while reviewing it.
  const canLink = !a.draft;
  const link = async (path: string) => {
    setError(undefined);
    try {
      setFile(await rift.scriptFile(path));
      set({ file: path });
      suggest(nameFromFile(path));
    } catch (e) {
      setError(errorText(e));
    }
  };
  // Also when coming back from an editor, to show what will really run.
  useEffect(() => {
    if (!a.file) return;
    const read = () => rift.scriptFile(a.file!).then((f) => (setFile(f), setError(undefined)), (e) => (setFile(undefined), setError(errorText(e))));
    void read();
    window.addEventListener('focus', read);
    return () => window.removeEventListener('focus', read);
  }, [a.file]);
  // A file dropped next to the box must not open in the window.
  useEffect(() => {
    const stop = (e: DragEvent) => e.dataTransfer?.types.includes('Files') && e.preventDefault();
    window.addEventListener('dragover', stop);
    window.addEventListener('drop', stop);
    return () => {
      window.removeEventListener('dragover', stop);
      window.removeEventListener('drop', stop);
    };
  }, []);
  const choose = async () => {
    const path = await rift.pickScriptFile();
    if (path) await link(path);
  };
  const isFile = (e: DragEvent) => canLink && !!e.dataTransfer?.types.includes('Files');
  return (
    <div
      class={`script-box${over ? ' over' : ''}`}
      onDragOver={(e) => {
        if (isFile(e)) setOver(true);
      }}
      onDragLeave={(e) => {
        if (!(e.currentTarget as HTMLElement).contains(e.relatedTarget as Node | null)) setOver(false);
      }}
      onDrop={(e) => {
        if (!isFile(e)) return;
        e.preventDefault();
        setOver(false);
        const dropped = e.dataTransfer!.files[0];
        const path = dropped ? rift.droppedPath(dropped) : '';
        if (path) void link(path);
      }}
    >
      {a.file ? (
        <div class="field">
          <span class="field-name">Script file</span>
          <div class="file-line">
            <Icon i={I.terminal} size={18} />
            <span class="file-path" title={a.file}>{shortPath(a.file)}</span>
            <Btn kind="link" onClick={choose}>Choose another</Btn>
            <Btn kind="link" onClick={() => set({ file: '' })}>Write it here instead</Btn>
          </div>
          {file ? <pre class="action-log script-preview" aria-label="Preview">{file.content || 'This file is empty'}{file.truncated ? '\n…' : ''}</pre> : null}
          <span class="muted small">Preview only. Rift runs this file, so edit it in your usual app and the changes apply right away.</span>
        </div>
      ) : (
        <>
          <label class="field">
            <span class="field-name">{shell === 'powershell' ? 'PowerShell script' : `Shell script (${shell})`}</span>
            <textarea
              data-autofocus
              rows={Math.min(24, Math.max(10, (a.script ?? '').split('\n').length + 1))}
              spellcheck={false}
              placeholder={`Type a script${canLink ? ', or drop a script file here' : ''}.\n\nFor example:\n${shell === 'powershell' ? 'Start-Process notepad\nWrite-Output "Done"' : 'open -a Music\necho "Done"'}`}
              value={a.script ?? ''}
              onInput={(e) => set({ script: (e.target as HTMLTextAreaElement).value })}
            />
          </label>
          {canLink ? (
            <div class="folder-line">
              <span class="muted">Already have a script?</span>
              <Btn kind="link" onClick={choose}>Choose a file</Btn>
              <span class="muted">Rift runs the file itself, so you can keep editing it anywhere.</span>
            </div>
          ) : null}
        </>
      )}
      {error ? <p class="error small">{error}</p> : null}
      {over ? <div class="drop-hint">Drop to use this script</div> : null}
    </div>
  );
}

// ---- setup: one question at a time ----

type Goal = 'control' | 'open' | 'script' | 'shortcut';
type Item = { id: string; name: string };

/** The controls to choose from, by what they are about. Opening apps and websites is asked separately. */
const CONTROL_GROUPS: Record<string, string[]> = {
  Sound: ['mute', 'volumeUp', 'volumeDown', 'volume'],
  'Screen and power': ['lock', 'displayOff', 'sleep', 'restart', 'shutdown'],
};
const CUTS_CONNECTION = ['sleep', 'restart', 'shutdown'];

const goalOf = (a: Partial<Action>): Goal | undefined =>
  a.kind === 'control' ? (a.control === 'openApp' || a.control === 'openUrl' ? 'open' : 'control') : a.kind;

/** "example.com" is what people type. */
const address = (s = '') => (!s.trim() || s.includes('://') ? s.trim() : `https://${s.trim()}`);
const hostOf = (s?: string) => {
  try {
    const u = new URL(address(s));
    return /^https?:$/.test(u.protocol) && !/\s/.test(address(s)) ? u.hostname : '';
  } catch {
    return '';
  }
};

/** The answers so far, kept while going back and forth between steps. */
function useForm(action: Partial<Action>) {
  const [a, setA] = useState<Partial<Action>>(() => ({ pinned: true, ...(action.id ? {} : { window: true }), ...action, ...(action.draft ? { pinned: true } : {}) }));
  const [goal, setGoal] = useState(goalOf(action));
  const [lists, setLists] = useState<{ apps?: Item[] | null; shortcuts?: Item[] | null }>({});
  const [error, setError] = useState<string>();
  // A name or icon the user chose isn't replaced when they pick something else to do.
  const named = useRef(!!action.id);
  const iconPicked = useRef(!!action.id);
  const set = (p: Partial<Action>) => setA((prev) => ({ ...prev, ...p }));
  const suggest = (name: string, icon?: string) => set({ ...(named.current ? {} : { name }), ...(iconPicked.current || !icon ? {} : { icon }) });
  // Asked for once, when needed: a PC can take a while to list its apps. null: it failed.
  const load = (what: 'apps' | 'shortcuts') => {
    setLists((l) => ({ ...l, [what]: undefined }));
    const items = what === 'apps' ? rift.installedApps() : rift.appleShortcuts().then((names) => names.map((name) => ({ id: name, name })));
    items.then((x) => setLists((l) => ({ ...l, [what]: x })), () => setLists((l) => ({ ...l, [what]: null })));
  };
  const needs = a.control === 'openApp' && goal === 'open' ? 'apps' : goal === 'shortcut' ? 'shortcuts' : undefined;
  useEffect(() => {
    if (needs && lists[needs] === undefined) load(needs);
  }, [needs]);

  const fields = (): Partial<Action> => ({
    ...(a.id ? { id: a.id } : {}),
    name: (a.name ?? '').trim(),
    icon: a.icon ?? 'bolt',
    ...(goal === 'script'
      ? { kind: 'script', script: a.script ?? '', file: a.file ?? '', cwd: a.cwd ?? '', timeoutSec: a.timeoutSec ?? null, window: !!a.window }
      : goal === 'shortcut'
        ? { kind: 'shortcut', shortcut: a.shortcut }
        : { kind: 'control', control: a.control, arg: a.control === 'openUrl' ? address(a.arg) : (a.arg ?? '') }),
    confirm: !!a.confirm,
    pinned: !!a.pinned,
    widget: !!a.widget,
    draft: false,
  });
  const before = useRef<string | undefined>(undefined);
  before.current ??= JSON.stringify(fields());
  return {
    a, set, suggest, goal, lists, load, error, setError,
    changed: JSON.stringify(fields()) !== before.current,
    /** The computer always asks first before these. */
    asks: goal === 'control' && CUTS_CONNECTION.includes(a.control ?? ''),
    targetOk:
      goal === 'control' ? !!a.control : goal === 'open' ? (a.control === 'openUrl' ? !!hostOf(a.arg) : !!a.arg) : goal === 'script' ? !!(a.file || a.script?.trim()) : goal === 'shortcut' ? !!a.shortcut : false,
    nameOk: !!a.name?.trim(),
    rename: (name: string) => {
      named.current = !!name.trim();
      set({ name });
    },
    pickIcon: (icon: string) => {
      iconPicked.current = true;
      set({ icon });
    },
    pickGoal: (g: Goal, controls: string[]) => {
      // The same answer again keeps what came after it.
      if (g === goal) return;
      setGoal(g);
      set({ control: g === 'open' ? (controls.includes('openApp') ? 'openApp' : 'openUrl') : undefined, arg: '', shortcut: undefined });
      suggest('', g === 'script' ? 'terminal' : g === 'open' ? 'external-link' : 'bolt');
    },
    pickControl: (control: string) => {
      if (control !== a.control) set({ control, arg: control === 'volume' ? '30' : '' });
      suggest(CONTROL_NAMES[control] ?? '', CONTROL_ICONS[control]);
    },
    save: async () => {
      try {
        await rift.saveAction(fields() as Parameters<typeof rift.saveAction>[0]);
        return true;
      } catch (e) {
        setError(errorText(e));
        return false;
      }
    },
  };
}
type Form = ReturnType<typeof useForm>;

const text = (e: Event) => (e.target as HTMLInputElement).value;
const checked = (e: Event) => (e.target as HTMLInputElement).checked;

/** 1. What should the computer do? */
function GoalStep({ app, list, form, onDone }: { app: AppInfo; list: ActionList; form: Form; onDone: () => void }) {
  const has = (c: string) => list.controls.includes(c);
  const goals: [Goal, string, string, string][] = [
    ...(Object.values(CONTROL_GROUPS).flat().some(has) ? [['control', I.sliders, `Control my ${app.computer}`, 'Lock, mute, change the volume…'] as [Goal, string, string, string]] : []),
    ...(has('openApp')
      ? [['open', I.externalLink, 'Open an app or website', 'Your music, a dashboard…'] as [Goal, string, string, string]]
      : has('openUrl')
        ? [['open', I.globe, 'Open a website', 'A dashboard, a playlist…'] as [Goal, string, string, string]]
        : []),
    ['script', I.terminal, 'Run a script', 'Back up a folder, clean up Docker…'],
    ...(list.shortcuts ? [['shortcut', I.layers, 'Run an Apple Shortcut', 'Made in the Shortcuts app'] as [Goal, string, string, string]] : []),
  ];
  return (
    <>
      <StepHead title={`What should your ${app.computer} do?`} sub="You start it with a button on your phone." />
      <div class="goal-grid">
        {goals.map(([goal, icon, title, hint]) => (
          <button
            type="button"
            class={`choice goal${form.goal === goal ? ' on' : ''}`}
            onClick={() => {
              form.pickGoal(goal, list.controls);
              onDone();
            }}
          >
            <span class="goal-icon"><Icon i={icon} size={24} /></span>
            <span class="goal-title">{title}</span>
            <span class="muted">{hint}</span>
          </button>
        ))}
      </div>
      <p class="muted setup-hint">You can also ask Claude in a chat: “make me an action that…”</p>
    </>
  );
}

/** Whether step 2 needs a button to go on, because there is something to type or set. */
const targetNeedsButton = (f: Form) => f.goal === 'script' || f.a.control === 'volume' || f.a.control === 'openUrl';

/** 2. What exactly? Depends on the first answer. `onDone` is called when a click settles it. */
function TargetStep({ app, list, form, onDone }: { app: AppInfo; list: ActionList; form: Form; onDone: () => void }) {
  const { a, set, suggest, goal } = form;
  // Keep showing the one being edited, even if this computer no longer offers it.
  const available = (c: string) => list.controls.includes(c) || (!!a.id && a.control === c);
  if (goal === 'script') {
    return (
      <>
        <StepHead title="What should it run?" sub={`Commands for ${list.shell === 'powershell' ? 'PowerShell' : list.shell}, as you would type them in a terminal, or a script file you already have.`} />
        <ScriptBox shell={list.shell} form={form} />
      </>
    );
  }
  if (goal === 'shortcut') {
    return (
      <>
        <StepHead title="Which shortcut?" sub={`From the Shortcuts app on this ${app.computer}.`} />
        <SearchList
          items={form.lists.shortcuts}
          hint="Search shortcuts"
          empty="No shortcuts yet. Make one in the Shortcuts app first."
          selected={a.shortcut}
          retry={() => form.load('shortcuts')}
          onPick={(x) => {
            set({ shortcut: x.id });
            suggest(x.name, 'layers');
            onDone();
          }}
        />
      </>
    );
  }
  if (goal === 'open') {
    const web = a.control === 'openUrl';
    const pick = (control: string) => {
      if (control === a.control) return;
      set({ control, arg: '' });
      suggest('', CONTROL_ICONS[control]);
    };
    return (
      <>
        <StepHead title="What should it open?" />
        {available('openApp') && available('openUrl') ? (
          <div class="segments" role="radiogroup" aria-label="What to open">
            <button type="button" role="radio" aria-checked={!web} class={web ? '' : 'on'} onClick={() => pick('openApp')}>App</button>
            <button type="button" role="radio" aria-checked={web} class={web ? 'on' : ''} onClick={() => pick('openUrl')}>Website</button>
          </div>
        ) : null}
        {web ? (
          <label class="field">
            <span class="field-name">Web address</span>
            <input
              key="url"
              data-autofocus
              type="text"
              inputMode="url"
              spellcheck={false}
              placeholder="example.com"
              value={a.arg ?? ''}
              onInput={(e) => {
                set({ arg: text(e) });
                suggest(hostOf(text(e)).replace(/^www\./, ''), 'globe');
              }}
            />
            <span class="muted small">Opens in your usual browser on this {app.computer}.</span>
          </label>
        ) : (
          <SearchList
            items={form.lists.apps}
            hint="Search apps"
            empty="No apps found"
            selected={a.arg}
            retry={() => form.load('apps')}
            onPick={(x) => {
              set({ arg: x.id });
              suggest(x.name, 'external-link');
              onDone();
            }}
          />
        )}
      </>
    );
  }
  return (
    <>
      <StepHead title="Which control?" />
      {Object.entries(CONTROL_GROUPS).map(([group, all]) => {
        const controls = all.filter(available);
        if (!controls.length) return null;
        return (
          <section class="control-group" key={group}>
            <h3 class="field-name">{group}</h3>
            <div class="control-grid">
              {controls.map((c) => (
                <button
                  type="button"
                  class={`choice control${a.control === c ? ' on' : ''}`}
                  aria-pressed={a.control === c}
                  onClick={() => {
                    form.pickControl(c);
                    if (c !== 'volume') onDone();
                  }}
                >
                  <Icon i={ACTION_ICONS[CONTROL_ICONS[c]] ?? I.bolt} size={24} />
                  <span>{CONTROL_NAMES[c]}</span>
                </button>
              ))}
            </div>
            {a.control === 'volume' && controls.includes('volume') ? (
              <label class="volume-line">
                <Icon i={I.volume} size={18} />
                <input type="range" min={0} max={100} step={5} aria-label="Volume" value={a.arg ?? '30'} style={{ '--at': `${a.arg}%` }} onInput={(e) => set({ arg: text(e) })} />
                <b>{a.arg}%</b>
              </label>
            ) : null}
          </section>
        );
      })}
    </>
  );
}

/** 3. How should it look? */
function LookStep({ form }: { form: Form }) {
  const { a } = form;
  return (
    <>
      <StepHead title="How should it look?" />
      <div class="look">
        <TilePreview a={a} />
        <div class="look-fields">
          <label class="field">
            <span class="field-name">Name</span>
            <input data-autofocus type="text" maxLength={60} placeholder="Back up photos" value={a.name ?? ''} onInput={(e) => form.rename(text(e))} />
          </label>
          <div class="field">
            <span class="field-name">Icon</span>
            <div class="icon-pick" role="radiogroup" aria-label="Icon">
              {Object.entries(ACTION_ICONS).map(([name, i]) => (
                <button type="button" role="radio" aria-checked={a.icon === name} class={a.icon === name ? 'on' : ''} onClick={() => form.pickIcon(name)}>
                  <Icon i={i} size={20} />
                  <span>{ICON_NAMES[name]}</span>
                </button>
              ))}
            </div>
          </div>
        </div>
      </div>
    </>
  );
}

/** 4. Where it shows up and how it runs. */
function Options({ app, list, form }: { app: AppInfo; list: ActionList; form: Form }) {
  const { a, set, asks } = form;
  const terminal = terminalWord(list);
  const row = (title: string, hint: string, on: boolean, change: (v: boolean) => void, fixed = false) => (
    <label class={`opt-row${fixed ? ' fixed' : ''}`}>
      <span class="opt-text">
        <span>{title}</span>
        <span class="muted small">{hint}</span>
      </span>
      <input type="checkbox" role="switch" class="switch" checked={on} disabled={fixed} onChange={(e) => change(checked(e))} />
    </label>
  );
  return (
    <div class="options">
      <h3 class="field-name">Where it shows up</h3>
      <div class="opt-card">
        {row('Home', 'In Rift on your phone', !!a.pinned, (pinned) => set({ pinned }))}
        {row('Home screen widget', a.widget && (a.confirm || asks) ? 'It opens Rift, because this action asks first' : 'Runs without opening Rift', !!a.widget, (widget) => set({ widget }))}
      </div>
      <h3 class="field-name">When you tap it</h3>
      <div class="opt-card">
        {row('Ask before running', asks ? `Always on: your phone loses this ${app.computer} after this` : "Good for anything you can't undo", asks || !!a.confirm, (confirm) => set({ confirm }), asks)}
        {form.goal === 'script' ? (
          <>
            {a.window || list.window ? (
              <label class="opt-row">
                <span class="opt-text">
                  <span>Where it runs</span>
                  <span class="muted small">{a.window ? `Watch it and type in the ${terminal} window` : "It can't ask you anything"}</span>
                </span>
                <select
                  value={a.window ? 'window' : 'background'}
                  onChange={async (e) => {
                    const el = e.target as HTMLSelectElement;
                    if (el.value === 'window') return set({ window: true });
                    // Shows what is set until the user has confirmed.
                    el.value = 'window';
                    if (await rift.confirmBackground()) set({ window: false });
                  }}
                >
                  <option value="window">{terminal} window</option>
                  <option value="background">Background</option>
                </select>
              </label>
            ) : null}
            <div class="opt-row">
              <span class="opt-text">
                <span>Folder</span>
                <span class="muted small">{a.cwd ? shortPath(a.cwd) : a.file ? "The script's folder" : 'The home folder'}</span>
              </span>
              {a.cwd ? <Btn kind="link" onClick={() => set({ cwd: '' })}>{a.file ? "Use the script's folder" : 'Use the home folder'}</Btn> : null}
              <Btn
                kind="link"
                onClick={async () => {
                  const cwd = await rift.pickActionFolder();
                  if (cwd) set({ cwd });
                }}
              >
                Change
              </Btn>
            </div>
            <div class="opt-row">
              <label class="opt-text" for="limit-on">
                <span>Stop it if it runs too long</span>
                {a.timeoutSec ? null : <span class="muted small">Off: it runs until it's done</span>}
              </label>
              {a.timeoutSec ? (
                <label class="limit">
                  after
                  <input
                    type="number"
                    min={1}
                    max={1440}
                    value={Math.max(1, Math.round(a.timeoutSec / 60))}
                    onChange={(e) => set({ timeoutSec: Math.min(1440, Math.max(1, Math.round(Number(text(e))) || 10)) * 60 })}
                  />
                  minutes
                </label>
              ) : null}
              <input id="limit-on" type="checkbox" role="switch" class="switch" checked={!!a.timeoutSec} onChange={(e) => set({ timeoutSec: checked(e) ? 600 : null })} />
            </div>
          </>
        ) : null}
      </div>
    </div>
  );
}

const StepHead = ({ title, sub }: { title: string; sub?: string }) => (
  <div class="step-head">
    <h1>{title}</h1>
    {sub ? <p class="muted">{sub}</p> : null}
  </div>
);

/** The tile as it will be on the phone. */
const TilePreview = ({ a }: { a: Partial<Action> }) => (
  <div class="tile-stage" aria-hidden="true">
    <div class="tile">
      <Icon i={ACTION_ICONS[a.icon ?? ''] ?? I.bolt} size={28} />
      <span>{a.name?.trim() || 'Name'}</span>
    </div>
    <span class="muted small">On your phone</span>
  </div>
);

/** Apps or shortcuts with a search field. */
function SearchList(p: { items?: Item[] | null; hint: string; empty: string; selected?: string; retry: () => void; onPick: (x: Item) => void }) {
  const [q, setQ] = useState('');
  if (p.items === undefined) return <p class="muted list-note"><span class="spinner" /> Loading…</p>;
  if (p.items === null) return <p class="muted list-note">Couldn't load the list. <Btn kind="link" onClick={p.retry}>Try again</Btn></p>;
  if (!p.items.length) return <p class="muted list-note">{p.empty}</p>;
  const shown = p.items.filter((x) => x.name.toLowerCase().includes(q.trim().toLowerCase()));
  return (
    <div class="search-list">
      <div class="search-field">
        <Icon i={I.search} size={16} />
        <input
          type="text"
          ref={(el) => {
            // The list may arrive after the step did.
            if (el && !el.dataset.seen) {
              el.dataset.seen = '1';
              el.focus();
            }
          }}
          placeholder={p.hint}
          aria-label={p.hint}
          value={q}
          onInput={(e) => setQ(text(e))}
          onKeyDown={(e) => {
            if (e.key !== 'Enter' || !shown.length || !q.trim()) return;
            e.preventDefault();
            p.onPick(shown[0]);
          }}
        />
      </div>
      <div class="search-items">
        {shown.map((x) => (
          <button type="button" key={x.id} class={x.id === p.selected ? 'on' : ''} onClick={() => p.onPick(x)}>
            <span>{x.name}</span>
            {x.id === p.selected ? <Icon i={I.check} size={16} /> : null}
          </button>
        ))}
        {shown.length ? null : <p class="muted list-note">Nothing found</p>}
      </div>
    </div>
  );
}

function ActionSetup(props: { app: AppInfo; list: ActionList; action: Partial<Action>; done: () => void }) {
  return props.action.id ? <ActionSummary {...props} /> : <ActionWizard {...props} />;
}

/** Runs `next` on Enter in a one-line field, and `back` on Escape. */
const stepKeys = (next: (() => void) | undefined, back: () => void) => (e: KeyboardEvent) => {
  if (e.defaultPrevented || e.isComposing) return;
  if (e.key === 'Escape') {
    e.preventDefault();
    back();
  } else if (e.key === 'Enter' && next && e.target instanceof HTMLInputElement && e.target.type === 'text') {
    e.preventDefault();
    next();
  }
};

/** Puts the keyboard where the step wants it. */
function useStepFocus(step: unknown) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const at = (q: string) => ref.current?.querySelector<HTMLElement>(q);
    // Without a field to type in, the step itself: a ring on the first choice would look like an answer.
    (at('[data-autofocus]') ?? ref.current)?.focus({ preventScroll: true });
    ref.current?.closest('.main')?.scrollTo(0, 0);
  }, [step]);
  return ref;
}

const STEPS = 4;

/** Adds an action by asking one question at a time. */
function ActionWizard({ app, list, action, done }: { app: AppInfo; list: ActionList; action: Partial<Action>; done: () => void }) {
  const form = useForm(action);
  const [{ step, back }, setAt] = useState({ step: 0, back: false });
  const ref = useStepFocus(step);
  const go = (to: number) => setAt({ step: to, back: to < step });
  const next = () => go(step + 1);
  const close = () => {
    // Only what took typing is worth a question.
    if (form.a.script?.trim() && !confirm("Discard this action? What you wrote isn't saved.")) return;
    done();
  };
  const save = async () => {
    if (await form.save()) done();
  };
  const last = step === STEPS - 1;
  const ok = step === 1 ? form.targetOk : step === 2 ? form.nameOk : true;
  const button = step > 1 || (step === 1 && targetNeedsButton(form));
  return (
    <div class="page setup" onKeyDown={stepKeys(button && ok && !last ? next : undefined, () => (step ? go(step - 1) : close()))}>
      <header class="page-head setup-bar">
        <button type="button" class="round" aria-label="Back" style={{ visibility: step ? 'visible' : 'hidden' }} onClick={() => go(step - 1)}>
          <Icon i={I.arrowLeft} size={18} />
        </button>
        <div class="setup-progress" role="progressbar" aria-valuemin={1} aria-valuemax={STEPS} aria-valuenow={step + 1} aria-label={`Step ${step + 1} of ${STEPS}`}>
          {Array.from({ length: STEPS }, (_, i) => <span class={i <= step ? 'on' : ''} />)}
        </div>
        <button type="button" class="round" aria-label="Close" onClick={close}>
          <Icon i={I.close} size={18} />
        </button>
      </header>
      <div key={step} ref={ref} tabIndex={-1} class={`action-form setup-step${back ? ' back' : ''}`}>
        {step === 0 ? <GoalStep app={app} list={list} form={form} onDone={next} /> : null}
        {step === 1 ? <TargetStep app={app} list={list} form={form} onDone={next} /> : null}
        {step === 2 ? <LookStep form={form} /> : null}
        {last ? (
          <>
            <StepHead title="Last touches" sub="You can change any of this later." />
            <div class="look">
              <TilePreview a={form.a} />
              <Options app={app} list={list} form={form} />
            </div>
          </>
        ) : null}
        {last && form.error ? <p class="error">{form.error}</p> : null}
      </div>
      {button ? (
        <footer class="setup-foot">
          <Btn key={last ? 'add' : 'next'} kind="primary" disabled={!ok} onClick={last ? save : next}>{last ? 'Add action' : 'Continue'}</Btn>
        </footer>
      ) : null}
    </div>
  );
}

/** Everything about an existing action on a page, to change parts of. Saving Claude's draft approves it. */
function ActionSummary({ app, list, action, done }: { app: AppInfo; list: ActionList; action: Partial<Action>; done: () => void }) {
  const form = useForm(action);
  const [part, setPart] = useState<'target' | 'look'>();
  const ref = useStepFocus(part);
  const { a } = form;
  const close = () => {
    if (form.changed && !confirm("Discard your changes? They aren't saved yet.")) return;
    done();
  };
  const ok = form.targetOk && form.nameOk;
  if (part) {
    const back = () => ok && setPart(undefined);
    return (
      <div class="page setup" onKeyDown={stepKeys(back, back)}>
        <div key={part} ref={ref} tabIndex={-1} class="action-form setup-step">
          {part === 'target' ? <TargetStep app={app} list={list} form={form} onDone={() => setPart(undefined)} /> : <LookStep form={form} />}
        </div>
        <footer class="setup-foot"><Btn kind="primary" disabled={!ok} onClick={back}>Done</Btn></footer>
      </div>
    );
  }
  const app0 = form.lists.apps?.find((x) => x.id === a.arg)?.name;
  // Windows knows apps by an id nobody recognizes.
  const target = form.goal === 'shortcut' ? a.shortcut : a.control === 'openApp' ? `Open ${app0 ?? (a.arg?.includes('!') ? 'an app' : a.arg)}` : a.control === 'openUrl' ? address(a.arg) : actionSummary(a as Action);
  const line = (label: string, value: string | undefined, icon: string, to: 'target' | 'look') => (
    <button type="button" class="opt-row part" onClick={() => setPart(to)}>
      <Icon i={icon} size={20} />
      <span class="opt-text">
        <span>{value}</span>
        <span class="muted small">{label}</span>
      </span>
      <span class="part-change">Change</span>
    </button>
  );
  return (
    <div class="page setup" onKeyDown={stepKeys(undefined, close)}>
      <header class="page-head">
        <div>
          <h1>{action.draft ? 'Review action' : 'Edit action'}</h1>
          {action.draft ? <p class="muted">Claude wrote this. Read the script: once approved, it runs with one tap.</p> : null}
        </div>
      </header>
      <div class="action-form">
        {form.goal === 'script' ? <ScriptBox shell={list.shell} form={form} /> : null}
        <div class="look">
          <TilePreview a={a} />
          <div class="look-fields">
            <div class="opt-card">
              {form.goal === 'script' ? null : line('What it does', target, I.edit, 'target')}
              {line('Name and icon', a.name, ACTION_ICONS[a.icon ?? ''] ?? I.bolt, 'look')}
            </div>
            <Options app={app} list={list} form={form} />
          </div>
        </div>
        {form.error ? <p class="error">{form.error}</p> : null}
      </div>
      <footer class="setup-foot">
        <Btn
          kind="danger"
          onClick={async () => {
            if (await rift.deleteAction(action.id!)) done();
          }}
        >
          {action.draft ? 'Discard' : 'Delete'}
        </Btn>
        <span class="grow" />
        <Btn onClick={close}>Cancel</Btn>
        <Btn
          kind="primary"
          disabled={!ok || (!action.draft && !form.changed)}
          onClick={async () => {
            if (await form.save()) done();
          }}
        >
          {action.draft ? 'Approve' : 'Save'}
        </Btn>
      </footer>
    </div>
  );
}
