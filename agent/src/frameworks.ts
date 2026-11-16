import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

/**
 * Non-Node web frameworks, detected from the files in one folder. Each yields the dev-server
 * command its own docs recommend (argument arrays, never shell strings). The URL still comes
 * from the server's output, so ports picked by the framework or by `.env` keep working.
 */
export interface FrameworkService {
  /** Framework id, e.g. `laravel`, `django`. Becomes the service name at the project root. */
  id: string;
  command: string[];
  env?: Record<string, string>;
  /** Serves pages (rather than a JSON API), so the preview should prefer it. */
  pages: boolean;
  /** A package.json `dev` script in the same folder only builds assets for this server (Vite, Tailwind…). */
  ownsAssets: boolean;
}

const read = (file: string): string => {
  try {
    return statSync(file).size < 2_000_000 ? readFileSync(file, 'utf8') : '';
  } catch {
    return '';
  }
};
const has = (dir: string, ...names: string[]) => names.some((n) => existsSync(join(dir, n)));
const list = (dir: string): string[] => {
  try {
    return readdirSync(dir);
  } catch {
    return [];
  }
};

/** The project's Python: its virtualenv, else uv / Poetry / Pipenv, else python3. */
export function pythonCmd(dir: string): string[] {
  for (const v of ['.venv', 'venv', 'env']) if (existsSync(join(dir, v, 'bin', 'python'))) return [`${v}/bin/python`];
  if (has(dir, 'uv.lock')) return ['uv', 'run', 'python'];
  if (has(dir, 'poetry.lock')) return ['poetry', 'run', 'python'];
  if (has(dir, 'Pipfile')) return ['pipenv', 'run', 'python'];
  return ['python3'];
}

const pyDeps = (dir: string) => ['requirements.txt', 'pyproject.toml', 'Pipfile', 'setup.py', 'requirements/base.txt', 'requirements/dev.txt'].map((f) => read(join(dir, f))).join('\n').toLowerCase();

/** `module:variable` of the first file that creates the app object, e.g. `app.main:app`. */
function pyApp(dir: string, ctor: RegExp): string | undefined {
  for (const f of ['main.py', 'app.py', 'server.py', 'api.py', 'wsgi.py', 'asgi.py', 'app/main.py', 'src/main.py', 'src/app.py', 'app/__init__.py']) {
    const m = new RegExp(`^(\\w+)\\s*(?::[^=]+)?=\\s*${ctor.source}`, 'm').exec(read(join(dir, f)));
    if (m) return `${f.replace(/\/__init__\.py$|\.py$/, '').replace(/\//g, '.')}:${m[1]}`;
  }
  return undefined;
}

const ruby = (dir: string, ...cmd: string[]) => (has(dir, 'Gemfile') ? ['bundle', 'exec', ...cmd] : cmd);

type Detector = (dir: string, isRoot: boolean) => FrameworkService | undefined;

