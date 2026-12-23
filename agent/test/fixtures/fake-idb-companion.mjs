#!/usr/bin/env node
// Stand-in for idb_companion in idbSource.test.ts. Like the real one with a stuck video stream, it
// ignores SIGTERM. FAKE_IDB_MODE: silent (no video) | video | no-socket | no-describe | exit.
// FAKE_IDB_PIDS: file that gets one line per started process.
import { appendFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const mode = process.env.FAKE_IDB_MODE;
process.on('SIGTERM', () => {
  if (process.env.FAKE_IDB_POLITE) process.exit(0);
});
appendFileSync(process.env.FAKE_IDB_PIDS, `${process.pid}\n`);
if (mode === 'exit') process.exit(3);
setInterval(() => {}, 1000);
setTimeout(() => process.exit(9), 60_000).unref(); // never outlive a broken test run for long

if (mode !== 'no-socket') {
  const require = createRequire(import.meta.url);
  const grpc = require('@grpc/grpc-js');
  const loader = require('@grpc/proto-loader');
  const proto = fileURLToPath(new URL('../../vendor/idb/idb.proto', import.meta.url));
  const { idb } = grpc.loadPackageDefinition(loader.loadSync(proto, { keepCase: true, longs: Number, enums: String, defaults: true, oneofs: true }));
  const server = new grpc.Server();
  server.addService(idb.CompanionService.service, {
    describe: (_call, cb) => {
      if (mode !== 'no-describe') cb(null, { target_description: { screen_dimensions: { width: 100, height: 200, width_points: 50, height_points: 100 } } });
    },
    video_stream: (call) => {
      call.on('data', () => {});
      call.on('error', () => {});
      if (mode !== 'video') return;
      const t = setInterval(() => call.write({ payload: { data: Buffer.from([0, 0, 0, 1, 0x65, 1, 2, 3]) } }), 20);
      call.on('cancelled', () => clearInterval(t));
    },
  });
  const sock = process.argv[process.argv.indexOf('--grpc-domain-sock') + 1];
  server.bindAsync(`unix://${sock}`, grpc.ServerCredentials.createInsecure(), (e) => e && process.exit(4));
}
