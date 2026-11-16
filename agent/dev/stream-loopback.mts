// Manual check: device → source → VideoPeer → local receiver.
// Usage: npx tsx dev/stream-loopback.mts <ios|android> <udid|serial>
//        npx tsx dev/stream-loopback.mts web <phone|tablet|laptop|desktop> [url]   (Rift's headless Chrome)
import * as ndc from 'node-datachannel';
import { ChromeBrowser, VIEWPORT_PRESETS } from '../src/stream/browser.js';
import { BrowserSource } from '../src/stream/browserSource.js';
import { IdbSource } from '../src/stream/idbSource.js';
import { ScrcpySource } from '../src/stream/scrcpySource.js';
import { VideoPeer } from '../src/stream/webrtc.js';
const { PeerConnection, Video } = ndc as any;

const [platform, id, url] = process.argv.slice(2);
const browser = platform === 'web' ? new ChromeBrowser() : undefined;
// A long page, so the swipes below scroll it and the screencast has changes to send.
const DEMO = 'data:text/html,' + encodeURIComponent('<meta name=viewport content="width=device-width"><body style="font:24px system-ui">' + Array.from({ length: 80 }, (_, i) => `<p style="background:hsl(${i * 9} 70% 80%)">Row ${i}</p>`).join('') + '</body>');
let page;
if (browser) {
  page = await browser.page('/loopback', VIEWPORT_PRESETS[id] ?? VIEWPORT_PRESETS.laptop);
  await page.send('Page.navigate', { url: url ?? DEMO });
}
const src = page ? new BrowserSource(page, () => undefined) : platform === 'ios' ? new IdbSource(id) : new ScrcpySource(id);
const sender = new VideoPeer({});
const recv = new PeerConnection('recv', { iceServers: [] });
let rtp = 0, bytes = 0, frames = 0, keyframes = 0, inputs = 0;
recv.onLocalDescription((sdp: string, type: string) => type === 'answer' && sender.setAnswer(sdp));
recv.onLocalCandidate((c: string, mid: string) => sender.addIce(c, mid));
const keep: any[] = []; recv.onTrack((track: any) => { keep.push(track); track.onMessage((m: Buffer) => { rtp++; bytes += m.length; }); });
recv.onDataChannel((dc: any) => { keep.push(dc); dc.onMessage((m: any) => console.log('control →', String(m))); });
sender.on('signal', (s: any) => s.type === 'offer' ? recv.setRemoteDescription(s.sdp, 'offer') : s.type === 'ice' && recv.addRemoteCandidate(s.candidate, s.mid));
sender.on('state', (s: string) => console.log('peer', s));
sender.on('keyframe', () => src.requestKeyframe());
src.on('frame', (f: Buffer, k: boolean) => { frames++; if (k) keyframes++; sender.sendFrame(f); });
src.on('size', (s: any) => console.log('size', s));
src.on('error', (e: Error) => console.log('source error', e.message));
const t0 = Date.now();
await src.start('balanced');
console.log('source started in', Date.now() - t0, 'ms');
// swipe to make the screen change (so the encoder produces frames)
for (let i = 0; i < 3; i++) {
  await new Promise((r) => setTimeout(r, 1200));
  src.input({ type: 'touch', action: 'down', x: 0.5, y: 0.7 });
  for (let s = 1; s <= 8; s++) { await new Promise((r) => setTimeout(r, 25)); src.input({ type: 'touch', action: 'move', x: 0.5, y: 0.7 - s * 0.05 }); }
  src.input({ type: 'touch', action: 'up', x: 0.5, y: 0.3 }); inputs++;
}
await new Promise((r) => setTimeout(r, 1500));
console.log({ platform, frames, keyframes, rtpPackets: rtp, rtpKB: Math.round(bytes / 1024), swipes: inputs });
if (page) console.log('page scrolled to', (await page.send('Runtime.evaluate', { expression: 'scrollY', returnByValue: true })).result.value);
await src.stop(); await browser?.shutdown(); sender.close(); recv.close(); process.exit(0);
