/**
 * The line above the composer while Claude works: a liquid blob, what's happening, and for how
 * long. Same drawing and wording as the phone app (app/lib/features/chat/working_line.dart) and the
 * JetBrains chat (Working.kt): change them together.
 */

/** How lively the blob is. */
export type Motion = 'think' | 'read' | 'write' | 'run' | 'wait';

export interface Activity {
  label: string;
  motion: Motion;
}

interface LatestItem {
  kind: string;
  text: string;
  data: any;
  done?: boolean;
  streaming?: boolean;
}

/** What Claude is doing right now, in a few words, from the latest item in the chat. */
export function activity(state: string, last: LatestItem | undefined, runningSubagents: number): Activity {
  if (state === 'waiting') return { label: 'Waiting for you', motion: 'wait' };
  if (state === 'starting') return { label: 'Starting', motion: 'think' };
  if (runningSubagents > 0) return { label: runningSubagents === 1 ? 'A subagent is working' : `${runningSubagents} subagents are working`, motion: 'run' };
  if (last?.kind === 'assistant' && last.streaming) return { label: 'Writing', motion: 'write' };
  if (last?.kind === 'tool' && !last.done) return toolActivity(last.text, last.data);
  return { label: 'Thinking', motion: 'think' };
}

function toolActivity(tool: string, input: any): Activity {
  const path = String(input?.file_path ?? input?.notebook_path ?? '');
  const file = path.split(/[\\/]/).filter(Boolean).pop() ?? 'a file';
  switch (tool) {
    case 'Read': return { label: `Reading ${file}`, motion: 'read' };
    case 'Grep': case 'Glob': return { label: 'Searching the code', motion: 'read' };
    case 'WebSearch': return { label: 'Searching the web', motion: 'read' };
    case 'WebFetch': return { label: 'Reading a web page', motion: 'read' };
    case 'Edit': case 'MultiEdit': case 'NotebookEdit': return { label: `Editing ${file}`, motion: 'write' };
    case 'Write': return { label: `Writing ${file}`, motion: 'write' };
    case 'Bash': return { label: 'Running a command', motion: 'run' };
    case 'TodoWrite': return { label: 'Planning the steps', motion: 'run' };
  }
  if (!tool.startsWith('mcp__')) return { label: 'Working', motion: 'run' };
  const server = tool.split('__')[1] ?? tool;
  return { label: `Using ${server === 'rift' ? 'Rift' : server.replace(/^claude_ai_/, '').replaceAll('_', ' ')}`, motion: 'run' };
}

// ---- the blob

/** The drop's box; the canvas is larger by PAD on each side so its glow isn't cut off. */
const SIZE = 26;
const PAD = 10;
/** One loop of the shape, and the time from orange to purple (then back). */
const CYCLE_MS = 2200;
const FADE_MS = 320;
const TURN = 2 * Math.PI;

type Rgb = [number, number, number];
const WARM: Rgb[] = [[0xff, 0xc0, 0x8c], [0xff, 0x85, 0x48], [0xe2, 0x5a, 0x3c]];
const COOL: Rgb[] = [[0xb4, 0xae, 0xff], [0x7e, 0x76, 0xe2], [0x57, 0x4f, 0xc2]];
const WAIT: Rgb[] = [[0xec, 0xd1, 0x8d], [0xe0, 0xb3, 0x41], [0xbe, 0x98, 0x37]];
/** Waviness, and how many times faster than the loop it moves (whole numbers: no seam). */
const LIVELY: Record<Motion, [wobble: number, speed: number]> = { think: [0.8, 1], read: [1, 1], write: [1.15, 2], run: [1.4, 2], wait: [0, 1] };

const css = ([r, g, b]: Rgb, a = 1) => `rgba(${Math.round(r)},${Math.round(g)},${Math.round(b)},${a})`;
const easeInOut = (x: number) => (x < 0.5 ? 4 * x ** 3 : 1 - (-2 * x + 2) ** 3 / 2);

