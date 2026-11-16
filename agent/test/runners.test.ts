import { describe, expect, it } from 'vitest';
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openDb } from '../src/db.js';
import { EventBus } from '../src/events.js';
import type { Device } from '../src/devices.js';
import { AppRunners } from '../src/runners/index.js';
import { FlutterRunner } from '../src/runners/flutter.js';
import { ReactNativeRunner, parseLaunchedAppId } from '../src/runners/reactNative.js';
import { IosRunner, appFromBuildSettings, keepXcodeLine, parseSchemes } from '../src/runners/ios.js';
import { AndroidRunner, appModule, applicationIdFromMetadata, keepGradleLine } from '../src/runners/android.js';
import { gradleRoot, reactNativeFlavor, xcodeContainer } from '../src/runners/detect.js';
import { validAppId } from '../src/runners/deviceApp.js';

const tmp = () => realpathSync(mkdtempSync(join(tmpdir(), 'rift-run-')));

/** Creates files (`dir/` entries become folders) under a fresh temp project. */
function project(files: Record<string, string>): string {
  const root = tmp();
  for (const [rel, body] of Object.entries(files)) {
    const p = join(root, rel);
    if (rel.endsWith('/')) mkdirSync(p, { recursive: true });
    else {
      mkdirSync(join(p, '..'), { recursive: true });
      writeFileSync(p, body);
    }
  }
  return root;
}

const ios: Device = { id: 'SIM-UDID', platform: 'ios', name: 'iPhone', state: 'booted' };
const android: Device = { id: 'Pixel', platform: 'android', name: 'Pixel', state: 'booted', serial: 'emulator-5554' };

function runners() {
  const bus = new EventBus(openDb(':memory:'));
  return new AppRunners([new FlutterRunner(bus), new ReactNativeRunner(bus), new IosRunner(bus), new AndroidRunner(bus)]);
}

describe('project detection', () => {
  it('tells bare React Native from Expo', () => {
    expect(reactNativeFlavor(project({ 'package.json': '{"dependencies":{"react-native":"0.80.0"}}' }))).toBe('bare');
    expect(reactNativeFlavor(project({ 'package.json': '{"dependencies":{"expo":"~54.0.0","react-native":"0.81.0"}}' }))).toBe('expo');
    expect(reactNativeFlavor(project({ 'package.json': '{"dependencies":{"react":"19"}}' }))).toBeNull();
    expect(reactNativeFlavor(project({ 'package.json': 'not json' }))).toBeNull();
  });

  it('finds the Xcode workspace before the project, at the root or in ios/', () => {
    const p = project({ 'ios/App.xcodeproj/': '', 'ios/App.xcworkspace/': '' });
    expect(xcodeContainer(p)).toEqual({ path: join(p, 'ios/App.xcworkspace'), type: 'workspace' });
    const q = project({ 'Demo.xcodeproj/': '' });
    expect(xcodeContainer(q)).toEqual({ path: join(q, 'Demo.xcodeproj'), type: 'project' });
    expect(xcodeContainer(project({ 'README.md': '' }))).toBeNull();
  });

  it('finds the Gradle root at the root or in android/', () => {
    const p = project({ 'android/settings.gradle': '' });
    expect(gradleRoot(p)).toBe(join(p, 'android'));
    const q = project({ 'settings.gradle.kts': '' });
    expect(gradleRoot(q)).toBe(q);
  });
});

describe('runner selection', () => {
  it('prefers Flutter, then React Native, over the native folders they contain', () => {
    const r = runners();
    const flutter = project({ 'pubspec.yaml': '', 'ios/Runner.xcworkspace/': '', 'android/settings.gradle': '' });
    expect(r.candidates(flutter).map((x) => x.kind)).toEqual(['flutter']);
    const rn = project({ 'package.json': '{"dependencies":{"react-native":"0.80.0"}}', 'ios/App.xcworkspace/': '', 'android/settings.gradle': '' });
    expect(r.candidates(rn).map((x) => x.kind)).toEqual(['react-native']);
  });

  it('offers both native runners and matches the device platform', async () => {
    const r = runners();
    const both = project({ 'ios/App.xcodeproj/': '', 'android/settings.gradle': '' });
    expect(r.candidates(both).map((x) => x.kind)).toEqual(['ios', 'android']);
    const iosOnly = project({ 'App.xcodeproj/': '' });
    await expect(r.run(iosOnly, android)).rejects.toMatchObject({ code: 'WRONG_PLATFORM' });
    const androidOnly = project({ 'settings.gradle': '' });
    await expect(r.run(androidOnly, ios)).rejects.toMatchObject({ code: 'WRONG_PLATFORM' });
  });

  it('refuses projects it cannot run', async () => {
    const r = runners();
    const node = project({ 'package.json': '{"dependencies":{"express":"5"}}' });
    expect(r.candidates(node)).toEqual([]);
    await expect(r.run(node, ios)).rejects.toMatchObject({ code: 'NOT_RUNNABLE' });
    expect(await r.configs(node)).toEqual({ configs: [] });
    expect(() => r.reload(node)).toThrow(/not running/);
  });
});

