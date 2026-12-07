import { networkInterfaces } from 'node:os';
import type { EventBus } from '../events.js';
import type { Device } from '../devices.js';
import { run, TOOLS } from '../proc.js';
import { RpcError } from '../rpcError.js';
import type { BrowserPage } from './browser.js';
import { BrowserSource } from './browserSource.js';
import { IdbSource } from './idbSource.js';
import { ScrcpySource } from './scrcpySource.js';
import type { InputEvent, Quality, StreamSource } from './source.js';
import { VideoPeer } from './webrtc.js';

/** The Mac's Tailscale IPv4, so WebRTC only binds there. Undefined if Tailscale isn't running. */
export async function tailscaleIp(): Promise<string | undefined> {
  if (process.env.RIFT_BIND_ANY === '1') return undefined;
  // Read it from the interfaces (Tailscale's CGNAT range 100.64.0.0/10). The macOS app's CLI
  // refuses to run in CLI mode from a LaunchAgent, so don't depend on it.
  for (const addrs of Object.values(networkInterfaces())) {
    for (const a of addrs ?? []) {
      const m = /^100\.(\d+)\.\d+\.\d+$/.exec(a.address);
      if (a.family === 'IPv4' && m && Number(m[1]) >= 64 && Number(m[1]) <= 127) return a.address;
    }
  }
  const r = await run(TOOLS.tailscale, ['ip', '-4']).catch(() => undefined);
  const ip = r?.stdout.trim().split('\n')[0];
  return ip && /^100\.\d+\.\d+\.\d+$/.test(ip) ? ip : undefined;
}

/**
 * One device stream at a time (16 GB Mac): the source (scrcpy / idb) feeds one WebRTC peer per
 * connected phone. Input from the phone's data channel goes back to the source.
 */
export class StreamManager {
  private source?: StreamSource;
  private device?: Device;
  /** Set while a Chrome page (web preview) is streamed instead of a device. */
  private page?: BrowserPage;
  private quality: Quality = 'balanced';
  private peers = new Map<string, VideoPeer>(); // connection id -> peer
  private lastKeyReq = 0;

  constructor(private bus: EventBus) {}

  current(): { kind?: 'device' | 'browser'; device?: Device; project?: string; quality: Quality; width: number; height: number; viewers: number } {
    const kind = this.page ? 'browser' : this.device ? 'device' : undefined;
    return { kind, device: this.device, project: this.page?.project, quality: this.quality, width: this.source?.width ?? 0, height: this.source?.height ?? 0, viewers: this.peers.size };
  }

  /** Every phone's video peer with its connection stats (desktop app's live preview check). */
  peerStats(): Array<{ connId: string; peerId: string } & ReturnType<VideoPeer['stats']>> {
    return [...this.peers.entries()].map(([connId, p]) => ({ connId, peerId: p.id, ...p.stats() }));
  }

  /** The Chrome page being streamed, if the web preview is on. */
  currentPage(): BrowserPage | undefined {
    return this.page;
  }

  /** `restart` replaces a running source even when nothing changed (the phone's "Refresh video"). */
  async start(device: Device, quality: Quality = this.quality, restart = false): Promise<void> {
    if (device.state !== 'booted') throw new RpcError('NOT_BOOTED', 'Boot the device first');
    if (!restart && this.source && this.device?.id === device.id && this.quality === quality) return;
    if (restart) console.error(`[stream] restarting video for ${device.name}`);
    const src: StreamSource = device.platform === 'ios' ? new IdbSource(device.id) : new ScrcpySource(device.serial ?? device.id);
    await this.attach(src, quality, { device });
  }

  /** Streams a project's Chrome page (web preview). `homeUrl` answers the Home button. */
  async startBrowser(page: BrowserPage, quality: Quality = this.quality, restart = false, homeUrl: () => string | undefined = () => undefined): Promise<void> {
    if (!restart && this.source && this.page === page && this.quality === quality) return;
    await this.attach(new BrowserSource(page, homeUrl), quality, { page });
  }

