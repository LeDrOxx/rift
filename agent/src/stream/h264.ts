/**
 * Splits an Annex-B H.264 byte stream (arbitrary chunking) into access units (one frame each),
 * so each frame can be packetized with a single RTP timestamp.
 */
export class AnnexBSplitter {
  private buf: Buffer = Buffer.alloc(0);
  private au: Buffer[] = [];
  private auHasSlice = false;
  private auKey = false;

  constructor(private onFrame: (frame: Buffer, key: boolean) => void) {}

  push(chunk: Buffer): void {
    this.buf = this.buf.length ? Buffer.concat([this.buf, chunk]) : chunk;
    let start = findStart(this.buf, 0);
    if (start < 0) return;
    for (;;) {
      const next = findStart(this.buf, start + 3);
      if (next < 0) break;
      this.nal(this.buf.subarray(start, next));
      start = next;
    }
    this.buf = Buffer.from(this.buf.subarray(start));
  }

  /** Emits whatever is buffered (end of stream). */
  flush(): void {
    if (this.buf.length) this.nal(this.buf);
    this.buf = Buffer.alloc(0);
    this.emitAu();
  }

  private nal(nal: Buffer): void {
    const hdr = nal[2] === 1 ? 3 : 4;
    const type = nal[hdr] & 0x1f;
    const isSlice = type === 1 || type === 5;
    // first_mb_in_slice == 0 is ue(v) "1" → top bit of the first slice-header byte is set.
    const firstSliceOfPicture = isSlice && (nal[hdr + 1] & 0x80) !== 0;
    const startsNewAu = type === 9 || type === 7 || type === 8 || type === 6 || firstSliceOfPicture;
    if (startsNewAu && this.auHasSlice) this.emitAu();
    this.au.push(nal);
    if (isSlice) this.auHasSlice = true;
    if (type === 5) this.auKey = true;
  }

  private emitAu(): void {
    if (this.au.length && this.auHasSlice) this.onFrame(Buffer.concat(this.au), this.auKey);
    this.au = [];
    this.auHasSlice = false;
    this.auKey = false;
  }
}

/** Index of the next 00 00 01 / 00 00 00 01 start code at or after `from`, or -1. */
export function findStart(b: Buffer, from: number): number {
  for (let i = from; i + 2 < b.length; i++) {
    if (b[i] === 0 && b[i + 1] === 0) {
      if (b[i + 2] === 1) return i > 0 && b[i - 1] === 0 ? i - 1 : i;
      if (b[i + 2] === 0 && i + 3 < b.length && b[i + 3] === 1) return i;
    }
  }
  return -1;
}

export function nalTypes(frame: Buffer): number[] {
  const types: number[] = [];
  let i = findStart(frame, 0);
  while (i >= 0) {
    const hdr = frame[i + 2] === 1 ? 3 : 4;
    types.push(frame[i + hdr] & 0x1f);
    i = findStart(frame, i + hdr);
  }
  return types;
}
