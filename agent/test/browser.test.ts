import { afterAll, describe, expect, it } from 'vitest';
import { mkdtempSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Keep Rift's Chrome profile out of ~/.rift during tests.
process.env.RIFT_HOME = realpathSync(mkdtempSync(join(tmpdir(), 'rift-home-')));
const { ChromeBrowser, VIEWPORT_PRESETS } = await import('../src/stream/browser.js');

describe.skipIf(!ChromeBrowser.available())('Rift Chrome (real browser)', () => {
  const browser = new ChromeBrowser();
  afterAll(() => browser.shutdown());

  it('keeps one page per project and reuses it', async () => {
    const a = await browser.page('/projects/a');
    const b = await browser.page('/projects/b');
    expect(a.targetId).not.toBe(b.targetId);
    expect(await browser.page('/projects/a')).toBe(a);
    await a.setViewport(VIEWPORT_PRESETS.phone);
    // Like a real app: mobile emulation honours <meta name=viewport>.
    const { frameTree } = await a.send('Page.getFrameTree');
    await a.send('Page.setDocumentContent', { frameId: frameTree.frame.id, html: '<meta name="viewport" content="width=device-width,initial-scale=1"><p>hi</p>' });
    const r = await a.send('Runtime.evaluate', { expression: '[innerWidth, innerHeight, navigator.maxTouchPoints]', returnByValue: true });
    expect(r.result.value).toEqual([390, 844, 5]);
    await a.send('Runtime.evaluate', { expression: 'console.error("boom")' });
    await new Promise((r) => setTimeout(r, 100));
    expect(a.console().map((d) => d.text)).toContain('boom');
    const png = await a.screenshot();
    expect(png.subarray(1, 4).toString()).toBe('PNG');
  }, 60_000); // Longer than one Chrome command's 30 s limit, so a stuck command is named in the error.
});
