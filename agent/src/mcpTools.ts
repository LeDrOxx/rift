import { createSdkMcpServer, tool } from '@anthropic-ai/claude-agent-sdk';
import { z } from 'zod';
import type { Devices } from './devices.js';
import type { EventBus } from './events.js';
import type { FlutterRunner } from './flutterRun.js';
import { runBuffer, TOOLS } from './proc.js';
import type { Session } from './sessions.js';
import type { StreamManager } from './stream/manager.js';

const text = (t: string) => ({ content: [{ type: 'text' as const, text: t }] });

/**
 * In-process MCP server so prompts like "fire up the iPhone simulator and run the app" work.
 * Each tool calls the same code as the buttons in the app (the buttons cost no quota).
 */
export function riftMcpServer(deps: { devices: Devices; runner: FlutterRunner; streams: StreamManager; bus: EventBus }) {
  return (session: Session) =>
    createSdkMcpServer({
      name: 'rift',
      version: '0.1.0',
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
          'Run the current Flutter project on a booted device (flutter run, managed by Rift so hot reload works).',
          { device_id: z.string().describe('Booted device id from list_devices') },
          async ({ device_id }) => {
            const d = await deps.devices.find(device_id);
            const target = d.platform === 'android' ? (d.serial ?? d.id) : d.id;
            const app = await deps.runner.run(session.project, target);
            await deps.streams.start(d).catch(() => undefined);
            deps.bus.publish('ui.navigate', { tab: 'device', deviceId: d.id }, { sessionId: session.id, project: session.project });
            return text(`flutter run started on ${d.name} (state: ${app.state}). Logs stream to the Rift app.${app.dtdUri ? ` DTD: ${app.dtdUri}` : ''}`);
          },
        ),
        tool(
          'hot_reload',
          'Hot reload (or hot restart with full=true) the Flutter app Rift is running for this project.',
          { full: z.boolean().optional().describe('true = hot restart') },
          async ({ full }) => {
            const r = await deps.runner.reload(session.project, !!full);
            return text(r.ok ? `${full ? 'Hot restart' : 'Hot reload'} done.` : `Reload reported: ${r.message ?? 'error'}`);
          },
        ),
        tool('stop_app', 'Stop the Flutter app Rift is running for this project.', {}, async () => {
          await deps.runner.stop(session.project);
          return text('Stopped.');
        }),
        tool('app_status', 'Show whether Rift is running the app for this project, on which device, and its DTD URI.', {}, async () => {
          const a = deps.runner.get(session.project);
          return text(a ? JSON.stringify(a) : 'Not running');
        }),
        tool(
          'screenshot',
          'Take a screenshot of a booted simulator/emulator to look at the UI.',
          { device_id: z.string() },
          async ({ device_id }) => {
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
