import { spawn, type ChildProcess } from 'node:child_process';
import { connect, type Socket } from 'node:net';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { run, runOk, TOOLS, toolEnv } from '../proc.js';
import { clamp01, StreamSource, type InputEvent, type Quality } from './source.js';

/** The server jar version must match this client implementation exactly. */
export const SCRCPY_VERSION = '5.0.1';
export const SCRCPY_JAR = join(dirname(fileURLToPath(import.meta.url)), `../../vendor/scrcpy-server-v${SCRCPY_VERSION}.jar`);
export const SCRCPY_JAR_SHA256 = '764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536';
const REMOTE_JAR = '/data/local/tmp/rift-scrcpy.jar';

const PRESETS: Record<Quality, { maxSize: number; fps: number; bitrate: number }> = {
  low: { maxSize: 960, fps: 24, bitrate: 2_000_000 },
  balanced: { maxSize: 1280, fps: 30, bitrate: 4_000_000 },
  sharp: { maxSize: 1600, fps: 60, bitrate: 8_000_000 },
};

// Control message types (scrcpy v5 ControlMessage.java)
const MSG_INJECT_KEYCODE = 0;
const MSG_INJECT_TEXT = 1;
const MSG_INJECT_TOUCH = 2;
const MSG_BACK_OR_SCREEN_ON = 4;
const MSG_ROTATE_DEVICE = 11;
const MSG_RESET_VIDEO = 17;
// Android KeyEvent codes
export const KEYCODES: Record<string, number> = {
  home: 3,
  back: 4,
  volumeUp: 24,
  volumeDown: 25,
  lock: 26,
  appSwitch: 187,
  enter: 66,
  backspace: 67,
  tab: 61,
  escape: 111,
  up: 19,
  down: 20,
  left: 21,
  right: 22,
  delete: 112,
  space: 62,
};
const MOTION: Record<string, number> = { down: 0, up: 1, move: 2, cancel: 3 };

/**
 * Android emulator via scrcpy-server (Apache-2.0): H.264 from inside the device and a control
 * socket for multi-touch, keys and text. Independent of any Mac window, so it works headless.
 */
export class ScrcpySource extends StreamSource {
  private server?: ChildProcess;
  private video?: Socket;
  private control?: Socket;
  private port = 0;
  private stopped = false;
  private config?: Buffer; // SPS/PPS, prepended to the next keyframe
  /** scrcpy NPEs (killing its control thread) on RESET_VIDEO before capture has started. */
  private capturing = false;

  constructor(readonly serial: string) {
    super();
    this.label = `android ${serial}`;
  }

  private adb(...args: string[]) {
    return runOk(TOOLS.adb, ['-s', this.serial, ...args]);
  }

  async start(quality: Quality): Promise<void> {
    this.stopped = false;
    this.capturing = false;
    const p = PRESETS[quality];
    const scid = Math.floor(Math.random() * 0x7fffffff).toString(16).padStart(8, '0');
    this.port = 27200 + Math.floor(Math.random() * 500);
    await this.adb('push', SCRCPY_JAR, REMOTE_JAR);
    await this.adb('forward', `tcp:${this.port}`, `localabstract:scrcpy_${scid}`);
    this.server = spawn(
      TOOLS.adb,
      [
        '-s', this.serial, 'shell', `CLASSPATH=${REMOTE_JAR}`, 'app_process', '/', 'com.genymobile.scrcpy.Server', SCRCPY_VERSION,
        `scid=${scid}`, 'tunnel_forward=true', 'audio=false', 'control=true', 'video_codec=h264',
        `max_size=${p.maxSize}`, `max_fps=${p.fps}`, `video_bit_rate=${p.bitrate}`,
        'video_codec_options=i-frame-interval=1', 'cleanup=true', 'log_level=warn',
      ],
      { env: toolEnv(), stdio: ['ignore', 'pipe', 'pipe'] },
    );
    this.server.on('exit', () => !this.stopped && this.emit('end'));
    this.server.stderr?.on('data', (d) => console.error('[scrcpy]', String(d).trim()));

    // With a forward tunnel, connect() succeeds before the server listens: wait for the dummy byte.
    let first: Buffer | undefined;
    for (let i = 0; i < 100 && !this.video; i++) {
      const s = await tcp(this.port).catch(() => undefined);
      if (s) {
        first = await new Promise<Buffer | undefined>((res) => {
          s.once('data', res);
          s.once('close', () => res(undefined));
          setTimeout(() => res(undefined), 400);
        });
        if (first?.length) this.video = s;
        else s.destroy();
      }
      if (!this.video) await new Promise((r) => setTimeout(r, 100));
    }
    if (!this.video || !first) throw new Error('scrcpy server did not answer');
    this.control = await tcp(this.port);
    this.control.on('data', () => {}); // device messages (clipboard) are ignored for now
    this.control.on('error', () => {});
    this.readVideo(this.video, first);
  }

