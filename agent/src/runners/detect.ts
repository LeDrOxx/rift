import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

/** `react-native` (bare) or `expo`, from package.json dependencies; null if neither. */
export function reactNativeFlavor(dir: string): 'bare' | 'expo' | null {
  let pkg: any;
  try {
    pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
  } catch {
    return null;
  }
  const deps = { ...pkg?.devDependencies, ...pkg?.dependencies };
  if (deps.expo) return 'expo';
  if (deps['react-native']) return 'bare';
  return null;
}

export interface XcodeContainer {
  /** Absolute path to the .xcworkspace or .xcodeproj. */
  path: string;
  type: 'workspace' | 'project';
}

/** The Xcode workspace (preferred, e.g. CocoaPods) or project at the root or in ios/. */
export function xcodeContainer(dir: string): XcodeContainer | null {
  for (const base of [dir, join(dir, 'ios')]) {
    let names: string[];
    try {
      names = readdirSync(base).sort();
    } catch {
      continue;
    }
    const ws = names.find((n) => n.endsWith('.xcworkspace'));
    if (ws) return { path: join(base, ws), type: 'workspace' };
    const proj = names.find((n) => n.endsWith('.xcodeproj'));
    if (proj) return { path: join(base, proj), type: 'project' };
  }
  return null;
}

/** The Gradle root (where settings.gradle lives) at the project root or in android/. */
export function gradleRoot(dir: string): string | null {
  for (const base of [dir, join(dir, 'android')]) {
    if (existsSync(join(base, 'settings.gradle')) || existsSync(join(base, 'settings.gradle.kts'))) return base;
  }
  return null;
}
