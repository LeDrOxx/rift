// Fake window.rift for dev/preview.html. ?state=fresh shows a first run with Serve not approved.
(() => {
  const fresh = new URLSearchParams(location.search).get('state') === 'fresh';
  const subs = { step: [], agent: [], logs: [], nav: [], update: [] };
  const on = (k) => (cb) => (subs[k].push(cb), () => (subs[k] = subs[k].filter((f) => f !== cb)));
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const qr = '<svg viewBox="0 0 10 10"><rect width="10" height="10" fill="white"/><path d="M1 1h3v3H1zM6 1h3v3H6zM1 6h3v3H1zM5 5h1v1H5zM7 7h2v2H7z" fill="black"/></svg>';
  let agent = { state: 'running', version: '0.1.5', bundledVersion: '0.1.5', status: { agentVersion: '0.1.5', connections: 2, sessions: 1, running: 0, startedAt: Date.now() - 3.6e6 * 5, port: 7878 } };
  const steps = fresh
    ? [
        { step: 'claude.installed', status: 'ok', message: 'Claude Code found (/usr/local/bin/claude)' },
        { step: 'claude.login', status: 'action', message: 'Run `claude` and sign in with /login using your Claude subscription' },
        { step: 'agent', status: 'ok', message: 'Rift agent 0.1.5 is running' },
        { step: 'tailscale.installed', status: 'ok', message: 'Tailscale is installed' },
        { step: 'tailscale.running', status: 'ok', message: 'Signed in as you@example.com (laptop.tail1234.ts.net)' },
        { step: 'tailscale.serve', status: 'action', code: 'https-off', url: 'https://login.tailscale.com/f/https?node=abc', message: 'Turn on HTTPS Certificates for your tailnet (one click on the page that opens), then come back', detail: { command: ['tailscale', 'serve', '--bg', '7878'], output: 'HTTPS is not enabled for your tailnet.\nTo enable, visit:\n\n   https://login.tailscale.com/f/https?node=abc\n[exit code 1]' } },
        { step: 'https', status: 'skipped', message: 'Needs secure access' },
        { step: 'browser', preview: 'web', status: 'ok', message: 'A Chromium browser is installed for the web preview' },
        { step: 'ffmpeg', preview: 'web', status: 'optional', message: 'Install ffmpeg for the web preview', url: 'https://ffmpeg.org/download.html' },
        { step: 'android', preview: 'android', status: 'ok', message: 'Android SDK found with 2 emulators' },
        { step: 'ios', preview: 'ios', status: 'ok', message: 'Xcode found with 12 iOS simulators' },
        { step: 'idb', preview: 'ios', status: 'ok', message: 'idb_companion is installed (iOS simulator video and touch)' },
      ]
    : [
        { step: 'claude.installed', status: 'ok', message: 'Claude Code found' },
        { step: 'claude.login', status: 'ok', message: 'Signed in (max plan)' },
        { step: 'agent', status: 'ok', message: 'Rift agent 0.1.5 is running' },
        { step: 'tailscale.installed', status: 'ok', message: 'Tailscale is installed' },
        { step: 'tailscale.running', status: 'ok', message: 'Signed in as you@example.com (laptop.tail1234.ts.net)' },
        { step: 'tailscale.serve', status: 'ok', message: 'Secure access is on (tailscale serve)' },
        { step: 'https', status: 'ok', message: 'Reachable at https://laptop.tail1234.ts.net' },
        { step: 'browser', preview: 'web', status: 'ok', message: 'A Chromium browser is installed for the web preview' },
        { step: 'ffmpeg', preview: 'web', status: 'ok', message: 'ffmpeg is installed (hardware H.264: h264_videotoolbox)' },
        { step: 'android', preview: 'android', status: 'ok', message: 'Android SDK found with 2 emulators' },
        { step: 'ios', preview: 'ios', status: 'ok', message: 'Xcode found with 12 iOS simulators' },
        { step: 'idb', preview: 'ios', status: 'ok', message: 'idb_companion is installed (iOS simulator video and touch)' },
      ];
  const devices = fresh ? [] : [{ id: 'd1', name: 'Pixel 9', revoked: 0, created_at: Date.now() - 864e5 * 3, last_seen: Date.now() }, { id: 'd2', name: 'iPhone', revoked: 0, created_at: Date.now() - 864e5 * 9, last_seen: Date.now() - 864e5 }];
  const conns = fresh ? [] : [{ id: 'c1', client: 'phone', deviceId: 'd1', deviceName: 'Pixel 9', connectedAt: Date.now() - 6e4, viaTailnet: true, rttMs: 38, foreground: true }];
  let frames = 0;
  const preview = { web: { ok: true, target: 'web', device: 'Rift test page', frames: 122, keyframes: 6, rtpPackets: 1487, kb: 1572, width: 592, height: 1280, startMs: 23, inputOk: true, at: Date.now() - 6e5 } };
  const act = (id, name, icon, extra) => ({ id, name, icon, kind: 'script', confirm: false, pinned: true, widget: false, ...extra });
  let actions = fresh ? [] : [
    act('a1', 'Lock', 'lock', { kind: 'control', control: 'lock', widget: true, run: { state: 'done', startedAt: Date.now() - 6e5, endedAt: Date.now() - 6e5 } }),
    act('a5', 'Mute', 'volume-off', { kind: 'control', control: 'mute', run: { state: 'done', startedAt: Date.now() - 6e5, endedAt: Date.now() - 6e5 } }),
    act('a6', 'Volume up', 'volume-plus', { kind: 'control', control: 'volumeUp' }),
    act('a2', 'Clean Docker', 'trash', { script: 'docker system prune -f\necho "Done"', run: { state: 'failed', startedAt: Date.now() - 9e6, endedAt: Date.now() - 9e6, error: 'Exit code 1' } }),
    act('a3', 'Back up photos', 'cloud-upload', { script: 'rsync -a ~/Pictures /Volumes/Backup', confirm: true, run: { state: 'running', startedAt: Date.now() - 4e3 } }),
    act('a4', 'Clear caches', 'broom', { script: 'rm -rf ~/Library/Caches/example', pinned: false, draft: true }),
  ];
  let muted = true;
  window.rift = {
    actions: async () => ({ actions, state: { muted, volume: 40, locked: false, displayOff: false }, controls: ['lock', 'displayOff', 'sleep', 'volume', 'volumeUp', 'volumeDown', 'mute', 'openApp', 'openUrl', 'restart', 'shutdown'], shell: 'zsh', shortcuts: true, window: true }),
    saveAction: async (a) => { const id = a.id ?? 'a' + Date.now(); const next = { ...act(id, '', 'terminal'), ...actions.find((x) => x.id === id), ...a, id }; if (a.draft === false) delete next.draft; actions = actions.some((x) => x.id === id) ? actions.map((x) => (x.id === id ? next : x)) : [...actions, next]; return next; },
    deleteAction: async (id) => { actions = actions.filter((a) => a.id !== id); return true; },
    runAction: async (id, on) => { if (on !== undefined) muted = on; actions = actions.map((a) => (a.id === id ? { ...a, run: { state: 'running', startedAt: Date.now() } } : a)); setTimeout(() => { actions = actions.map((a) => (a.id === id ? { ...a, run: { ...a.run, state: 'done', endedAt: Date.now() } } : a)); }, 2500); return true; },
    stopAction: async (id) => { actions = actions.map((a) => (a.id === id ? { ...a, run: { ...a.run, state: 'stopped', endedAt: Date.now() } } : a)); },
    actionLog: async (id) => ({ lines: ['step 1', 'step 2'], run: actions.find((a) => a.id === id)?.run }),
    installedApps: async () => [{ id: 'com.apple.Safari', name: 'Safari' }, { id: 'com.apple.Music', name: 'Music' }],
    appleShortcuts: async () => ['Morning', 'Focus on'],
    pickScriptFile: async () => '/Users/you/scripts/clean-docker.sh',
    scriptFile: async (path) => { if (path.endsWith('.zip')) throw new Error('archive.zip is a program, not a script'); return { path, content: '#!/bin/bash\ndocker system prune -f\necho "Done"\n', truncated: false }; },
    droppedPath: (f) => '/Users/you/scripts/' + f.name,
    pickActionFolder: async () => '/Users/you/project',
    app: async () => ({ version: '0.1.0', platform: 'darwin', computer: 'Mac' }),
    agent: async () => agent,
    agentAction: async (a) => { agent = { ...agent, state: a === 'stop' ? 'stopped' : 'running' }; subs.agent.forEach((f) => f(agent)); return agent; },
    runSetup: async () => { for (const s of steps) { await sleep(60); subs.step.forEach((f) => f(s)); } return steps; },
    resetServe: async () => steps,
    onSetupStep: on('step'),
    pairLink: async () => ({ url: 'rift://pair?host=laptop&code=x', host: 'laptop.tail1234.ts.net', qrSvg: qr }),
    tailscaleQr: async () => qr,
    devices: async () => devices,
    revoke: async () => undefined,
    connections: async () => conns,
    streams: async () => ({ source: { kind: 'device', device: 'Pixel 9', width: 1080, height: 2400 }, tailscaleIp: '100.64.1.2', peers: fresh ? [] : [{ connId: 'c1', peerId: 'p', deviceName: 'Pixel 9', state: 'connected', framesSent: (frames += 45), bytesSent: 1e6, rttMs: 41, local: '100.64.1.2:50123', remote: '100.70.3.4:41000' }] }),
    previewCheck: async (t, boot) => { await sleep(1500); return t === 'android' && !boot ? { ok: false, target: t, frames: 0, keyframes: 0, rtpPackets: 0, kb: 0, device: 'Pixel 9 API 36', code: 'not-booted', error: 'Pixel 9 API 36 is not running. Start it to run the check.' } : { ok: true, target: t, device: t === 'ios' ? 'iPhone 17 Pro' : 'Pixel 9 API 36', frames: 140, keyframes: 3, rtpPackets: 900, kb: 2100, width: 1080, height: 2400, startMs: 1800, at: Date.now() }; },
    lastPreviewChecks: async () => preview,
    readLog: async () => '[rift] agent 0.1.5 listening on 127.0.0.1:7878\n[stream] peer 1a2b3c4d connected\n[rpc] session.send: failed to start\n',
    onLogLines: on('logs'),
    openLogFolder: async () => undefined,
    diagnostics: async () => 'Rift diagnostics',
    copy: async () => undefined,
    openExternal: async (u) => console.log('open', u),
    openTailscale: async () => true,
    settings: async () => ({ launchAtLogin: true, previewMode: 'both' }),
    setSettings: async (s) => ({ launchAtLogin: true, previewMode: 'both', ...s }),
    update: async () => ({ state: 'disabled', reason: 'Development build' }),
    checkForUpdates: async () => ({ state: 'none' }),
    installUpdate: async () => undefined,
    onUpdate: on('update'),
    onAgent: on('agent'),
    onNavigate: on('nav'),
  };
  const view = new URLSearchParams(location.search).get('view');
  if (view) setTimeout(() => subs.nav.forEach((f) => f(view)), 300);
})();