  private readVideo(sock: Socket, initial: Buffer): void {
    // dummy byte (1) + device name (64) + codec id (4), then session/media packets with 12-byte headers.
    let buf: Buffer = initial.subarray(1);
    let headerDone = false;
    sock.on('data', (d: Buffer) => {
      buf = buf.length ? Buffer.concat([buf, d]) : d;
      for (;;) {
        if (!headerDone) {
          if (buf.length < 68) return;
          buf = buf.subarray(68);
          headerDone = true;
        }
        if (buf.length < 12) return;
        if (buf[0] & 0x80) {
          this.setSize(buf.readUInt32BE(4), buf.readUInt32BE(8));
          buf = buf.subarray(12);
          continue;
        }
        const size = buf.readUInt32BE(8);
        if (buf.length < 12 + size) return;
        const isConfig = (buf[0] & 0x40) !== 0;
        const isKey = (buf[0] & 0x20) !== 0;
        const pkt = Buffer.from(buf.subarray(12, 12 + size));
        buf = buf.subarray(12 + size);
        if (isConfig) {
          this.config = pkt;
          continue;
        }
        this.capturing = true;
        this.emit('frame', isKey && this.config ? Buffer.concat([this.config, pkt]) : pkt, isKey);
      }
    });
    sock.on('error', (e) => !this.stopped && this.emit('error', e));
    sock.on('close', () => !this.stopped && this.emit('end'));
  }

  /** RESET_VIDEO restarts the encoder, which begins with config + keyframe. */
  requestKeyframe(): void {
    // Before the first frame the encoder is about to emit config + keyframe anyway.
    if (!this.capturing) return;
    this.control?.write(Buffer.from([MSG_RESET_VIDEO]));
  }

  input(ev: InputEvent): void {
    const c = this.control;
    if (!c || !this.width) return;
    switch (ev.type) {
      case 'touch': {
        const m = Buffer.alloc(32);
        let o = 0;
        m.writeUInt8(MSG_INJECT_TOUCH, o++);
        m.writeUInt8(MOTION[ev.action], o++);
        m.writeBigInt64BE(BigInt(ev.pointer ?? 0), o); o += 8;
        m.writeInt32BE(Math.round(clamp01(ev.x) * this.width), o); o += 4;
        m.writeInt32BE(Math.round(clamp01(ev.y) * this.height), o); o += 4;
        m.writeUInt16BE(this.width, o); o += 2;
        m.writeUInt16BE(this.height, o); o += 2;
        m.writeUInt16BE(ev.action === 'up' || ev.action === 'cancel' ? 0 : 0xffff, o); o += 2; // pressure
        m.writeInt32BE(0, o); o += 4; // action button
        m.writeInt32BE(0, o); // buttons
        c.write(m);
        break;
      }
      case 'text': {
        const text = Buffer.from(ev.text, 'utf8');
        const m = Buffer.alloc(5);
        m.writeUInt8(MSG_INJECT_TEXT, 0);
        m.writeUInt32BE(text.length, 1);
        c.write(Buffer.concat([m, text]));
        break;
      }
      case 'key':
        this.key(KEYCODES[ev.key]);
        break;
      case 'button':
        if (ev.button === 'rotate') c.write(Buffer.from([MSG_ROTATE_DEVICE]));
        else if (ev.button === 'back') {
          c.write(Buffer.from([MSG_BACK_OR_SCREEN_ON, 0]));
          c.write(Buffer.from([MSG_BACK_OR_SCREEN_ON, 1]));
        } else this.key(KEYCODES[ev.button]);
        break;
    }
  }

  private key(code: number | undefined): void {
    if (code === undefined || !this.control) return;
    for (const action of [0, 1]) {
      const m = Buffer.alloc(14);
      m.writeUInt8(MSG_INJECT_KEYCODE, 0);
      m.writeUInt8(action, 1);
      m.writeInt32BE(code, 2);
      m.writeInt32BE(0, 6); // repeat
      m.writeInt32BE(0, 10); // meta state
      this.control.write(m);
    }
  }

  async stop(): Promise<void> {
    this.stopped = true;
    this.video?.destroy();
    this.control?.destroy();
    this.server?.kill('SIGTERM');
    if (this.port) await run(TOOLS.adb, ['-s', this.serial, 'forward', '--remove', `tcp:${this.port}`]);
  }
}

function tcp(port: number): Promise<Socket> {
  return new Promise((res, rej) => {
    const s = connect(port, '127.0.0.1', () => res(s));
    s.once('error', rej);
  });
}
