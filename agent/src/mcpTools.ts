import { createSdkMcpServer, tool } from '@anthropic-ai/claude-agent-sdk';
import { z } from 'zod';
import { scriptShell, type Actions } from './actions.js';
import { AGENT_VERSION } from './config.js';
import type { Devices } from './devices.js';
import type { EventBus } from './events.js';
import type { AppRunners } from './runners/index.js';
import { runBuffer, TOOLS } from './proc.js';
import type { ServiceRunner } from './services.js';
import type { Session } from './sessions.js';
import type { BrowserPage, BrowserState } from './stream/browser.js';
import type { StreamManager } from './stream/manager.js';

const text = (t: string) => ({ content: [{ type: 'text' as const, text: t }] });

/**
 * In-process MCP server so prompts like "fire up the iPhone simulator and run the app" work.
 * Each tool calls the same code as the buttons in the app (the buttons cost no quota).
 */
export interface McpDeps {
  devices: Devices;
  runner: AppRunners;
  streams: StreamManager;
  bus: EventBus;
  services: ServiceRunner;
  actions: Actions;
  openBrowser: (project: string, opts: { url?: string; viewport?: unknown }) => Promise<BrowserState>;
  browserPage: (project: string) => BrowserPage | undefined;
}

const VIEWPORT = z
  .union([z.enum(['phone', 'tablet', 'laptop', 'desktop']), z.object({ width: z.number(), height: z.number(), mobile: z.boolean().optional() })])
  .optional()
  .describe('phone | tablet | laptop | desktop, or {width, height}');

