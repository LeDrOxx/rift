import { defineConfig } from 'vitest/config';

const shared = { testTimeout: 30_000, pool: 'forks' as const };
const browser = 'test/browser.test.ts';

// The real Chrome test runs after the others: sharing a small CI machine with them, Chrome took
// 18 s to over 30 s for what takes a few seconds alone.
export default defineConfig({
  test: {
    projects: [
      { test: { ...shared, name: 'agent', include: ['test/**/*.test.ts'], exclude: [browser], sequence: { groupOrder: 0 } } },
      { test: { ...shared, name: 'browser', include: [browser], sequence: { groupOrder: 1 } } },
    ],
  },
});