describe('native iOS parsing', () => {
  it('reads schemes from xcodebuild -list -json', () => {
    expect(parseSchemes('{"workspace":{"name":"App","schemes":["App","AppTests"]}}')).toEqual(['App', 'AppTests']);
    expect(parseSchemes('{"project":{"name":"Demo","schemes":["Demo"],"targets":["Demo"]}}')).toEqual(['Demo']);
    expect(parseSchemes('garbage')).toEqual([]);
  });

  it('picks the app target from -showBuildSettings -json', () => {
    const json = JSON.stringify([
      { target: 'Pods', buildSettings: { WRAPPER_EXTENSION: 'framework', TARGET_BUILD_DIR: '/b', FULL_PRODUCT_NAME: 'Pods.framework', PRODUCT_BUNDLE_IDENTIFIER: 'org.pods' } },
      { target: 'App', buildSettings: { WRAPPER_EXTENSION: 'app', TARGET_BUILD_DIR: '/b/Debug-iphonesimulator', FULL_PRODUCT_NAME: 'App.app', PRODUCT_BUNDLE_IDENTIFIER: 'com.example.app' } },
    ]);
    expect(appFromBuildSettings(json)).toEqual({ appPath: '/b/Debug-iphonesimulator/App.app', bundleId: 'com.example.app' });
    expect(appFromBuildSettings('[]')).toBeNull();
  });

  it('keeps only useful xcodebuild lines', () => {
    expect(keepXcodeLine('/x/View.swift:3:5: error: cannot find foo')).toBe(true);
    expect(keepXcodeLine('** BUILD SUCCEEDED **')).toBe(true);
    expect(keepXcodeLine('CompileSwift normal arm64 /x/View.swift')).toBe(false);
  });
});

describe('native Android parsing', () => {
  it('finds the app module in settings.gradle(.kts)', () => {
    expect(appModule("rootProject.name = 'x'\ninclude ':app'")).toEqual({ path: ':app', dir: 'app' });
    expect(appModule('include(":core", ":app")')).toEqual({ path: ':app', dir: 'app' });
    expect(appModule('include ":mobile:phone"')).toEqual({ path: ':mobile:phone', dir: 'mobile/phone' });
    expect(appModule('')).toEqual({ path: ':app', dir: 'app' });
  });

  it('reads the application id from output-metadata.json', () => {
    expect(applicationIdFromMetadata('{"version":3,"applicationId":"com.example.app","variantName":"debug"}')).toBe('com.example.app');
    expect(applicationIdFromMetadata('{}')).toBeUndefined();
  });

  it('keeps only useful Gradle lines', () => {
    expect(keepGradleLine('BUILD SUCCESSFUL in 12s')).toBe(true);
    expect(keepGradleLine("e: file:///x/Main.kt:3:5 Unresolved reference 'foo'.")).toBe(true);
    expect(keepGradleLine('> Task :app:compileDebugKotlin')).toBe(false);
  });
});

describe('React Native output', () => {
  it('picks up the launched app id', () => {
    expect(parseLaunchedAppId('info Launching "org.reactjs.native.example.App"')).toBe('org.reactjs.native.example.App');
    expect(parseLaunchedAppId('Starting: Intent { cmp=com.app/.MainActivity }')).toBe('com.app');
    expect(parseLaunchedAppId('info Building (using "xcodebuild ...")')).toBeUndefined();
  });

  it('only accepts reverse-DNS app ids', () => {
    expect(validAppId('com.example.app')).toBe(true);
    expect(validAppId('-rf')).toBe(false);
    expect(validAppId('app')).toBe(false);
  });
});
