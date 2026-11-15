import { EventEmitter } from 'node:events';

export type Quality = 'low' | 'balanced' | 'sharp';

/** Input from the phone. Coordinates are normalised 0–1 in the video frame. */
export type InputEvent =
  | { type: 'touch'; action: 'down' | 'move' | 'up' | 'cancel'; x: number; y: number; pointer?: number }
  | { type: 'text'; text: string }
  | { type: 'key'; key: 'enter' | 'backspace' | 'tab' | 'escape' | 'up' | 'down' | 'left' | 'right' | 'delete' | 'space' }
  | { type: 'button'; button: 'home' | 'back' | 'lock' | 'volumeUp' | 'volumeDown' | 'rotate' | 'appSwitch' };

/**
 * A device video source. Emits:
 *  - 'frame' (frame: Buffer /* Annex-B access unit *\/, key: boolean)
 *  - 'size'  ({ width, height })
 *  - 'error' (Error), 'end'
 */
export abstract class StreamSource extends EventEmitter {
  width = 0;
  height = 0;
  abstract start(quality: Quality): Promise<void>;
  abstract requestKeyframe(): void;
  abstract input(ev: InputEvent): void;
  abstract stop(): Promise<void>;

  protected setSize(width: number, height: number): void {
    if (width === this.width && height === this.height) return;
    this.width = width;
    this.height = height;
    this.emit('size', { width, height });
  }
}

export const clamp01 = (v: number) => (Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : 0);
