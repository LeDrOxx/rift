import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { TOOLS, toolEnv } from '../proc.js';
import { AnnexBSplitter } from './h264.js';
import { clamp01, StreamSource, type InputEvent, type Quality } from './source.js';

const require = createRequire(import.meta.url);
const grpc = require('@grpc/grpc-js');
const loader = require('@grpc/proto-loader');
const PROTO = join(dirname(fileURLToPath(import.meta.url)), '../../vendor/idb/idb.proto');

let idbPkg: any;
function idbPackage(): any {
  if (!idbPkg) {
    const def = loader.loadSync(PROTO, { keepCase: true, longs: Number, enums: String, defaults: true, oneofs: true });
    idbPkg = grpc.loadPackageDefinition(def).idb;
  }
  return idbPkg;
}

const PRESETS: Record<Quality, { scale: number; fps: number; bitrate: number }> = {
  low: { scale: 0.4, fps: 24, bitrate: 1_500_000 },
  balanced: { scale: 0.5, fps: 30, bitrate: 3_000_000 },
  sharp: { scale: 0.75, fps: 60, bitrate: 6_000_000 },
};

/** USB HID usage codes for typing into the simulator keyboard. */
const HID_KEYS: Record<string, [number, boolean]> = (() => {
  const m: Record<string, [number, boolean]> = {};
  for (let i = 0; i < 26; i++) {
    m[String.fromCharCode(97 + i)] = [4 + i, false];
    m[String.fromCharCode(65 + i)] = [4 + i, true];
  }
  '1234567890'.split('').forEach((c, i) => (m[c] = [30 + i, false]));
  '!@#$%^&*()'.split('').forEach((c, i) => (m[c] = [30 + i, true]));
  const plain: Array<[string, number]> = [['\n', 40], ['\t', 43], [' ', 44], ['-', 45], ['=', 46], ['[', 47], [']', 48], ['\\', 49], [';', 51], ["'", 52], ['`', 53], [',', 54], ['.', 55], ['/', 56]];
  const shifted: Array<[string, number]> = [['_', 45], ['+', 46], ['{', 47], ['}', 48], ['|', 49], [':', 51], ['"', 52], ['~', 53], ['<', 54], ['>', 55], ['?', 56]];
  for (const [c, k] of plain) m[c] = [k, false];
  for (const [c, k] of shifted) m[c] = [k, true];
  return m;
})();
const HID_SHIFT = 225;
export const NAMED_KEYS: Record<string, number> = {
  enter: 40,
  escape: 41,
  backspace: 42,
  tab: 43,
  space: 44,
  delete: 76,
  right: 79,
  left: 80,
  down: 81,
  up: 82,
};
const ORIENTATIONS = ['PORTRAIT', 'LANDSCAPE_LEFT', 'PORTRAIT_UPSIDE_DOWN', 'LANDSCAPE_RIGHT'];
/** idb sends ~fps frames even for a static screen, so this long without data means the stream is stuck. */
const STALL_MS = 5000;
/** Minimum gap between automatic recoveries, so a broken simulator doesn't respawn the companion in a loop. */
const RECOVER_GAP_MS = 10_000;

/**
 * iOS Simulator via idb_companion: H.264 straight from the simulator framebuffer (works with the
 * Mac locked and without the Simulator window) and HID touches over a persistent gRPC stream.
 * The companion listens on a private Unix socket, never on the network.
 */
export class IdbSource extends StreamSource {
  private companion?: ChildProcess;
  private client: any;
  private video: any;
  private hid: any;
  private sock = '';
  private spawns = 0;
  private points = { w: 0, h: 0 };
  private orientation = 0;
  private quality: Quality = 'balanced';
  private stopped = false;
  private lastData = 0;
  private lastRecover = 0;
  private recovering = false;
  private watchdog?: NodeJS.Timeout;

  constructor(readonly udid: string) {
    super();
    this.label = `ios ${udid.slice(0, 8)}`;
  }

  async start(quality: Quality): Promise<void> {
    this.quality = quality;
    this.stopped = false;
    await this.connect();
    clearInterval(this.watchdog);
    this.watchdog = setInterval(() => {
      if (Date.now() - this.lastData > STALL_MS) void this.recover('no video for 5 s');
    }, 1000);
  }

  private async connect(): Promise<void> {
    await this.ensureCompanion();
    const desc: any = await new Promise((res, rej) => this.client.describe({}, (e: any, r: any) => (e ? rej(e) : res(r))));
    const sd = desc.target_description.screen_dimensions;
    this.points = { w: sd.width_points, h: sd.height_points };
    const p = PRESETS[this.quality];
    this.setSize(Math.round(sd.width * p.scale), Math.round(sd.height * p.scale));
    this.startVideo();
  }

  /**
   * A companion bound to the simulator display keeps running but goes silent once that display
   * changes (e.g. while an app is being installed and launched). Replace it with a fresh one.
   */
  private async recover(reason: string): Promise<void> {
    if (this.stopped || this.recovering || Date.now() - this.lastRecover < RECOVER_GAP_MS) return;
    this.recovering = true;
    this.lastRecover = Date.now();
    console.error(`[idb] restarting video (${reason})`);
    try {
      this.releaseAll('video restart');
      this.teardown();
      await this.connect();
    } catch (e) {
      if (!this.stopped) this.emit('error', new Error(`video restart failed: ${(e as Error).message}`));
    } finally {
      this.recovering = false;
      this.lastData = Date.now(); // give the new stream (or the next attempt) a full stall window
    }
  }

