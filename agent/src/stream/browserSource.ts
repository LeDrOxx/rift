import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { TOOLS, toolEnv } from '../proc.js';
import type { BrowserPage, Viewport } from './browser.js';
import { AnnexBSplitter } from './h264.js';
import { clamp01, StreamSource, type InputEvent, type Quality } from './source.js';

const PRESETS: Record<Quality, { longSide: number; fps: number; bitrate: number; jpeg: number }> = {
  low: { longSide: 960, fps: 15, bitrate: 1_500_000, jpeg: 60 },
  balanced: { longSide: 1280, fps: 24, bitrate: 3_000_000, jpeg: 75 },
  sharp: { longSide: 1920, fps: 30, bitrate: 6_000_000, jpeg: 85 },
};

const even = (n: number) => Math.max(2, Math.round(n / 2) * 2);

/** Encoded frame size for a viewport: device pixels, scaled down so the long side fits the preset. */
export function frameSize(v: Viewport, quality: Quality): { width: number; height: number } {
  const w = v.width * v.dpr;
  const h = v.height * v.dpr;
  const s = Math.min(1, PRESETS[quality].longSide / Math.max(w, h));
  return { width: even(w * s), height: even(h * s) };
}

type Encoder = 'h264_videotoolbox' | 'libx264';

const FFMPEG_HINT = process.platform === 'darwin' ? 'brew install ffmpeg' : process.platform === 'win32' ? 'winget install ffmpeg, then restart Rift' : 'install ffmpeg with your package manager';

function ffmpegError(e: Error): Error {
  return new Error((e as NodeJS.ErrnoException).code === 'ENOENT' ? `ffmpeg not found (${FFMPEG_HINT})` : e.message);
}

/** Resolves once the process has started; rejects if it could not be started at all. */
function spawned(proc: ChildProcessWithoutNullStreams): Promise<void> {
  return new Promise((resolve, reject) => {
    proc.once('spawn', resolve);
    proc.once('error', (e) => reject(ffmpegError(e)));
  });
}

/**
 * A Chrome page as a video source. Chrome's screencast sends JPEGs only when the page changes;
 * the latest one is fed to ffmpeg at a steady rate, so ffmpeg emits a keyframe every second
 * (like idb) and a phone that joins late gets a picture right away. Input goes to the page.
 */
export class BrowserSource extends StreamSource {
  private ffmpeg?: ChildProcessWithoutNullStreams;
  private ticker?: NodeJS.Timeout;
  private last?: Buffer;
  private quality: Quality = 'balanced';
  private encoder: Encoder = process.platform === 'darwin' ? 'h264_videotoolbox' : 'libx264';
  private stopped = false;
  private onFrame = (p: any) => this.screencastFrame(p);
  private onViewport = () => void this.reconfigure();
  private onClosed = () => this.emit('end');

  constructor(readonly page: BrowserPage, private homeUrl: () => string | undefined) {
    super();
    this.label = 'web preview';
  }

  async start(quality: Quality): Promise<void> {
    this.quality = quality;
    this.page.on('frame', this.onFrame);
    this.page.on('viewport', this.onViewport);
    this.page.on('closed', this.onClosed);
    await this.page.send('Page.bringToFront').catch(() => undefined);
    // Fail the request (the phone shows the message) instead of streaming black when ffmpeg is missing.
    await spawned(this.startEncoder());
    await this.startScreencast();
    const fps = PRESETS[quality].fps;
    this.ticker = setInterval(() => this.feed(), Math.round(1000 / fps));
  }

  private async startScreencast(): Promise<void> {
    const { width, height } = frameSize(this.page.viewport, this.quality);
    await this.page.send('Page.stopScreencast').catch(() => undefined);
    await this.page.send('Page.startScreencast', { format: 'jpeg', quality: PRESETS[this.quality].jpeg, maxWidth: width, maxHeight: height, everyNthFrame: 1 });
  }

  /** The viewport changed size: restart the encoder at the new size (cheap) and re-request frames. */
  private async reconfigure(): Promise<void> {
    if (this.stopped) return;
    this.last = undefined;
    this.stopEncoder();
    this.startEncoder();
    await this.startScreencast().catch((e) => this.emit('error', e));
  }

