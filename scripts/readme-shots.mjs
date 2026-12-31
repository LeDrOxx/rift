// Frames phone screenshots with a caption for the README (macOS: Google Chrome + sips).
// node scripts/readme-shots.mjs <folder with the plain .jpg screens>  → docs/images/phone-*.jpg
import { execFile } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const SHOTS = {
  'chat-approve': ['Approve anywhere', 'Claude asks, you tap Yes'],
  'floating-chat': ['Floating chat', 'Follow Claude from any app'],
  device: ['Live devices', 'iOS simulators, Android emulators'],
  graph: ['Git graph', 'Branch, merge, rebase, push'],
  terminal: ['Real terminal', 'Your own shell and tools'],
  'action-run': ['One-tap actions', 'Run scripts and answer them'],
  home: ['Your computer', 'Stats, shortcuts and chats'],
  'chat-edits': ['Edits as diffs', 'See every line that changed'],
  diff: ['Full-file diffs', 'Word-level highlights'],
  branches: ['Switch branches', 'Check out or start a new one'],
  browser: ['Web preview', 'Your dev server at any size'],
  files: ['Your files', 'Browse and download'],
};
if (!process.argv[2]) throw new Error('usage: node scripts/readme-shots.mjs <screens folder>');
const src = resolve(process.argv[2]);
const out = fileURLToPath(new URL('../docs/images/', import.meta.url));
const tmp = mkdtempSync(join(tmpdir(), 'readme-shots-'));

const page = (img, title, sub) => `<!doctype html><meta charset="utf-8"><style>
*{box-sizing:border-box}body{margin:0;width:800px;height:1660px;overflow:hidden;position:relative;color:#fff;text-align:center;font-family:Helvetica,Arial,sans-serif;
background:radial-gradient(circle at 12% 0,#a99cf0 0,#a99cf000 48%),radial-gradient(circle at 100% 96%,#9a64b4 0,#9a64b400 34%),linear-gradient(180deg,#6668b2,#5c5aa4 45%,#54499a)}
h1{position:absolute;top:62px;width:100%;margin:0;font-size:58px;line-height:64px;letter-spacing:-1.5px;text-shadow:0 3px 14px #0004}
p{position:absolute;top:136px;width:100%;margin:0;font-size:34px;line-height:40px;text-shadow:0 2px 10px #0004}
.f{position:absolute;left:86px;top:232px;width:628px;height:1314px;padding:19px;border:3px solid #554f69;outline:2px solid #1b1725;border-radius:106px;background:#08080a;box-shadow:0 34px 70px #0009}
img{display:block;width:584px;height:1270px;object-fit:cover;object-position:top;border-radius:82px}
</style><h1>${title}</h1><p>${sub}</p><div class="f"><img src="${img}"></div>`;

async function shot([name, [title, sub]]) {
  const img = join(src, `${name}.jpg`);
  if (!existsSync(img)) throw new Error(`missing ${img}`);
  const html = join(tmp, `${name}.html`), png = join(tmp, `${name}.png`);
  writeFileSync(html, page(pathToFileURL(img).href, title, sub));
  await run(CHROME, ['--headless=new', `--user-data-dir=${join(tmp, `p-${name}`)}`, '--allow-file-access-from-files', '--hide-scrollbars',
    '--window-size=800,1660', '--force-device-scale-factor=1', '--virtual-time-budget=2000', `--screenshot=${png}`, pathToFileURL(html).href], { timeout: 40_000 });
  await run('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '84', png, '--out', join(out, `phone-${name}.jpg`)]);
}

try {
  const queue = Object.entries(SHOTS);
  await Promise.all(Array.from({ length: 4 }, async () => { while (queue.length) await shot(queue.shift()); }));
} finally {
  rmSync(tmp, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