  private async ensureCompanion(): Promise<void> {
    if (this.client) return;
    // A fresh path per companion: a replaced companion may unlink its socket as it exits.
    this.sock = join(tmpdir(), `rift-idb-${this.udid.slice(0, 8)}-${this.spawns++ % 10}.sock`);
    if (existsSync(this.sock)) rmSync(this.sock);
    const proc = spawn(TOOLS.idbCompanion, ['--udid', this.udid, '--grpc-domain-sock', this.sock], { env: toolEnv(), stdio: ['ignore', 'pipe', 'pipe'] });
    this.companion = proc;
    proc.on('exit', (code) => {
      // Ignore companions we replaced or stopped on purpose.
      if (!this.stopped && this.companion === proc) this.emit('error', new Error(`idb_companion exited (${code})`));
    });
    for (let i = 0; i < 100 && !existsSync(this.sock); i++) await new Promise((r) => setTimeout(r, 100));
    if (!existsSync(this.sock)) throw new Error('idb_companion did not start');
    const idb = idbPackage();
    this.client = new idb.CompanionService(`unix://${this.sock}`, grpc.credentials.createInsecure(), {
      'grpc.max_receive_message_length': 64 * 1024 * 1024,
    });
  }

  private startVideo(): void {
    const p = PRESETS[this.quality];
    const splitter = new AnnexBSplitter((frame, key) => this.emit('frame', frame, key));
    const video = this.client.video_stream();
    this.video = video;
    this.lastData = Date.now();
    const current = () => !this.stopped && this.video === video;
    video.on('data', (m: any) => {
      if (!m.payload?.data?.length) return;
      this.lastData = Date.now();
      splitter.push(m.payload.data);
    });
    video.on('error', (e: any) => {
      if (current() && e.code !== grpc.status.CANCELLED) this.emit('error', new Error(`video: ${e.details ?? e.message}`));
    });
    video.on('end', () => current() && !this.recovering && this.emit('end'));
    video.write({
      start: { fps: p.fps, format: 'H264', scale_factor: p.scale, avg_bitrate: p.bitrate, key_frame_rate: 1, compression_quality: 0.2 },
    });
  }

  /** idb emits a keyframe every second (key_frame_rate 1); restarting the stream is a faster fallback. */
  requestKeyframe(): void {
    // Cheap enough: frames arrive at most 1 s later anyway. Nothing to do.
  }

  private hidStream(): any {
    if (!this.hid) {
      const hid = this.client.hid((e: any) => {
        if (this.hid === hid) this.hid = undefined;
        if (!e || this.stopped) return;
        const msg = String(e.details ?? e.message);
        console.error('[idb] hid:', msg);
        if (/display changed/i.test(msg)) void this.recover('simulator display changed');
      });
      this.hid = hid;
    }
    return this.hid;
  }

  private press(action: any, direction: 'DOWN' | 'UP'): void {
    this.hidStream().write({ press: { action, direction } });
  }

  input(ev: InputEvent): void {
    if (!this.client) return;
    switch (ev.type) {
      case 'touch': {
        const point = { x: clamp01(ev.x) * this.points.w, y: clamp01(ev.y) * this.points.h };
        // idb models a drag as repeated DOWN events at new positions, then UP.
        const dir = ev.action === 'up' || ev.action === 'cancel' ? 'UP' : 'DOWN';
        this.press({ touch: { point } }, dir);
        break;
      }
      case 'text':
        for (const ch of ev.text) {
          const k = HID_KEYS[ch];
          if (!k) continue;
          if (k[1]) this.press({ key: { keycode: HID_SHIFT } }, 'DOWN');
          this.press({ key: { keycode: k[0] } }, 'DOWN');
          this.press({ key: { keycode: k[0] } }, 'UP');
          if (k[1]) this.press({ key: { keycode: HID_SHIFT } }, 'UP');
        }
        break;
      case 'key': {
        const code = NAMED_KEYS[ev.key];
        if (code) {
          this.press({ key: { keycode: code } }, 'DOWN');
          this.press({ key: { keycode: code } }, 'UP');
        }
        break;
      }
      case 'button': {
        if (ev.button === 'rotate') {
          this.orientation = (this.orientation + 1) % 4;
          this.hidStream().write({ orientation: { orientation: ORIENTATIONS[this.orientation] } });
          break;
        }
        const map: Record<string, string> = { home: 'HOME', lock: 'LOCK', volumeUp: 'VOLUME_UP', volumeDown: 'VOLUME_DOWN', back: 'HOME', appSwitch: 'HOME' };
        const button = map[ev.button];
        if (ev.button === 'appSwitch') {
          // Double-press home opens the app switcher.
          for (let i = 0; i < 2; i++) {
            this.press({ button: { button } }, 'DOWN');
            this.press({ button: { button } }, 'UP');
          }
        } else {
          this.press({ button: { button } }, 'DOWN');
          this.press({ button: { button } }, 'UP');
        }
        break;
      }
    }
  }

  async stop(): Promise<void> {
    this.stopped = true;
    clearInterval(this.watchdog);
    this.teardown();
  }

  /** Closes the streams, client and companion (stop() and recover() both use this). */
  private teardown(): void {
    const video = this.video, hid = this.hid, companion = this.companion;
    this.video = this.hid = this.companion = undefined;
    try {
      video?.write({ stop: {} });
      video?.end();
    } catch {
      /* already closed */
    }
    try {
      hid?.end();
    } catch {
      /* already closed */
    }
    this.client?.close();
    this.client = undefined;
    companion?.kill('SIGTERM');
    if (this.sock && existsSync(this.sock)) rmSync(this.sock, { force: true });
  }
}