  private startEncoder(): ChildProcessWithoutNullStreams {
    const { width, height } = frameSize(this.page.viewport, this.quality);
    const p = PRESETS[this.quality];
    const enc =
      this.encoder === 'h264_videotoolbox'
        ? ['-c:v', 'h264_videotoolbox', '-realtime', '1', '-profile:v', 'baseline', '-allow_sw', '1']
        : ['-c:v', 'libx264', '-preset', 'ultrafast', '-tune', 'zerolatency', '-profile:v', 'baseline'];
    const args = [
      '-hide_banner', '-loglevel', 'error',
      // Low-latency input: no probing delay, no input buffering.
      '-fflags', 'nobuffer', '-probesize', '32', '-analyzeduration', '0',
      '-f', 'image2pipe', '-framerate', String(p.fps), '-c:v', 'mjpeg', '-i', '-',
      '-vf', `scale=${width}:${height}:flags=bicubic,format=yuv420p`,
      '-fps_mode', 'passthrough',
      ...enc,
      '-g', String(p.fps), '-bf', '0', '-b:v', String(p.bitrate), '-maxrate', String(p.bitrate * 1.5), '-bufsize', String(p.bitrate),
      '-bsf:v', 'dump_extra=freq=keyframe',
      // Write each frame to the pipe at once (otherwise small frames sit in a 32 KB buffer).
      '-flush_packets', '1',
      '-f', 'h264', '-',
    ];
    const proc = spawn(TOOLS.ffmpeg, args, { env: toolEnv(), windowsHide: true });
    this.ffmpeg = proc;
    const startedAt = Date.now();
    let frames = 0;
    let stderr = '';
    const splitter = new AnnexBSplitter((frame, key) => {
      frames++;
      this.emit('frame', frame, key);
    });
    proc.stdout.on('data', (c: Buffer) => splitter.push(c));
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (d: string) => (stderr = (stderr + d).slice(-2000)));
    proc.stdin.on('error', () => undefined);
    proc.on('error', (e) => {
      if (this.ffmpeg !== proc || this.stopped) return;
      this.ffmpeg = undefined;
      this.emit('error', ffmpegError(e));
      this.emit('end');
    });
    proc.on('exit', (code) => {
      if (this.ffmpeg !== proc || this.stopped) return;
      this.ffmpeg = undefined;
      // No hardware encoder (or it refused the size): fall back to x264 once.
      if (this.encoder === 'h264_videotoolbox' && frames === 0 && Date.now() - startedAt < 5000) {
        console.error(`[browser] VideoToolbox encoder failed (${stderr.trim().split('\n').pop() ?? code}); using libx264`);
        this.encoder = 'libx264';
        this.startEncoder();
        return;
      }
      this.emit('error', new Error(`ffmpeg exited (${code}): ${stderr.trim().split('\n').pop() ?? ''}`));
      this.emit('end');
    });
    this.setSize(width, height);
    return proc;
  }

  private stopEncoder(): void {
    const f = this.ffmpeg;
    this.ffmpeg = undefined;
    if (f) {
      f.stdin.destroy();
      f.kill('SIGKILL');
    }
  }

  private screencastFrame(p: { data: string; sessionId: number }): void {
    void this.page.send('Page.screencastFrameAck', { sessionId: p.sessionId }).catch(() => undefined);
    this.last = Buffer.from(p.data, 'base64');
  }

  private feed(): void {
    const f = this.ffmpeg;
    if (!f || !this.last || !f.stdin.writable) return;
    if (f.stdin.writableLength > 4 * 1024 * 1024) return; // encoder is behind: skip a tick
    f.stdin.write(this.last);
  }

  /** ffmpeg emits a keyframe every second on its own. */
  requestKeyframe(): void {}

  input(ev: InputEvent): void {
    switch (ev.type) {
      case 'touch':
        return this.page.touch(ev.action, clamp01(ev.x), clamp01(ev.y), ev.pointer ?? 0);
      case 'text':
        return this.page.text(ev.text);
      case 'key':
        return this.page.key(ev.key);
      case 'button':
        if (ev.button === 'back') void this.page.back().catch(() => undefined);
        else if (ev.button === 'home') {
          const url = this.homeUrl();
          if (url) void this.page.navigate(url).catch(() => undefined);
        } else if (ev.button === 'rotate') {
          const v = this.page.viewport;
          void this.page.setViewport({ ...v, width: v.height, height: v.width }).catch(() => undefined);
        }
        return;
    }
  }

  async stop(): Promise<void> {
    this.stopped = true;
    if (this.ticker) clearInterval(this.ticker);
    this.page.off('frame', this.onFrame);
    this.page.off('viewport', this.onViewport);
    this.page.off('closed', this.onClosed);
    await this.page.send('Page.stopScreencast').catch(() => undefined);
    this.stopEncoder();
  }
}
