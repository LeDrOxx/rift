import * as vscode from 'vscode';
// Shared with the agent (which serves the same icons to the phone); bundled by esbuild.
import { findIconTheme, IconTheme, Languages, type FileIcon, type Variant } from '../../agent/src/iconTheme';

/**
 * File icons from the user's active file icon theme (workbench.iconTheme), for the chat webview,
 * which can't read other extensions' files. SVG/PNG icons go as data: URIs, font icons as a glyph
 * plus the font (sent once).
 */

/** A theme font, sent once so the webview can register it with the FontFace API. */
export interface IconFont { id: string; data: string; format: string; weight?: string; style?: string; size?: string }

export class FileIcons {
  private theme?: Promise<IconTheme | undefined>;
  private langs?: Languages;
  private fontsSent = false;

  /** Call when the icon theme, colour theme or installed extensions change, or for a new webview. */
  reset(): void {
    this.theme = undefined;
    this.langs = undefined;
    this.fontsSent = false;
  }

  /** Icons for the requested names (a trailing "/" marks a folder), plus the theme's fonts the first time they're needed. */
  async resolve(names: string[]): Promise<{ icons: Record<string, FileIcon>; fonts?: IconFont[] }> {
    const theme = await (this.theme ??= this.load().catch(() => undefined));
    const langs = (this.langs ??= new Languages(vscode.extensions.all));
    const icons: Record<string, FileIcon> = {};
    for (const n of names.slice(0, 200)) {
      if (typeof n !== 'string' || !n) continue;
      const dir = n.endsWith('/');
      const base = n.replace(/\/+$/, '').split(/[\\/]/).pop() ?? '';
      icons[n] = theme && base ? await theme.icon(base, dir, langs) : null;
    }
    let fonts: IconFont[] | undefined;
    if (theme && !this.fontsSent && theme.fonts.length && Object.values(icons).some((i) => i?.kind === 'font')) {
      fonts = theme.fonts.map((f) => ({ ...f, data: f.data.toString('base64') }));
      this.fontsSent = true;
    }
    return { icons, fonts };
  }

  private async load(): Promise<IconTheme | undefined> {
    const id = vscode.workspace.getConfiguration('workbench').get<string | null>('iconTheme');
    if (!id) return undefined;
    const path = findIconTheme(vscode.extensions.all, id);
    if (!path) return undefined;
    const k = vscode.window.activeColorTheme.kind;
    const variant: Variant =
      k === vscode.ColorThemeKind.Light ? 'light' : k === vscode.ColorThemeKind.HighContrast ? 'highContrast' : k === vscode.ColorThemeKind.HighContrastLight ? 'highContrastLight' : 'dark';
    return IconTheme.load(path, variant);
  }
}