function drawBlob(g: CanvasRenderingContext2D, dpr: number, now: number, motion: Motion, still: boolean, alpha: number): void {
  const [wobble, speed] = LIVELY[motion];
  const time = TURN * (still ? 0.15 : (now / CYCLE_MS) % 1);
  const base = SIZE * 0.36 * (1 + (still ? 0 : 0.05 * Math.sin(time)));
  const leg = (now / CYCLE_MS) % 2;
  const mix = still ? 0 : easeInOut(leg < 1 ? leg : 2 - leg);
  const [light, color, deep] = motion === 'wait' ? WAIT : WARM.map((w, i) => w.map((v, k) => v + (COOL[i][k] - v) * mix) as Rgb);
  const path = new Path2D();
  for (let i = 0; i < 60; i++) {
    const a = (TURN * i) / 60;
    const r = base * (1 + wobble * (0.13 * Math.sin(2 * a + speed * time) + 0.09 * Math.sin(3 * a - speed * time + 1.3) + 0.04 * Math.sin(4 * a + 2 * speed * time + 0.6)));
    path.lineTo(r * Math.cos(a), r * Math.sin(a));
  }
  path.closePath();

  g.globalAlpha = alpha;
  g.filter = `blur(${SIZE * 0.2 * dpr}px)`; // in device pixels: the canvas scale doesn't apply
  g.fillStyle = css(color, still ? 0.4 : 0.42 + 0.14 * Math.sin(time));
  g.fill(path);
  g.filter = 'none';
  // Lit from a point that drifts inside the drop.
  const R = base * 1.25;
  const x = R * (-0.35 + 0.25 * Math.cos(time));
  const y = R * (-0.4 + 0.2 * Math.sin(time));
  const fill = g.createRadialGradient(x, y, 0, x, y, R * 1.7);
  fill.addColorStop(0, css(light));
  fill.addColorStop(0.5, css(color));
  fill.addColorStop(1, css(deep));
  g.fillStyle = fill;
  g.fill(path);
}

// ---- the line

export interface WorkingLine {
  /** `undefined` hides the line. `since`: when the work started, if known. */
  update(a: Activity | undefined, since: number | undefined): void;
}

/** Fills `root` (an empty `.working` element). Only animates while it shows. */
export function workingLine(root: HTMLElement): WorkingLine {
  const canvas = document.createElement('canvas');
  canvas.setAttribute('aria-hidden', 'true');
  const labels = document.createElement('span');
  labels.className = 'w-labels';
  const time = document.createElement('span');
  time.className = 'w-time';
  root.append(canvas, labels, time);
  const g = canvas.getContext('2d')!;
  const calm = matchMedia('(prefers-reduced-motion: reduce)');

  let shown: Activity | undefined;
  let label: HTMLElement | undefined;
  let previous: Motion | undefined;
  let changedAt = 0;
  let frame = 0;

  const draw = (now: number): void => {
    frame = 0;
    if (!shown) return;
    const dpr = window.devicePixelRatio || 1;
    const box = SIZE + 2 * PAD;
    const px = Math.round(box * dpr);
    if (canvas.width !== px) canvas.width = canvas.height = px;
    g.setTransform(dpr, 0, 0, dpr, px / 2, px / 2);
    g.clearRect(-box, -box, 2 * box, 2 * box);
    // One motion fades into the next.
    const k = previous && !calm.matches ? Math.min(1, Math.max(0, now - changedAt) / FADE_MS) : 1;
    const still = (m: Motion) => m === 'wait' || calm.matches;
    if (k < 1) drawBlob(g, dpr, now, previous!, still(previous!), 1 - k);
    drawBlob(g, dpr, now, shown.motion, still(shown.motion), k);
    if (k < 1 || !still(shown.motion)) frame = requestAnimationFrame(draw);
  };
  const redraw = () => (frame ||= requestAnimationFrame(draw));
  calm.addEventListener('change', redraw);

  return {
    update(a, since) {
      root.classList.toggle('on', !!a);
      root.setAttribute('aria-hidden', String(!a));
      if (!a) {
        shown = undefined; // the last words stay while the line folds away
        return;
      }
      root.classList.toggle('waiting', a.motion === 'wait');
      if (a.motion !== shown?.motion) {
        previous = shown?.motion;
        changedAt = performance.now();
      }
      shown = a;
      redraw();
      const text = `${a.label}…`;
      if (label?.textContent !== text) {
        const old = label;
        if (old) {
          old.classList.add('out');
          setTimeout(() => old.remove(), 260);
        }
        label = document.createElement('span');
        label.className = 'w-label';
        label.textContent = text;
        labels.append(label);
      }
      const secs = since === undefined || a.motion === 'wait' ? undefined : Math.max(0, Math.floor((Date.now() - since) / 1000));
      time.textContent = secs === undefined ? '' : secs >= 60 ? `${Math.floor(secs / 60)}m ${secs % 60}s` : `${secs}s`;
    },
  };
}
