import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { IS_WIN, run, TOOLS, toolEnv } from '../proc.js';
import { RpcError } from '../rpcError.js';
import { gradleRoot } from './detect.js';
import { deviceTarget, launchApp, validAppId } from './deviceApp.js';
import { NativeRunner, type NativeEntry } from './native.js';
import type { RunConfig } from './types.js';

/**
 * The application module from settings.gradle(.kts): `:app` when included, else the first included
 * module. Returns the Gradle path (`:app`) and its folder (`app`).
 */
export function appModule(settings: string): { path: string; dir: string } {
  const mods = [...settings.matchAll(/include\s*\(?\s*((?:["'][^"']+["']\s*,?\s*)+)\)?/g)].flatMap((m) =>
    [...m[1].matchAll(/["']([^"']+)["']/g)].map((x) => (x[1].startsWith(':') ? x[1] : `:${x[1]}`)),
  );
  const path = mods.includes(':app') ? ':app' : (mods[0] ?? ':app');
  return { path, dir: path.slice(1).replaceAll(':', '/') };
}

/** applicationId from AGP's output-metadata.json next to the built APK. */
export function applicationIdFromMetadata(json: string): string | undefined {
  try {
    const id = JSON.parse(json)?.applicationId;
    return typeof id === 'string' ? id : undefined;
  } catch {
    return undefined;
  }
}

/** Gradle's output is long: keep failures, the result line and install progress. */
export const keepGradleLine = (l: string) => /\berror\b|^e: |FAILURE|What went wrong|BUILD (SUCCESSFUL|FAILED)|Installing APK|Installed on/i.test(l);

/** Native Android: `gradlew :app:installDebug` on the chosen emulator, launch, then `logcat --pid`. */
export class AndroidRunner extends NativeRunner {
  readonly kind = 'android' as const;

  detect(project: string): boolean {
    return gradleRoot(project) !== null;
  }

  configs(): { configs: RunConfig[]; selected?: string } {
    return { configs: [] };
  }

  /** No configurations yet (always the debug variant); a stale one from another platform is ignored. */
  protected async pickConfig(): Promise<string | undefined> {
    return undefined;
  }

  protected async buildAndInstall(entry: NativeEntry, _config: string | undefined, gen: number): Promise<string> {
    const { project } = entry.info;
    const root = gradleRoot(project);
    if (!root) throw new RpcError('NOT_RUNNABLE', 'No settings.gradle found');
    const gradlew = join(root, IS_WIN ? 'gradlew.bat' : 'gradlew');
    if (!existsSync(gradlew)) throw new RpcError('NOT_RUNNABLE', 'This project has no Gradle wrapper (gradlew)');
    const settingsFile = ['settings.gradle.kts', 'settings.gradle'].map((f) => join(root, f)).find(existsSync)!;
    const mod = appModule(readFileSync(settingsFile, 'utf8'));
    this.log(project, `Building and installing ${mod.path}…`);
    await this.step(entry, gen, gradlew, [`${mod.path}:installDebug`, '--console=plain'], {
      cwd: root,
      env: { ANDROID_SERIAL: deviceTarget(entry.device) },
      keep: keepGradleLine,
      what: 'Gradle build',
    });
    const id = this.applicationId(join(root, mod.dir, 'build/outputs/apk'));
    if (!id || !validAppId(id)) throw new Error('Could not find the application id of the built APK');
    return id;
  }

  /** Looks in apk/debug (or apk/<flavor>/debug) for output-metadata.json. */
  private applicationId(apkDir: string): string | undefined {
    const candidates = [join(apkDir, 'debug')];
    try {
      for (const f of readdirSync(apkDir)) candidates.push(join(apkDir, f, 'debug'));
    } catch {
      /* no outputs */
    }
    for (const dir of candidates) {
      try {
        const id = applicationIdFromMetadata(readFileSync(join(dir, 'output-metadata.json'), 'utf8'));
        if (id) return id;
      } catch {
        /* next */
      }
    }
    return undefined;
  }

  protected async launch(entry: NativeEntry): Promise<ChildProcess | undefined> {
    const { project } = entry.info;
    const serial = deviceTarget(entry.device);
    const appId = entry.info.appId!;
    await run(TOOLS.adb, ['-s', serial, 'shell', 'am', 'force-stop', appId]);
    await launchApp(entry.device, appId);
    let pid = '';
    for (let i = 0; i < 20 && !pid; i++) {
      pid = (await run(TOOLS.adb, ['-s', serial, 'shell', 'pidof', appId])).stdout.trim().split(/\s+/)[0] ?? '';
      if (!pid) await new Promise((r) => setTimeout(r, 250));
    }
    if (!/^\d+$/.test(pid)) {
      this.log(project, 'The app started but its process was not found; logs are unavailable', true);
      return undefined;
    }
    const child = spawn(TOOLS.adb, ['-s', serial, 'logcat', '--pid', pid, '-v', 'brief', '-T', '1'], { env: toolEnv(), stdio: ['ignore', 'pipe', 'pipe'] });
    this.pipe(project, child, (line) => this.log(project, line, /^[EF]\//.test(line)));
    return child;
  }
}
