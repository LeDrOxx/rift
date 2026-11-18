import { readFile } from 'node:fs/promises';
import { dirname, extname, resolve } from 'node:path';

/**
 * VS Code file icon themes (Seti, Material Icon Theme, vscode-icons, ...): parsing and per-file lookup.
 * Pure Node, no VS Code API, so the agent (icons for the phone) and the VS Code extension (its chat)
 * resolve icons the same way. The extension imports this file directly.
 */

/** What a chat draws for one file name; null means "use the built-in fallback". */
export type FileIcon =
  | { kind: 'img'; src: string }
  | { kind: 'font'; font: string; char: string; color?: string; size?: string }
  | null;

/** A theme font as raw bytes plus how to register it. */
export interface ThemeFont { id: string; data: Buffer; format: string; weight?: string; style?: string; size?: string }

/** An installed extension: where it lives and its package.json. */
export interface ExtensionInfo { extensionPath: string; packageJSON: any }

export type Variant = 'dark' | 'light' | 'highContrast' | 'highContrastLight';

interface IconDef { iconPath?: string; fontCharacter?: string; fontColor?: string; fontId?: string; fontSize?: string }
interface Associations {
  file?: string;
  folder?: string;
  fileExtensions?: Record<string, string>;
  fileNames?: Record<string, string>;
  folderNames?: Record<string, string>;
  languageIds?: Record<string, string>;
}
interface ThemeJson extends Associations {
  iconDefinitions?: Record<string, IconDef>;
  fonts?: { id: string; src: { path: string; format: string }[]; weight?: string; style?: string; size?: string }[];
  light?: Associations;
  highContrast?: Associations;
}

const lower = (m?: Record<string, string>): Map<string, string> => new Map(Object.entries(m ?? {}).map(([k, v]) => [k.toLowerCase(), v]));
const MAX_ICON_BYTES = 256 * 1024;
const MAX_FONT_BYTES = 2 * 1024 * 1024;

/** File name → language id, from the extensions' contributes.languages (themes map many types by language). */
export class Languages {
  private readonly byName = new Map<string, string>();
  private readonly byExt = new Map<string, string>();

  constructor(exts: Iterable<ExtensionInfo>) {
    for (const ext of exts) {
      const langs = (ext.packageJSON?.contributes?.languages ?? []) as { id?: string; extensions?: string[]; filenames?: string[] }[];
      if (!Array.isArray(langs)) continue;
      for (const l of langs) {
        if (!l?.id) continue;
        for (const e of l.extensions ?? []) if (typeof e === 'string' && !this.byExt.has(e.toLowerCase())) this.byExt.set(e.toLowerCase(), l.id);
        for (const f of l.filenames ?? []) if (typeof f === 'string' && !this.byName.has(f.toLowerCase())) this.byName.set(f.toLowerCase(), l.id);
      }
    }
  }

  of(name: string): string | undefined {
    const hit = this.byName.get(name);
    if (hit) return hit;
    for (let i = name.indexOf('.'); i !== -1; i = name.indexOf('.', i + 1)) {
      const lang = this.byExt.get(name.slice(i));
      if (lang) return lang;
    }
    return undefined;
  }
}

/** Path of the theme JSON that an extension contributes under this id. */
export function findIconTheme(exts: Iterable<ExtensionInfo>, id: string): string | undefined {
  for (const ext of exts) {
    const themes = ext.packageJSON?.contributes?.iconThemes;
    if (!Array.isArray(themes)) continue;
    const t = themes.find((x: { id?: string; path?: unknown }) => x?.id === id && typeof x.path === 'string');
    if (t) return resolve(ext.extensionPath, t.path);
  }
  return undefined;
}

export class IconTheme {
  private readonly cache = new Map<string, FileIcon>();
  private readonly fileNames: Map<string, string>;
  private readonly fileExtensions: Map<string, string>;
  private readonly folderNames: Map<string, string>;
  private readonly languageIds: Map<string, string>;
  private readonly file?: string;
  private readonly folder?: string;
  readonly fonts: ThemeFont[] = [];