  private async attach(src: StreamSource, quality: Quality, target: { device?: Device; page?: BrowserPage }): Promise<void> {
    await this.stopSource();
    this.quality = quality;
    this.device = target.device;
    this.page = target.page;
    src.on('frame', (frame: Buffer) => {
      for (const p of this.peers.values()) p.sendFrame(frame);
    });
    src.on('size', (size) => {
      for (const p of this.peers.values()) p.sendControl({ type: 'size', ...size });
      this.publishState();
    });
    src.on('error', (e: Error) => {
      this.bus.publish('stream.state', { ...this.stateData(), error: e.message });
    });
    src.on('end', () => {
      if (this.source === src) void this.stopSource().then(() => this.publishState());
    });
    this.source = src;
    try {
      await src.start(quality);
    } catch (e) {
      await this.stopSource();
      throw new RpcError('STREAM_FAILED', (e as Error).message);
    }
    this.requestKeyframe(true);
    this.publishState();
  }

  /** Creates (or replaces) the peer for one phone connection; the offer goes out via `signal`. */
  async connectPeer(connId: string, signal: (msg: unknown) => void): Promise<string> {
    this.peers.get(connId)?.close();
    const bindAddress = await tailscaleIp();
    const peer = new VideoPeer({ bindAddress });
    this.peers.set(connId, peer);
    peer.on('signal', signal);
    peer.on('keyframe', () => this.requestKeyframe());
    let inputs = 0;
    peer.on('input', (ev: InputEvent) => {
      if (inputs++ === 0) console.error(`[stream] first input from phone: ${ev.type}${'action' in ev ? ' ' + ev.action : ''}`);
      this.source?.deliver(ev, connId);
    });
    peer.on('channelOpen', () => {
      if (this.source?.width) peer.sendControl({ type: 'size', width: this.source.width, height: this.source.height });
    });
    peer.on('state', (s: string) => {
      console.error(`[stream] peer ${peer.id.slice(0, 8)} ${s}`);
      if (s === 'connected' && this.source) peer.sendControl({ type: 'size', width: this.source.width, height: this.source.height });
      this.bus.publish('stream.state', { ...this.stateData(), peer: s });
    });
    peer.on('closed', () => {
      if (this.peers.get(connId) === peer) this.peers.delete(connId);
      this.source?.releaseAll('phone disconnected', connId);
      this.publishState();
    });
    console.error(`[stream] peer ${peer.id.slice(0, 8)} for connection ${connId.slice(0, 8)} (bind ${bindAddress ?? 'any'})`);
    return peer.id;
  }

  /** Messages for a peer that has since been replaced are ignored (not an error). */
  private peerFor(connId: string, peerId?: string): VideoPeer | undefined {
    const p = this.peers.get(connId);
    if (!p || (peerId && p.id !== peerId)) return undefined;
    return p;
  }

  answer(connId: string, sdp: string, peerId?: string): void {
    const p = this.peerFor(connId, peerId);
    if (!p) return;
    try {
      p.setAnswer(sdp);
    } catch (e) {
      throw new RpcError('WEBRTC', (e as Error).message);
    }
  }

  ice(connId: string, candidate: string, mid: string, peerId?: string): void {
    this.peerFor(connId, peerId)?.addIce(candidate, mid);
  }

  /** Input also accepted over the WebSocket (fallback when the data channel isn't open). */
  input(ev: InputEvent, connId?: string): void {
    this.source?.deliver(ev, connId);
  }

  disconnectPeer(connId: string): void {
    this.peers.get(connId)?.close();
    this.peers.delete(connId);
    // Also covers WebSocket-fallback input, which has no peer to close.
    this.source?.releaseAll('phone disconnected', connId);
  }

  private requestKeyframe(force = false): void {
    const now = Date.now();
    if (!force && now - this.lastKeyReq < 1000) return; // throttle PLI storms
    this.lastKeyReq = now;
    this.source?.requestKeyframe();
  }

  async stop(): Promise<void> {
    await this.stopSource();
    this.publishState();
  }

  private async stopSource(): Promise<void> {
    const s = this.source;
    this.source = undefined;
    this.device = undefined;
    this.page = undefined;
    if (s) {
      s.releaseAll('stream stopped');
      s.removeAllListeners();
      await s.stop().catch(() => undefined);
    }
  }

  private stateData() {
    const c = this.current();
    return { kind: c.kind, project: c.project, deviceId: c.device?.id, platform: c.device?.platform, name: c.device?.name, quality: c.quality, width: c.width, height: c.height, viewers: c.viewers };
  }

  private publishState(): void {
    this.bus.publish('stream.state', this.stateData());
  }

  async shutdown(): Promise<void> {
    for (const p of this.peers.values()) p.close();
    this.peers.clear();
    await this.stopSource();
  }
}
