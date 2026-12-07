import { afterEach, describe, expect, it, vi } from 'vitest';
import { HOLD_TIMEOUT_MS, StreamSource, type InputEvent } from '../src/stream/source.js';

class FakeSource extends StreamSource {
  sent: InputEvent[] = [];
  async start(): Promise<void> {}
  requestKeyframe(): void {}
  input(ev: InputEvent): void {
    this.sent.push(ev);
  }
  async stop(): Promise<void> {}
}

const touch = (action: 'down' | 'move' | 'up' | 'cancel', pointer = 0, x = 0.5, y = 0.5): InputEvent => ({ type: 'touch', action, x, y, pointer });

describe('held touch release', () => {
  afterEach(() => vi.useRealTimers());

  it('tracks down/up pairs and releases nothing when the gesture ends', () => {
    const s = new FakeSource();
    s.deliver(touch('down'), 'a');
    s.deliver(touch('move'), 'a');
    s.deliver(touch('up'), 'a');
    expect(s.heldPointers()).toEqual([]);
    expect(s.releaseAll('test')).toBe(0);
    expect(s.sent.map((e) => (e as any).action)).toEqual(['down', 'move', 'up']);
  });

  it('cancels every held pointer at its last position', () => {
    const s = new FakeSource();
    s.deliver(touch('down', 0, 0.1, 0.1), 'a');
    s.deliver(touch('down', 1, 0.2, 0.2), 'a');
    s.deliver(touch('move', 1, 0.3, 0.4), 'a');
    expect(s.releaseAll('disconnect')).toBe(2);
    expect(s.sent.slice(-2)).toEqual([touch('cancel', 0, 0.1, 0.1), touch('cancel', 1, 0.3, 0.4)]);
    expect(s.heldPointers()).toEqual([]);
  });

  it('only releases the disconnected connection’s touches', () => {
    const s = new FakeSource();
    s.deliver(touch('down', 0), 'a');
    s.deliver(touch('down', 1), 'b');
    expect(s.releaseAll('disconnect', 'a')).toBe(1);
    expect(s.heldPointers()).toEqual([1]);
  });

  it('a move without a down is not tracked', () => {
    const s = new FakeSource();
    s.deliver(touch('move'), 'a');
    expect(s.heldPointers()).toEqual([]);
  });

  it('lifts a touch idle past the timeout but keeps an active drag', () => {
    vi.useFakeTimers();
    const s = new FakeSource();
    s.deliver(touch('down', 0), 'a');
    s.deliver(touch('down', 1), 'a');
    for (let t = 0; t < HOLD_TIMEOUT_MS + 1500; t += 500) {
      vi.advanceTimersByTime(500);
      s.deliver(touch('move', 1), 'a'); // pointer 1 keeps moving
    }
    expect(s.heldPointers()).toEqual([1]);
    expect(s.sent.some((e) => (e as any).action === 'cancel' && (e as any).pointer === 0)).toBe(true);
    s.deliver(touch('up', 1), 'a');
    expect(s.heldPointers()).toEqual([]);
  });
});
