/**
 * Files named in a chat, which can be in the project or anywhere else on the computer (a temporary
 * screenshot, another repo). Same rules as `outsidePath` in app/lib/core/host.dart.
 */

/**
 * The absolute path of a file that isn't in `project`, or undefined for a project file. `home` is
 * the computer's home folder: `~/` paths always count as outside, and a free chat (`project` is the home folder) has no
 * project files at all.
 */
export function outsidePath(path: string, project: string, home?: string): string | undefined {
  if (home && path.startsWith('~/')) return home + path.slice(1);
  const drive = /^[A-Za-z]:[\\/]/.test(path);
  const absolute = drive || path.startsWith('/') || path.startsWith('\\\\');
  if (home && project === home) return absolute ? path : `${home}/${path}`;
  if (!absolute) return undefined;
  // Windows paths mix separators and ignore case.
  const norm = (p: string) => (drive ? p.replace(/\\/g, '/').toLowerCase() : p);
  const root = norm(project);
  return norm(path).startsWith(root.endsWith('/') ? root : `${root}/`) ? undefined : path;
}

/** The path in an image's `src`: percent-encoded, maybe a `file://` URL. */
export function imagePath(src: string): string {
  let p = src.replace(/^file:\/\//i, '');
  try {
    p = decodeURIComponent(p);
  } catch {
    // a literal % in the name
  }
  return p.replace(/^\/(?=[A-Za-z]:\/)/, ''); // file:///C:/x.png
}

/** Splits `a/b.ts:12`, `b.ts:12-20` or `b.ts#L12` into the path and its line (0 = none). */
export function parseFileRef(ref: string): { path: string; line: number } {
  const m = /^(.*?)(?::(\d+)(?:[-:]\d+)?|#L(\d+)(?:-L?\d+)?)?$/.exec(ref.trim());
  return { path: (m?.[1] ?? ref).replace(/^\.\//, ''), line: Number(m?.[2] ?? m?.[3] ?? 0) };
}
