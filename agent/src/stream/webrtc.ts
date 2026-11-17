import { PeerConnection, Video, RtpPacketizationConfig, H264RtpPacketizer, RtcpSrReporter, RtcpNackResponder } from 'node-datachannel';
import { EventEmitter } from 'node:events';
import { randomUUID } from 'node:crypto';

const PT = 96;
const CLOCK = 90_000;

/**
 * One WebRTC peer that sends pre-encoded H.264 (no re-encode) plus an "input" data channel.
 * No STUN/TURN: ICE only uses host candidates, and when `bindAddress` is the Mac's Tailscale IP the
 * media never leaves the tailnet.
 *
 * Emits: 'signal' ({ type:'offer', sdp } | { type:'ice', candidate, mid }), 'input' (object),
 *        'keyframe' (phone asked for one via RTCP PLI/FIR), 'state' (string), 'closed'.
 */
export class VideoPeer extends EventEmitter {
  /** Tags every signal so the phone (and we) can ignore messages meant for an older peer. */
  readonly id = randomUUID();
  private pc: any;
  private remoteSet = false;
  private pendingIce: Array<[string, string]> = [];
  private track: any;
  private rtpCfg: any;
  private dc: any;
  private t0 = 0;
  private baseTs = Math.floor(Math.random() * 0xffffffff);
  private open = false;
  private closed = false;
  /** Frames handed to the track since it opened (for the desktop app's preview check). */
  framesSent = 0;
  state = 'new';

  constructor(opts: { bindAddress?: string }) {
    super();
    this.pc = new PeerConnection('rift', {
      iceServers: [],
      bindAddress: opts.bindAddress,
      maxMessageSize: 256 * 1024,
    });
    this.pc.onLocalDescription((sdp: string, type: string) => this.emit('signal', { peerId: this.id, type, sdp }));
    this.pc.onLocalCandidate((candidate: string, mid: string) => this.emit('signal', { peerId: this.id, type: 'ice', candidate, mid }));
    this.pc.onStateChange((s: string) => {
      this.state = s;
      this.emit('state', s);
      if (s === 'failed' || s === 'closed') this.close();
    });

    const ssrc = (Math.random() * 0x7fffffff) | 0;
    const video = new Video('video', 'SendOnly');
    video.addH264Codec(PT, 'profile-level-id=42e01f;packetization-mode=1;level-asymmetry-allowed=1');
    video.addSSRC(ssrc, 'rift', 'rift-stream', 'rift-video');
    this.track = this.pc.addTrack(video);
    this.rtpCfg = new RtpPacketizationConfig(ssrc, 'rift', PT, CLOCK);
    const packetizer = new H264RtpPacketizer('StartSequence', this.rtpCfg);
    packetizer.addToChain(new RtcpSrReporter(this.rtpCfg));
    packetizer.addToChain(new RtcpNackResponder());
    this.track.setMediaHandler(packetizer);
    this.track.onOpen(() => {
      this.open = true;
      this.t0 = Date.now();
      this.emit('keyframe');
    });
    this.track.onClosed(() => this.close());
    // Incoming RTCP reaches us here; watch for keyframe requests (PSFB PLI=1 / FIR=4).
    this.track.onMessage((buf: Buffer) => {
      if (isKeyframeRequest(buf)) this.emit('keyframe');
    });

    this.dc = this.pc.createDataChannel('input', { ordered: true });
    // The size message must wait until the channel is open, or it is silently dropped.
    this.dc.onOpen(() => this.emit('channelOpen'));
    this.dc.onMessage((msg: string | Buffer) => {
      try {
        this.emit('input', JSON.parse(String(msg)));
      } catch {
        /* ignore malformed input */
      }
    });
    this.pc.setLocalDescription('offer');
  }

  setAnswer(sdp: string): void {
    if (this.remoteSet) return; // duplicate answer: ignore
    this.pc.setRemoteDescription(sdp, 'answer');
    this.remoteSet = true;
    for (const [c, m] of this.pendingIce.splice(0)) this.addIce(c, m);
  }

  /** Candidates can arrive before the answer; queue them until it is set. */
  addIce(candidate: string, mid: string): void {
    if (!candidate) return;
    if (!this.remoteSet) {
      this.pendingIce.push([candidate, mid]);
      return;
    }
    try {
      this.pc.addRemoteCandidate(candidate, mid || 'video');
    } catch {
      /* unusable candidate (e.g. other address family): ignore */
    }
  }

  sendFrame(frame: Buffer): void {
    if (!this.open || this.closed) return;
    this.rtpCfg.timestamp = (this.baseTs + Math.round((Date.now() - this.t0) * (CLOCK / 1000))) >>> 0;
    try {
      this.track.sendMessageBinary(frame);
      this.framesSent++;
    } catch {
      /* track closing */
    }
  }

  /** Small JSON messages to the phone (e.g. video size) over the data channel. */
  sendControl(msg: unknown): void {
    try {
      if (this.dc?.isOpen()) this.dc.sendMessage(JSON.stringify(msg));
    } catch {
      /* closing */
    }
  }

  /** Connection stats: state, frames and bytes sent, and the ICE pair in use (local = our address). */
  stats(): { state: string; framesSent: number; bytesSent: number; rttMs?: number; local?: string; remote?: string } {
    let pair: any = null;
    let bytesSent = 0;
    let rtt: number | undefined;
    try {
      pair = this.pc.getSelectedCandidatePair();
      bytesSent = this.pc.bytesSent();
      rtt = this.pc.rtt();
    } catch {
      /* closed */
    }
    const addr = (c: any) => (c ? `${c.address}:${c.port}` : undefined);
    return { state: this.state, framesSent: this.framesSent, bytesSent, rttMs: rtt != null && rtt >= 0 ? rtt : undefined, local: addr(pair?.local), remote: addr(pair?.remote) };
  }

  isOpen(): boolean {
    return this.open && !this.closed;
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    try {
      this.dc?.close();
      this.track?.close();
      this.pc?.close();
    } catch {
      /* already closed */
    }
    this.emit('closed');
  }
}

/** True if a (compound) RTCP packet contains a PLI or FIR. */
export function isKeyframeRequest(buf: Buffer): boolean {
  let o = 0;
  while (o + 4 <= buf.length) {
    const v = buf[o] >> 6;
    const fmt = buf[o] & 0x1f;
    const pt = buf[o + 1];
    const len = (buf.readUInt16BE(o + 2) + 1) * 4;
    if (v !== 2 || len < 4) return false;
    if (pt === 206 && (fmt === 1 || fmt === 4)) return true;
    o += len;
  }
  return false;
}
