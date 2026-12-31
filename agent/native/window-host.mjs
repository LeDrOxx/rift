// Runs a script inside a Terminal window, between the window and the script (see src/windowRun.ts):
//
//   node window-host.mjs <socket> <program> [args…]
//
// The script gets a terminal of its own. What it prints goes to the window and to Rift; what is typed
// in the window, or sent by Rift, goes to the script. If Rift goes away, the window just carries on.
// Messages on the socket are JSON lines: {out}, {hidden} and {waiting} (see tty-wait.mjs) to Rift,
// {in} from Rift.
import { execFile } from 'node:child_process';
import { connect } from 'node:net';
import pty from 'node-pty';
import { waitsForTyping } from './tty-wait.mjs';

const [socketPath, file, ...args] = process.argv.slice(2);
const { stdin, stdout } = process;
/** Output Rift hasn't taken yet is dropped past this, so a stuck agent can't fill the memory. */
const MAX_WAITING = 4 * 1024 * 1024;

const size = () => ({ cols: stdout.columns || 80, rows: stdout.rows || 24 });
const job = pty.spawn(file, args, { name: process.env.TERM || 'xterm-256color', cwd: process.cwd(), env: process.env, ...size() });

const rift = connect(socketPath);
let gone = false;
const tell = (m) => {
  if (!gone && rift.writableLength < MAX_WAITING) rift.write(JSON.stringify(m) + '\n');
};
rift.on('error', () => (gone = true));
rift.on('close', () => (gone = true));
let buf = '';
rift.setEncoding('utf8');
rift.on('data', (d) => {
  buf += d;
  for (let nl; (nl = buf.indexOf('\n')) >= 0; buf = buf.slice(nl + 1)) {
    try {
      const m = JSON.parse(buf.slice(0, nl));
      if (typeof m.in === 'string') type(m.in);
    } catch {
      /* not ours */
    }
  }
});

/** A password prompt reads whole lines with echo off. Editors and menus turn echo off too, but read key by key. */
let hidden = false;
let checking = false;
function checkHidden() {
  if (checking || gone) return;
  checking = true;
  execFile('/bin/stty', ['-a', '-f', job._pty], { timeout: 2000 }, (err, text) => {
    checking = false;
    if (err) return;
    const now = /\s-echo\s/.test(text) && !/\s-icanon\s/.test(text);
    if (now !== hidden) tell({ hidden: (hidden = now) });
  });
}

/**
 * Whether it waits for someone to type. Looked at once it goes quiet, then less and less often: it may
 * start to wait later without printing anything.
 */
const LOOKS = [400, 2000, 5000, 15_000, 60_000];
let turn = 0;
let timer;
function look(n = 0) {
  clearTimeout(timer);
  const mine = ++turn;
  timer = setTimeout(async () => {
    if (gone) return;
    const now = await waitsForTyping(job._pty).catch(() => null);
    // It printed something, or was answered, in the meantime.
    if (mine !== turn) return;
    // null, can't tell: Rift goes by the text.
    tell({ waiting: now });
    look(Math.min(n + 1, LOOKS.length - 1));
  }, LOOKS[n]);
}

function type(text) {
  job.write(text);
  // Enter and Ctrl-C are answers. Until then it still waits, also while the letters show up.
  if (!/[\r\n\x03\x04]/.test(text)) return;
  tell({ waiting: false });
  look();
}

let quiet;
let last = 0;
job.onData((d) => {
  last = Date.now();
  stdout.write(d);
  tell({ out: d });
  // Once it stops printing it may be waiting for an answer.
  clearTimeout(quiet);
  quiet = setTimeout(checkHidden, 120);
  look();
});

if (stdin.isTTY) stdin.setRawMode(true);
stdin.setEncoding('utf8');
stdin.on('data', type);
stdin.on('error', () => undefined);
stdout.on('resize', () => {
  const { cols, rows } = size();
  try {
    job.resize(cols, rows);
  } catch {
    /* over already */
  }
});

job.onExit(({ exitCode, signal }) => {
  clearTimeout(quiet);
  clearTimeout(timer);
  turn++;
  const done = () => {
    if (stdin.isTTY) stdin.setRawMode(false);
    process.exit(signal ? 128 + signal : exitCode);
  };
  // The last output can arrive just after the exit.
  const wait = setInterval(() => {
    if (Date.now() - last < 50) return;
    clearInterval(wait);
    if (gone) return done();
    rift.end(done);
    setTimeout(done, 1000);
  }, 20);
});