/** Checked in order; the first match in a folder wins. */
const DETECTORS: Detector[] = [
  // PHP
  (d) => (has(d, 'artisan') && has(d, 'composer.json') ? { id: 'laravel', command: ['php', 'artisan', 'serve'], pages: true, ownsAssets: true } : undefined),
  (d) =>
    has(d, 'bin/console') && has(d, 'composer.json') && has(d, 'public/index.php')
      ? { id: 'symfony', command: ['php', '-S', '127.0.0.1:8000', '-t', 'public'], pages: true, ownsAssets: true }
      : undefined,
  (d) => (has(d, 'composer.json', 'index.php') && has(d, 'public/index.php') ? { id: 'php', command: ['php', '-S', '127.0.0.1:8000', '-t', 'public'], pages: true, ownsAssets: true } : undefined),
  (d) => (has(d, 'index.php') ? { id: 'php', command: ['php', '-S', '127.0.0.1:8000'], pages: true, ownsAssets: true } : undefined),

  // Python
  (d) => (has(d, 'manage.py') ? { id: 'django', command: [...pythonCmd(d), 'manage.py', 'runserver'], pages: true, ownsAssets: true } : undefined),
  (d) => {
    if (!pyDeps(d).includes('fastapi')) return undefined;
    const app = pyApp(d, /FastAPI\(/);
    return app ? { id: 'fastapi', command: [...pythonCmd(d), '-m', 'uvicorn', app, '--reload'], pages: false, ownsAssets: false } : undefined;
  },
  (d) => {
    if (!pyDeps(d).includes('flask')) return undefined;
    const app = pyApp(d, /Flask\(/);
    return app ? { id: 'flask', command: [...pythonCmd(d), '-m', 'flask', '--app', app, 'run', '--debug'], pages: true, ownsAssets: true } : undefined;
  },
  (d) => {
    if (!pyDeps(d).includes('streamlit')) return undefined;
    const file = ['streamlit_app.py', 'app.py', 'main.py', 'Home.py'].find((f) => /import streamlit/.test(read(join(d, f))));
    return file ? { id: 'streamlit', command: [...pythonCmd(d), '-m', 'streamlit', 'run', file, '--server.headless', 'true'], pages: true, ownsAssets: false } : undefined;
  },

  // Ruby
  (d) => {
    if (!has(d, 'bin/rails')) return undefined;
    // bin/dev (Rails 7+) also runs the CSS/JS watchers from Procfile.dev.
    return { id: 'rails', command: has(d, 'bin/dev') ? ['bin/dev'] : ['bin/rails', 'server'], pages: true, ownsAssets: true };
  },
  (d) => (has(d, '_config.yml') && /jekyll/.test(read(join(d, 'Gemfile'))) ? { id: 'jekyll', command: ruby(d, 'jekyll', 'serve'), pages: true, ownsAssets: true } : undefined),
  (d) => (has(d, 'config.ru') ? { id: 'rack', command: ruby(d, 'rackup'), pages: true, ownsAssets: false } : undefined),

  // Elixir
  (d) => (/:phoenix\b/.test(read(join(d, 'mix.exs'))) ? { id: 'phoenix', command: ['mix', 'phx.server'], pages: true, ownsAssets: true } : undefined),

  // Go: only programs that serve HTTP.
  (d) => {
    const mod = read(join(d, 'go.mod'));
    if (!mod) return undefined;
    const web = /gin-gonic|labstack\/echo|gofiber|go-chi|gorilla\/mux|a-h\/templ/.test(mod) || /net\/http/.test(read(join(d, 'main.go')));
    if (!web) return undefined;
    if (has(d, '.air.toml')) return { id: 'go', command: ['air'], pages: false, ownsAssets: false };
    if (has(d, 'main.go')) return { id: 'go', command: ['go', 'run', '.'], pages: false, ownsAssets: false };
    const cmds = list(join(d, 'cmd')).filter((n) => has(d, `cmd/${n}/main.go`));
    return cmds.length === 1 ? { id: 'go', command: ['go', 'run', `./cmd/${cmds[0]}`], pages: false, ownsAssets: false } : undefined;
  },

  // .NET (ASP.NET Core)
  (d) =>
    list(d).some((f) => f.endsWith('.csproj') && /Sdk="Microsoft\.NET\.Sdk\.(Web|BlazorWebAssembly)"/.test(read(join(d, f))))
      ? { id: 'dotnet', command: ['dotnet', 'watch', 'run'], env: { DOTNET_WATCH_SUPPRESS_LAUNCH_BROWSER: '1' }, pages: true, ownsAssets: false }
      : undefined,

  // Java / Kotlin (Spring Boot)
  (d) => {
    if (/spring-boot/.test(read(join(d, 'pom.xml')))) return { id: 'spring', command: has(d, 'mvnw') ? ['./mvnw', 'spring-boot:run'] : ['mvn', 'spring-boot:run'], pages: false, ownsAssets: false };
    if (/org\.springframework\.boot/.test(read(join(d, 'build.gradle')) + read(join(d, 'build.gradle.kts'))))
      return { id: 'spring', command: has(d, 'gradlew') ? ['./gradlew', 'bootRun'] : ['gradle', 'bootRun'], pages: false, ownsAssets: false };
    return undefined;
  },

  // Deno (Fresh, Hono, Oak…)
  (d) => {
    for (const f of ['deno.json', 'deno.jsonc']) {
      const tasks = /"tasks"\s*:\s*\{([^}]*)\}/s.exec(read(join(d, f)))?.[1] ?? '';
      const task = ['dev', 'start', 'serve'].find((t) => new RegExp(`"${t}"\\s*:`).test(tasks));
      if (task) return { id: 'deno', command: ['deno', 'task', task], pages: true, ownsAssets: false };
    }
    return undefined;
  },

  // Static site generators
  (d) =>
    has(d, 'hugo.toml', 'hugo.yaml', 'hugo.json') || (has(d, 'config.toml') && has(d, 'content', 'layouts', 'archetypes'))
      ? { id: 'hugo', command: ['hugo', 'server'], pages: true, ownsAssets: false }
      : undefined,

  // A plain HTML site with nothing to build (root only).
  (d, isRoot) =>
    isRoot && has(d, 'index.html') && !has(d, 'package.json')
      ? { id: 'static', command: ['python3', '-m', 'http.server', '8000', '--bind', '127.0.0.1'], pages: true, ownsAssets: false }
      : undefined,
];

/** The web framework that serves the folder, if any. */
export function detectFramework(dir: string, isRoot = true): FrameworkService | undefined {
  for (const detect of DETECTORS) {
    const s = detect(dir, isRoot);
    if (s) return s;
  }
  return undefined;
}