  private constructor(private readonly json: ThemeJson, private readonly dir: string, variant: Associations | undefined) {
    // A light / high-contrast variant overrides the base associations it defines.
    this.fileNames = new Map([...lower(json.fileNames), ...lower(variant?.fileNames)]);
    this.fileExtensions = new Map([...lower(json.fileExtensions), ...lower(variant?.fileExtensions)]);
    this.folderNames = new Map([...lower(json.folderNames), ...lower(variant?.folderNames)]);
    this.languageIds = new Map([...lower(json.languageIds), ...lower(variant?.languageIds)]);
    this.file = variant?.file ?? json.file;
    this.folder = variant?.folder ?? json.folder;
  }

  static async load(jsonPath: string, variant: Variant = 'dark'): Promise<IconTheme> {
    const json = JSON.parse(stripJsonComments(await readFile(jsonPath, 'utf8'))) as ThemeJson;
    const light = variant === 'light' || variant === 'highContrastLight';
    const hc = variant === 'highContrast' || variant === 'highContrastLight';
    const v = hc ? json.highContrast ?? (light ? json.light : undefined) : light ? json.light : undefined;
    const theme = new IconTheme(json, dirname(jsonPath), v);
    for (const f of json.fonts ?? []) {
      const src = f.src?.[0];
      if (!src?.path) continue;
      const data = await readFile(resolve(theme.dir, src.path)).catch(() => undefined);
      if (data && data.length <= MAX_FONT_BYTES) theme.fonts.push({ id: f.id, data, format: src.format, weight: f.weight, style: f.style, size: f.size });
    }
    return theme;
  }

  /** Icon for a file name (or folder name with dir = true). */
  async icon(name: string, dir: boolean, langs: Languages): Promise<FileIcon> {
    const key = `${dir ? 'd' : 'f'}:${name.toLowerCase()}`;
    if (!this.cache.has(key)) this.cache.set(key, await this.render(this.defId(name.toLowerCase(), dir, langs)).catch(() => null));
    return this.cache.get(key)!;
  }

  /** VS Code's order: exact file name, then extensions longest first (a.test.ts → test.ts → ts), language, default. */
  private defId(name: string, dir: boolean, langs: Languages): string | undefined {
    if (dir) return this.folderNames.get(name) ?? this.folder;
    const byName = this.fileNames.get(name);
    if (byName) return byName;
    for (let i = name.indexOf('.'); i !== -1; i = name.indexOf('.', i + 1)) {
      const hit = this.fileExtensions.get(name.slice(i + 1));
      if (hit) return hit;
    }
    const lang = langs.of(name);
    return (lang && this.languageIds.get(lang)) || this.file;
  }

  private async render(id: string | undefined): Promise<FileIcon> {
    const def = id ? this.json.iconDefinitions?.[id] : undefined;
    if (!def) return null;
    if (def.iconPath) {
      const path = resolve(this.dir, def.iconPath);
      const ext = extname(path).toLowerCase();
      const mime = ext === '.svg' ? 'image/svg+xml' : ext === '.png' ? 'image/png' : ext === '.jpg' || ext === '.jpeg' ? 'image/jpeg' : undefined;
      if (!mime) return null;
      const data = await readFile(path).catch(() => undefined);
      if (!data || data.length > MAX_ICON_BYTES) return null;
      return { kind: 'img', src: `data:${mime};base64,${data.toString('base64')}` };
    }
    if (def.fontCharacter) {
      const font = def.fontId ?? this.fonts[0]?.id;
      if (!font) return null;
      // Theme JSON writes the glyph as "\E001"; turn it into the character itself.
      const char = def.fontCharacter.replace(/\\([0-9a-fA-F]{1,6})/g, (_, h: string) => String.fromCodePoint(parseInt(h, 16)));
      return { kind: 'font', font, char, color: def.fontColor, size: def.fontSize };
    }
    return null;
  }
}

/** JSON with comments and trailing commas (icon themes, VS Code settings). Strings are left alone. */
export function stripJsonComments(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === '"') {
      const start = i;
      for (i++; i < s.length && s[i] !== '"'; i++) if (s[i] === '\\') i++;
      out += s.slice(start, i + 1);
    } else if (c === '/' && s[i + 1] === '/') {
      while (i < s.length && s[i] !== '\n') i++;
      out += '\n';
    } else if (c === '/' && s[i + 1] === '*') {
      i = s.indexOf('*/', i + 2);
      if (i === -1) break;
      i++;
    } else out += c;
  }
  return out.replace(/,(\s*[}\]])/g, '$1');
}
