// Bundles the three parts of the app with esbuild: main process (Node, CJS), preload (sandboxed,
// CJS) and renderer (browser, Preact). `RIFT_UPDATE_URL` sets the auto-update feed for release builds.
import * as esbuild from 'esbuild';
import { copyFileSync, mkdirSync, readFileSync } from 'node:fs';

// Rift Desktop and the agent inside it always share one version number.
const version = (pkg) => JSON.parse(readFileSync(new URL(`../${pkg}/package.json`, import.meta.url), 'utf8')).version;
if (version('desktop') !== version('agent')) {
  console.error(`Version mismatch: desktop ${version('desktop')}, agent ${version('agent')}. Give both the same version.`);
  process.exit(1);
}

const watch = process.argv.includes('--watch');
mkdirSync('dist/renderer', { recursive: true });
for (const f of ['index.html', 'style.css']) copyFileSync(`src/renderer/${f}`, `dist/renderer/${f}`);
// The chat window reuses the VS Code / JetBrains chat UI (vscode/webview) with a Rift theme.
mkdirSync('dist/chat', { recursive: true });
for (const f of ['chat.html', 'theme.css']) copyFileSync(`src/chat/${f}`, `dist/chat/${f}`);
copyFileSync('../vscode/webview/style.css', 'dist/chat/style.css');
const common = { bundle: true, sourcemap: true, logLevel: 'info', minify: !watch };
const ctxs = await Promise.all([
  esbuild.context({
    ...common,
    entryPoints: ['src/main/main.ts'],
    outfile: 'dist/main.js',
    platform: 'node',
    format: 'cjs',
    target: 'node22',
    external: ['electron', 'electron-updater'],
    define: { __UPDATE_URL__: JSON.stringify(process.env.RIFT_UPDATE_URL ?? '') },
  }),
  esbuild.context({ ...common, entryPoints: ['src/preload/preload.ts'], outfile: 'dist/preload.js', platform: 'node', format: 'cjs', target: 'node22', external: ['electron'] }),
  esbuild.context({ ...common, entryPoints: ['src/preload/chat-preload.ts'], outfile: 'dist/chat-preload.js', platform: 'node', format: 'cjs', target: 'node22', external: ['electron'] }),
  esbuild.context({ ...common, entryPoints: ['../vscode/webview/main.ts'], outfile: 'dist/chat/webview.js', platform: 'browser', format: 'iife', target: 'chrome130' }),
  esbuild.context({
    ...common,
    entryPoints: ['src/renderer/app.tsx'],
    outfile: 'dist/renderer/app.js',
    platform: 'browser',
    format: 'iife',
    target: 'chrome130',
    jsx: 'automatic',
    jsxImportSource: 'preact',
  }),
]);
if (watch) await Promise.all(ctxs.map((c) => c.watch()));
else {
  await Promise.all(ctxs.map((c) => c.rebuild()));
  await Promise.all(ctxs.map((c) => c.dispose()));
}
