import { spawn, type ChildProcess } from 'node:child_process';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { RIFT_DIR } from '../config.js';
import { run, TOOLS, toolEnv } from '../proc.js';
import { RpcError } from '../rpcError.js';
import { xcodeContainer, type XcodeContainer } from './detect.js';
import { validAppId } from './deviceApp.js';
import { NativeRunner, type NativeEntry } from './native.js';
import type { RunConfig } from './types.js';

/** Schemes from `xcodebuild -list -json` (workspace or project form). */
export function parseSchemes(json: string): string[] {
  try {
    const j = JSON.parse(json);
    const s = j?.workspace?.schemes ?? j?.project?.schemes;
    return Array.isArray(s) ? s.filter((x: unknown): x is string => typeof x === 'string') : [];
  } catch {
    return [];
  }
}

/** The built .app and its bundle id from `xcodebuild -showBuildSettings -json`. */
export function appFromBuildSettings(json: string): { appPath: string; bundleId: string } | null {
  let list: any[];
  try {
    list = JSON.parse(json);
  } catch {
    return null;
  }
  for (const t of Array.isArray(list) ? list : []) {
    const s = t?.buildSettings ?? {};
    if (s.WRAPPER_EXTENSION !== 'app' || !s.TARGET_BUILD_DIR || !s.FULL_PRODUCT_NAME || !s.PRODUCT_BUNDLE_IDENTIFIER) continue;
    return { appPath: join(s.TARGET_BUILD_DIR, s.FULL_PRODUCT_NAME), bundleId: s.PRODUCT_BUNDLE_IDENTIFIER };
  }
  return null;
}

/** xcodebuild is extremely chatty: keep errors, warnings and the BUILD SUCCEEDED/FAILED banners. */
export const keepXcodeLine = (l: string) => /\b(error|warning):|\*\* [A-Z ]+ \*\*|^The following build commands failed|^Testing failed/.test(l);

/** Native iOS: xcodebuild for the simulator, `simctl install`, then `simctl launch --console-pty`. */
export class IosRunner extends NativeRunner {
  readonly kind = 'ios' as const;
  private schemes = new Map<string, { at: number; list: string[] }>();

  detect(project: string): boolean {
    return xcodeContainer(project) !== null;
  }

  private container(project: string): XcodeContainer {
    const c = xcodeContainer(project);
    if (!c) throw new RpcError('NOT_RUNNABLE', 'No Xcode workspace or project found');
    return c;
  }

  private containerArgs(c: XcodeContainer): string[] {
    return [c.type === 'workspace' ? '-workspace' : '-project', c.path];
  }

  async configs(project: string): Promise<{ configs: RunConfig[]; selected?: string }> {
    let cached = this.schemes.get(project);
    if (!cached || Date.now() - cached.at > 60_000) {
      const r = await run(TOOLS.xcodebuild, ['-list', '-json', ...this.containerArgs(this.container(project))], { cwd: project, timeout: 60_000 });
      cached = { at: Date.now(), list: parseSchemes(r.stdout) };
      this.schemes.set(project, cached);
    }
    const configs = cached.list.map((name) => ({ name, detail: 'Xcode scheme' }));
    const want = this.picked.get(project);
    return { configs, selected: configs.find((c) => c.name === want)?.name ?? configs[0]?.name };
  }

  protected async buildAndInstall(entry: NativeEntry, scheme: string | undefined, gen: number): Promise<string> {
    const { project } = entry.info;
    if (!scheme) throw new RpcError('NO_CONFIG', 'No Xcode scheme found');
    const c = this.container(project);
    const derived = join(RIFT_DIR, 'build', createHash('sha1').update(project).digest('hex').slice(0, 12));
    const args = [...this.containerArgs(c), '-scheme', scheme, '-configuration', 'Debug', '-destination', `id=${entry.device.id}`, '-derivedDataPath', derived];
    this.log(project, `Building ${scheme}…`);
    await this.step(entry, gen, TOOLS.xcodebuild, [...args, 'build'], { keep: keepXcodeLine, what: 'Xcode build' });
    const settings = await run(TOOLS.xcodebuild, [...args, '-showBuildSettings', '-json'], { cwd: project, timeout: 120_000 });
    const app = appFromBuildSettings(settings.stdout);
    if (!app || !validAppId(app.bundleId)) throw new Error('Could not find the built app in the build settings');
    this.log(project, `Installing ${app.bundleId}…`);
    await this.step(entry, gen, TOOLS.xcrun, ['simctl', 'install', entry.device.id, app.appPath], { what: 'Install' });
    return app.bundleId;
  }

  protected async launch(entry: NativeEntry): Promise<ChildProcess> {
    const { project } = entry.info;
    // --console-pty keeps simctl attached and forwards the app's stdout/stderr until it exits.
    const child = spawn(TOOLS.xcrun, ['simctl', 'launch', '--console-pty', '--terminate-running-process', entry.device.id, entry.info.appId!], {
      env: toolEnv(),
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    this.pipe(project, child, (line) => this.log(project, line), true);
    return child;
  }
}
