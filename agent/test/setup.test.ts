import { describe, expect, it } from 'vitest';
import { classifyServeOutput } from '../src/setup.js';
import { judge, type PreviewCheckResult } from '../src/stream/selfTest.js';

describe('tailscale serve diagnosis', () => {
  it('asks to turn on HTTPS certificates', () => {
    const r = classifyServeOutput('HTTPS is not enabled for your tailnet.\nTo enable, visit:\n\n         https://login.tailscale.com/f/https?node=abc123\n');
    expect(r.code).toBe('https-off');
    expect(r.url).toBe('https://login.tailscale.com/f/https?node=abc123');
  });
  it('asks to approve Serve', () => {
    const r = classifyServeOutput('Serve is not enabled on your tailnet.\nTo enable, visit:\n\n         https://login.tailscale.com/f/serve?node=abc123\n');
    expect(r.code).toBe('serve-approve');
    expect(r.url).toContain('/f/serve');
  });
  it('explains operator permissions', () => {
    expect(classifyServeOutput('Access denied: serve config denied\nUse sudo tailscale serve or tailscale set --operator=$USER').code).toBe('serve-permission');
  });
  it('reports a CLI that cannot reach Tailscale', () => {
    expect(classifyServeOutput('failed to connect to local tailscaled; it doesn’t appear to be running').code).toBe('tailscale-cli');
  });
  it('reports a silent timeout', () => {
    expect(classifyServeOutput('\n').code).toBe('serve-timeout');
  });
  it('falls back to the last line', () => {
    const r = classifyServeOutput('something\nunexpected thing happened');
    expect(r.code).toBe('serve-failed');
    expect(r.message).toContain('unexpected thing happened');
  });
});

describe('preview self-test verdict', () => {
  const base: PreviewCheckResult = { ok: false, target: 'web', frames: 30, keyframes: 2, rtpPackets: 200, kb: 300, inputOk: true };
  it('passes when video goes through WebRTC', () => {
    expect(judge({ ...base }).ok).toBe(true);
  });
  it('fails without frames', () => {
    const r = judge({ ...base, frames: 0, keyframes: 0, rtpPackets: 0 });
    expect(r.ok).toBe(false);
    expect(r.code).toBe('no-frames');
  });
  it('fails when WebRTC carries nothing', () => {
    expect(judge({ ...base, rtpPackets: 0 }).code).toBe('no-rtp');
  });
  it('passes with a note when touches do not reach the page', () => {
    const r = judge({ ...base, inputOk: false });
    expect(r.ok).toBe(true);
    expect(r.code).toBe('no-input');
  });
  it('explains a missing ffmpeg', () => {
    const r = judge({ ...base, frames: 0 }, 'ffmpeg not found');
    expect(r.ok).toBe(false);
    expect(r.error).toMatch(/ffmpeg is not installed/);
  });
});
