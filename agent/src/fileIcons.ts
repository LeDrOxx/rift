import { readdir, readFile, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import { findIconTheme, IconTheme, Languages, stripJsonComments, type ExtensionInfo, type FileIcon } from './iconTheme.js';

/**
 * File icons for the phone chat: the same icon theme the user's VS Code shows (workbench.iconTheme,
 * Seti by default), read from VS Code's settings and extension folders on this computer. Without a
 * VS Code install every icon is null and the app keeps its own badges.
 */

/** A theme font for the app: TrueType/OpenType bytes (WOFF is unpacked here; Flutter can't load it). */
export interface AppIconFont { id: string; data: string; size?: string }

interface VsCodeInstall { settings: string; userExtensions: string; builtinExtensions: string[] }

/** Where VS Code (stable, then Insiders) keeps its settings and extensions on each platform. */
function installs(): VsCodeInstall[] {
  const home = homedir();
  const out: VsCodeInstall[] = [];
  for (const [product, dot, app] of [['Code', '.vscode', 'Visual Studio Code'], ['Code - Insiders', '.vscode-insiders', 'Visual Studio Code - Insiders']] as const) {
    const userExtensions = join(home, dot, 'extensions');
    if (process.platform === 'darwin') {
      out.push({
        settings: join(home, 'Library', 'Application Support', product, 'User', 'settings.json'),
        userExtensions,
        builtinExtensions: [`/Applications/${app}.app/Contents/Resources/app/extensions`, join(home, 'Applications', `${app}.app`, 'Contents', 'Resources', 'app', 'extensions')],
      });
    } else if (process.platform === 'win32') {
      const local = process.env.LOCALAPPDATA ?? join(home, 'AppData', 'Local');
      const roaming = process.env.APPDATA ?? join(home, 'AppData', 'Roaming');
      const dir = product === 'Code' ? 'Microsoft VS Code' : 'Microsoft VS Code Insiders';
      out.push({
        settings: join(roaming, product, 'User', 'settings.json'),
        userExtensions,
        builtinExtensions: [join(local, 'Programs', dir), process.env.ProgramFiles ? join(process.env.ProgramFiles, dir) : ''].filter(Boolean),
      });
    } else {
      out.push({
        settings: join(home, '.config', product, 'User', 'settings.json'),
        userExtensions,
        builtinExtensions: ['/usr/share/code/resources/app/extensions', '/usr/lib/code/extensions', '/snap/code/current/usr/share/code/resources/app/extensions'],
      });
    }
  }
  return out;
}

const exists = (p: string) => stat(p).then(() => true, () => false);

/** Extensions in one folder (each subfolder with a package.json). */
async function scan(dir: string): Promise<ExtensionInfo[]> {
  const names = await readdir(dir).catch(() => [] as string[]);
  const out: ExtensionInfo[] = [];
  for (const n of names) {
    if (n.startsWith('.')) continue;
    const extensionPath = join(dir, n);
    const raw = await readFile(join(extensionPath, 'package.json'), 'utf8').catch(() => undefined);
    if (!raw) continue;
    try {
      out.push({ extensionPath, packageJSON: JSON.parse(raw) });
    } catch {
      /* not an extension */
    }
  }
  return out;
}

/** Windows installs keep built-ins under resources/app/extensions, sometimes inside a versioned folder. */
async function builtinDir(candidates: string[]): Promise<string | undefined> {
  for (const c of candidates) {
    if (process.platform !== 'win32') {
      if (await exists(c)) return c;
      continue;
    }
    const direct = join(c, 'resources', 'app', 'extensions');
    if (await exists(direct)) return direct;
    for (const sub of await readdir(c).catch(() => [] as string[])) {
      const nested = join(c, sub, 'resources', 'app', 'extensions');
      if (await exists(nested)) return nested;
    }
  }
  return undefined;
}

interface Loaded { theme?: IconTheme; langs: Languages; fonts: AppIconFont[] }

export class FileIconService {
  private loaded?: Promise<Loaded>;
  private loadedAt = 0;
  private stamp = '';

  /** Icons for the requested names (a trailing "/" marks a folder) plus the fonts they use that the app doesn't have yet. */
  async get(names: unknown, haveFonts?: unknown): Promise<{ icons: Record<string, FileIcon>; fonts: AppIconFont[] }> {
    const list = Array.isArray(names) ? names.filter((n): n is string => typeof n === 'string' && !!n && n.length < 512).slice(0, 200) : [];
    const { theme, langs, fonts } = await this.current();
    const icons: Record<string, FileIcon> = {};
    for (const n of list) {
      const dir = n.endsWith('/');
      const base = n.replace(/\/+$/, '').split(/[\\/]/).pop() ?? '';
      icons[n] = theme && base ? await theme.icon(base, dir, langs) : null;
    }
    const used = new Set(Object.values(icons).flatMap((i) => (i?.kind === 'font' ? [i.font] : [])));
    const have = new Set(Array.isArray(haveFonts) ? haveFonts : []);
    return { icons, fonts: fonts.filter((f) => used.has(f.id) && !have.has(f.id)) };
  }

  /** Reloads when the settings file or the extensions folder changed (checked at most every 10 s). */
  private async current(): Promise<Loaded> {
    if (this.loaded && Date.now() - this.loadedAt < 10_000) return this.loaded;
    this.loadedAt = Date.now();
    const stamps = await Promise.all(installs().flatMap((i) => [i.settings, i.userExtensions]).map((p) => stat(p).then((s) => `${p}:${s.mtimeMs}`, () => '')));
    const stamp = stamps.join('|');
    if (!this.loaded || stamp !== this.stamp) {
      this.stamp = stamp;
      this.loaded = this.load().catch(() => ({ langs: new Languages([]), fonts: [] }));
    }
    return this.loaded;
  }

  private async load(): Promise<Loaded> {
    for (const inst of installs()) {
      const builtin = await builtinDir(inst.builtinExtensions);
      if (!builtin && !(await exists(inst.settings))) continue;
      let id: string | null = 'vs-seti'; // VS Code's default
      const raw = await readFile(inst.settings, 'utf8').catch(() => undefined);
      if (raw) {
        try {
          const s = JSON.parse(stripJsonComments(raw)) as Record<string, unknown>;
          if ('workbench.iconTheme' in s) id = typeof s['workbench.iconTheme'] === 'string' ? (s['workbench.iconTheme'] as string) : null;
        } catch {
          /* unreadable settings: keep the default */
        }
      }
      const exts = [...(await scan(inst.userExtensions)), ...(builtin ? await scan(builtin) : [])];
      const langs = new Languages(exts);
      const path = id ? findIconTheme(exts, id) : undefined;
      if (!path) return { langs, fonts: [] };
      // The phone app is dark, so always the dark variant.
      const theme = await IconTheme.load(path, 'dark');
      const fonts: AppIconFont[] = [];
      for (const f of theme.fonts) {
        const sfnt = toSfnt(f.data);
        if (sfnt) fonts.push({ id: f.id, data: sfnt.toString('base64'), size: f.size });
      }
      return { theme, langs, fonts };
    }
    return { langs: new Languages([]), fonts: [] };
  }
}

/** TrueType/OpenType bytes as they are, WOFF 1.0 unpacked to them; null for anything else (WOFF2). */
export function toSfnt(buf: Buffer): Buffer | null {
  if (buf.length < 12) return null;
  const sig = buf.readUInt32BE(0);
  if (sig === 0x00010000 || sig === 0x4f54544f /* OTTO */ || sig === 0x74727565 /* true */) return buf;
  if (sig !== 0x774f4646 /* wOFF */ || buf.length < 44) return null;
  const flavor = buf.readUInt32BE(4);
  const numTables = buf.readUInt16BE(12);
  if (buf.length < 44 + numTables * 20) return null;
  const tables: { tag: number; checksum: number; data: Buffer }[] = [];
  for (let i = 0; i < numTables; i++) {
    const e = 44 + i * 20;
    const tag = buf.readUInt32BE(e), offset = buf.readUInt32BE(e + 4), compLength = buf.readUInt32BE(e + 8);
    const origLength = buf.readUInt32BE(e + 12), checksum = buf.readUInt32BE(e + 16);
    if (offset + compLength > buf.length) return null;
    const raw = buf.subarray(offset, offset + compLength);
    const data = compLength < origLength ? inflateSync(raw) : raw;
    if (data.length !== origLength) return null;
    tables.push({ tag, checksum, data });
  }
  let maxPow = 1, log2 = 0;
  while (maxPow * 2 <= numTables) { maxPow *= 2; log2++; }
  const headerLen = 12 + numTables * 16;
  const total = tables.reduce((n, t) => n + ((t.data.length + 3) & ~3), headerLen);
  const out = Buffer.alloc(total);
  out.writeUInt32BE(flavor, 0);
  out.writeUInt16BE(numTables, 4);
  out.writeUInt16BE(maxPow * 16, 6);
  out.writeUInt16BE(log2, 8);
  out.writeUInt16BE(numTables * 16 - maxPow * 16, 10);
  let off = headerLen;
  tables.forEach((t, i) => {
    const e = 12 + i * 16;
    out.writeUInt32BE(t.tag, e);
    out.writeUInt32BE(t.checksum, e + 4);
    out.writeUInt32BE(off, e + 8);
    out.writeUInt32BE(t.data.length, e + 12);
    t.data.copy(out, off);
    off += (t.data.length + 3) & ~3;
  });
  return out;
}
