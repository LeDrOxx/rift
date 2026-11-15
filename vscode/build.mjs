import * as esbuild from 'esbuild';
import { copyFileSync, mkdirSync } from 'node:fs';
const watch = process.argv.includes('--watch');
mkdirSync('dist', { recursive: true });
copyFileSync('webview/style.css', 'dist/style.css');
const common = { bundle: true, sourcemap: true, logLevel: 'info', minify: !watch };
const ctxs = await Promise.all([
  esbuild.context({ ...common, entryPoints: ['src/extension.ts'], outfile: 'dist/extension.js', platform: 'node', format: 'cjs', target: 'node20', external: ['vscode', 'bufferutil', 'utf-8-validate'] }),
  esbuild.context({ ...common, entryPoints: ['webview/main.ts'], outfile: 'dist/webview.js', platform: 'browser', format: 'iife', target: 'es2022' }),
]);
if (watch) await Promise.all(ctxs.map((c) => c.watch()));
else {
  await Promise.all(ctxs.map((c) => c.rebuild()));
  await Promise.all(ctxs.map((c) => c.dispose()));
}