export function riftMcpServer(deps: McpDeps) {
  return (session: Session) =>
    createSdkMcpServer({
      name: 'rift',
      version: AGENT_VERSION,
      // Rift's device and preview tools are core to the app: keep them loaded, not behind ToolSearch.
      alwaysLoad: true,
      tools: [
        tool('list_devices', 'List iOS simulators and Android emulators on this Mac with their state.', {}, async () => {
          const list = await deps.devices.list({ all: true });
          return text(list.map((d) => `${d.id}\t${d.platform}\t${d.name}\t${d.os ?? ''}\t${d.state}`).join('\n') || 'No devices');
        }),
        tool(
          'boot_device',
          'Boot a simulator/emulator by id (from list_devices) and show it live in the Rift app on the phone.',
          { id: z.string().describe('Device id from list_devices') },
          async ({ id }) => {
            const d = await deps.devices.boot(id);
            await deps.streams.start(d).catch(() => undefined);
            deps.bus.publish('ui.navigate', { tab: 'device', deviceId: d.id }, { sessionId: session.id, project: session.project });
            return text(`Booted ${d.name} (${d.id}).`);
          },
        ),
        tool(
          'run_app',
          'Build and run the current project (Flutter, React Native/Expo, or native iOS/Android) on a booted device, managed by Rift so reload and logs work. Returns once the build has started; check app_status.',
          { device_id: z.string().describe('Booted device id from list_devices') },
          async ({ device_id }) => {
            const d = await deps.devices.find(device_id);
            const app = await deps.runner.run(session.project, d);
            await deps.streams.start(d).catch(() => undefined);
            deps.bus.publish('ui.navigate', { tab: 'device', deviceId: d.id }, { sessionId: session.id, project: session.project });
            return text(`${app.kind} app starting on ${d.name} (state: ${app.state}). Logs stream to the Rift app.${app.dtdUri ? ` DTD: ${app.dtdUri}` : ''}`);
          },
        ),
        tool(
          'hot_reload',
          'Reload the app Rift is running. Flutter: hot reload, full=true hot restart. React Native: reload JS, full=true rebuild and reinstall (needed after native changes). Native iOS/Android: relaunch, full=true rebuild and reinstall.',
          { full: z.boolean().optional().describe('true = the heavier action (hot restart / rebuild)') },
          async ({ full }) => {
            const r = await deps.runner.reload(session.project, !!full);
            const kind = deps.runner.get(session.project)?.kind;
            const what = kind === 'flutter' || !kind ? (full ? 'Hot restart' : 'Hot reload') : (r.message ?? 'Reload');
            return text(r.ok ? `${what} done.` : `Reload reported: ${r.message ?? 'error'}`);
          },
        ),
        tool('stop_app', 'Stop the app Rift is running for this project.', {}, async () => {
          await deps.runner.stop(session.project);
          return text('Stopped.');
        }),
        tool('app_status', 'Show whether Rift is running the app for this project: kind, state, device (and DTD URI for Flutter).', {}, async () => {
          const a = deps.runner.get(session.project);
          return text(a ? JSON.stringify(a) : 'Not running');
        }),
        tool(
          'list_services',
          "List this project's dev servers and backends (detected web frameworks such as Laravel, Django or Rails, package.json scripts, .rift/services.json or Node launch configs) with their state and URL. Start them with start_service instead of running them through Bash, so they keep running and their logs reach the Rift app.",
          {},
          async () => {
            const { services, errors } = deps.services.list(session.project);
            const lines = services.map((s) => `${s.name}\t${s.state}\t${s.url ?? ''}\t${s.command.join(' ')}${s.cwd ? `  (in ${s.cwd})` : ''}`);
            return text([...lines, ...errors.map((e) => `! ${e}`)].join('\n') || 'No services found. Add .rift/services.json: {"services":[{"name":"api","cwd":"backend","command":["npm","run","dev"]}]}');
          },
        ),
        tool(
          'start_service',
          'Start a dev server or backend by name (from list_services). Returns once it is started; its URL appears when it prints one.',
          { name: z.string() },
          async ({ name }) => {
            const s = await deps.services.start(session.project, name);
            const url = await waitForUrl(deps.services, session.project, name, 20_000);
            return text(`${name}: ${deps.services.get(session.project, name)?.state ?? s.state}${url ? ` at ${url}` : ' (no URL yet; check service_logs)'}`);
          },
        ),
        tool('stop_service', 'Stop a running service by name.', { name: z.string() }, async ({ name }) => {
          await deps.services.stop(session.project, name);
          return text(`Stopped ${name}.`);
        }),
        tool('restart_service', 'Restart a service by name (e.g. after changing config or env files).', { name: z.string() }, async ({ name }) => {
          await deps.services.restart(session.project, name);
          const url = await waitForUrl(deps.services, session.project, name, 20_000);
          return text(`Restarted ${name}${url ? ` at ${url}` : ''}.`);
        }),
        tool(
          'service_logs',
          "Read a service's recent output (stdout and stderr).",
          { name: z.string(), lines: z.number().int().min(1).max(2000).optional() },
          async ({ name, lines }) => {
            const logs = deps.services.logs(session.project, name, lines ?? 200);
            return text(logs.map((l) => (l.error ? `[err] ${l.line}` : l.line)).join('\n') || 'No output yet.');
          },
        ),
        tool('list_actions', "List the user's saved Rift actions (one-tap jobs they run from their phone).", {}, async () =>
          text(deps.actions.all().map((a) => `${a.id}\t${a.name}\t${a.kind}${a.draft ? '\tdraft' : ''}${a.run ? `\tlast: ${a.run.state}` : ''}`).join('\n') || 'No actions'),
        ),
        tool(
          'save_action',
          `Propose a Rift action: a ${scriptShell()} script the user can run from their phone with one tap. It is saved as a draft they must review before it can run. It runs in a terminal window unless window is false. Pass id only to change a draft.`,
          {
            id: z.string().optional(),
            name: z.string().describe('Short label for a tile'),
            script: z.string(),
            cwd: z.string().optional().describe('Working folder (default: home)'),
            timeout_sec: z.number().int().optional().describe('Stops the script after this long. Leave out for no limit'),
            window: z.boolean().optional().describe("Scripts run in a terminal window on the computer's screen, where the user can watch and answer. Set to false only if they ask for the background, where nothing can be answered"),
            confirm: z.boolean().optional().describe('Ask before each run; set it for anything destructive'),
          },
          async ({ timeout_sec, ...p }) => {
            const a = deps.actions.saveDraft({ ...p, timeoutSec: timeout_sec });
            return text(`Saved draft "${a.name}" (${a.id}). The user has to review it in Rift before it can run.`);
          },
        ),
        tool(
          'open_in_browser',
          "Open a URL (default: the project's running dev server) in Rift's Chrome preview and show it live on the phone. Optionally set the viewport size to check responsive layouts.",
          { url: z.string().optional().describe('e.g. http://localhost:5173/settings'), viewport: VIEWPORT },
          async ({ url, viewport }) => {
            const st = await deps.openBrowser(session.project, { url, viewport });
            deps.bus.publish('ui.navigate', { tab: 'device', preview: 'browser' }, { sessionId: session.id, project: session.project });
            return text(`Showing ${st.url} at ${st.viewport.width}×${st.viewport.height}${st.viewport.mobile ? ' (mobile)' : ''}.`);
          },
        ),
        tool(
          'browser_console',
          'Console messages, uncaught exceptions and failed network requests from the preview page (oldest first).',
          { clear: z.boolean().optional().describe('Clear the buffer after reading') },
          async ({ clear }) => {
            const page = deps.browserPage(session.project);
            if (!page) return text('The preview is not open. Call open_in_browser first.');
            const items = page.console(!!clear);
            return text(items.map((d) => `[${d.kind}:${d.level}] ${d.text}${d.url ? `  (${d.url})` : ''}`).join('\n') || `No messages. Page: ${page.url}`);
          },
        ),
        tool(
          'screenshot',
          'Take a screenshot of a booted simulator/emulator, or of the web preview with device_id "browser".',
          { device_id: z.string() },
          async ({ device_id }) => {
            if (device_id === 'browser') {
              const page = deps.browserPage(session.project);
              if (!page) return text('The preview is not open. Call open_in_browser first.');
              const png = await page.screenshot();
              return { content: [{ type: 'image' as const, data: png.toString('base64'), mimeType: 'image/png' }] };
            }
            const d = await deps.devices.find(device_id);
            const png = await screenshot(d.platform, d.platform === 'android' ? (d.serial ?? d.id) : d.id);
            return { content: [{ type: 'image' as const, data: png.toString('base64'), mimeType: 'image/png' }] };
          },
        ),
      ],
    });
}

export async function screenshot(platform: 'ios' | 'android', id: string): Promise<Buffer> {
  if (platform === 'ios') return runBuffer(TOOLS.xcrun, ['simctl', 'io', id, 'screenshot', '--type=png', '-']);
  return runBuffer(TOOLS.adb, ['-s', id, 'exec-out', 'screencap', '-p']);
}

/** Waits (bounded) until a service prints its URL or stops. */
async function waitForUrl(services: ServiceRunner, project: string, name: string, ms: number): Promise<string | undefined> {
  const until = Date.now() + ms;
  for (;;) {
    const s = services.get(project, name);
    if (!s || s.url || s.state === 'stopped' || s.state === 'crashed' || Date.now() > until) return s?.url;
    await new Promise((r) => setTimeout(r, 250));
  }
}
