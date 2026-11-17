import * as ndc from 'node-datachannel';
import type { BrowserPage } from './browser.js';
import type { StreamSource } from './source.js';
import { VideoPeer } from './webrtc.js';

const { PeerConnection } = ndc as any;

/** What a preview self-test measured. `ok` means video went all the way through WebRTC. */
export interface PreviewCheckResult {
  ok: boolean;
  target: 'web' | 'android' | 'ios';
  device?: string;
  /** How long the source took to start (ffmpeg + Chrome, scrcpy, idb). */
  startMs?: number;
  frames: number;
  keyframes: number;
  rtpPackets: number;
  kb: number;
  width?: number;
  height?: number;
  /** Web only: a swipe scrolled the test page (input reaches the preview). */
  inputOk?: boolean;
  /** Plain-language cause when `ok` is false. */
  error?: string;
  code?: string;
}

/** A long colourful page, so swipes scroll it and the screencast has changes to send. */
export const SELF_TEST_PAGE =
  'data:text/html,' +
  encodeURIComponent(
    '<meta name=viewport content="width=device-width"><body style="font:24px system-ui;margin:0">' +
      Array.from({ length: 80 }, (_, i) => `<p style="margin:0;padding:24px;background:hsl(${i * 9} 70% 80%)">Rift preview check ${i}</p>`).join('') +
      '</body>',
  );

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/**
 * Runs `src` into a VideoPeer and a local receiving peer for `seconds`, counting frames and RTP
 * packets: the same path video takes to the phone, minus the network. With `page`, also swipes
 * the page and checks it scrolled.
 */
export async function loopback(src: StreamSource, target: PreviewCheckResult['target'], opts: { page?: BrowserPage; seconds?: number; device?: string } = {}): Promise<PreviewCheckResult> {
  const res: PreviewCheckResult = { ok: false, target, device: opts.device, frames: 0, keyframes: 0, rtpPackets: 0, kb: 0 };
  let bytes = 0;
  const sender = new VideoPeer({});
  const recv = new PeerConnection('rift-self-test', { iceServers: [] });
  const keep: any[] = []; // node-datachannel objects must stay referenced or they get collected
  let sourceError: string | undefined;
  try {
    recv.onLocalDescription((sdp: string, type: string) => type === 'answer' && sender.setAnswer(sdp));
    recv.onLocalCandidate((c: string, mid: string) => sender.addIce(c, mid));
    recv.onTrack((track: any) => {
      keep.push(track);
      track.onMessage((m: Buffer) => {
        res.rtpPackets++;
        bytes += m.length;
      });
    });
    recv.onDataChannel((dc: any) => keep.push(dc));
    sender.on('signal', (s: any) => (s.type === 'offer' ? recv.setRemoteDescription(s.sdp, 'offer') : s.type === 'ice' && recv.addRemoteCandidate(s.candidate, s.mid)));
    sender.on('keyframe', () => src.requestKeyframe());
    src.on('frame', (f: Buffer, key: boolean) => {
      res.frames++;
      if (key) res.keyframes++;
      sender.sendFrame(f);
    });
    src.on('size', (s: { width: number; height: number }) => {
      res.width = s.width;
      res.height = s.height;
    });
    src.on('error', (e: Error) => (sourceError = e.message));

    const t0 = Date.now();
    await withTimeout(src.start('balanced'), 30_000, 'The video source did not start within 30 seconds');
    res.startMs = Date.now() - t0;
    src.requestKeyframe();

    const seconds = opts.seconds ?? 5;
    if (opts.page) {
      // Swipe up a few times; the page should scroll and send new frames.
      for (let i = 0; i < 3; i++) {
        await sleep((seconds * 1000) / 4);
        src.input({ type: 'touch', action: 'down', x: 0.5, y: 0.7 });
        for (let s = 1; s <= 8; s++) {
          await sleep(25);
          src.input({ type: 'touch', action: 'move', x: 0.5, y: 0.7 - s * 0.05 });
        }
        src.input({ type: 'touch', action: 'up', x: 0.5, y: 0.3 });
      }
      await sleep((seconds * 1000) / 4);
      const y = await opts.page.send('Runtime.evaluate', { expression: 'scrollY', returnByValue: true }).catch(() => undefined);
      res.inputOk = Number((y as any)?.result?.value ?? 0) > 0;
    } else {
      await sleep(seconds * 1000);
    }
    res.width ??= src.width || undefined;
    res.height ??= src.height || undefined;
  } catch (e) {
    res.error = (e as Error).message;
  } finally {
    res.kb = Math.round(bytes / 1024);
    await src.stop().catch(() => undefined);
    src.removeAllListeners();
    sender.close();
    try {
      recv.close();
    } catch {
      /* closed */
    }
    keep.length = 0;
  }
  return judge(res, sourceError);
}

/** Turns the counters into ok / a plain cause. */
export function judge(res: PreviewCheckResult, sourceError?: string): PreviewCheckResult {
  if (res.error || sourceError) {
    res.error = explain(res.target, res.error ?? sourceError!);
    res.code ??= 'source-failed';
    return res;
  }
  if (!res.frames) return { ...res, code: 'no-frames', error: noFrames(res.target) };
  if (!res.keyframes) return { ...res, code: 'no-keyframe', error: 'Video frames arrived but no keyframe, so the phone could not start decoding. Try again; if it repeats, reinstall Rift.' };
  if (!res.rtpPackets) return { ...res, code: 'no-rtp', error: 'Video was encoded but did not pass through WebRTC on this computer. Reinstall Rift (its WebRTC module may be damaged).' };
  if (res.target === 'web' && res.inputOk === false) return { ...res, ok: true, code: 'no-input', error: 'Video works, but touches did not reach the page.' };
  return { ...res, ok: true };
}

function noFrames(target: PreviewCheckResult['target']): string {
  if (target === 'web') return 'Chrome started but ffmpeg produced no video. Check that ffmpeg is a full build with an H.264 encoder.';
  if (target === 'android') return 'The emulator sent no video. Restart the emulator and try again.';
  return 'The simulator sent no video. Restart the simulator (and idb_companion) and try again.';
}

function explain(target: PreviewCheckResult['target'], msg: string): string {
  if (/ffmpeg.*(not found|ENOENT)/i.test(msg)) return 'ffmpeg is not installed (needed for the web preview).';
  if (/chrome/i.test(msg) && /not installed|did not start/i.test(msg)) return `Chrome could not start: ${msg}`;
  if (target === 'android' && /scrcpy|version/i.test(msg)) return `The Android video server failed: ${msg}`;
  if (target === 'ios' && /idb|companion|grpc|UNAVAILABLE/i.test(msg)) return `idb_companion did not answer: ${msg}`;
  return msg;
}

async function withTimeout<T>(p: Promise<T>, ms: number, message: string): Promise<T> {
  let t: NodeJS.Timeout | undefined;
  try {
    return await Promise.race([p, new Promise<never>((_, rej) => (t = setTimeout(() => rej(new Error(message)), ms)))]);
  } finally {
    clearTimeout(t);
  }
}
