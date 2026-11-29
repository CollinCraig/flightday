const { spawnSync } = require('node:child_process');
const path = require('node:path');

const dashboard = [
  'briefing', 'demo-polish', 'demo-wake-path', 'house-check', 'hub-nowcast',
  'onboarding', 'part107', 'polish', 'rain-nowcast', 'rename', 'roborock', 'roles',
  'sleep-schedule', 'time-format', 'wake', 'weather-link', 'weather-source',
];
// Historical suites that need private inputs or older UI and transport behavior.
const legacy = ['alarm', 'climate', 'ha-client', 'house-roles', 'parity', 'smart-comfort'];
const suites = process.argv.includes('--legacy') ? legacy : dashboard;

for (const suite of suites) {
  const result = spawnSync(process.execPath, [path.join(__dirname, `test-${suite}.cjs`)], {
    cwd: path.resolve(__dirname, '../..'),
    env: { ...process.env, TZ: 'America/New_York' },
    stdio: 'inherit',
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exitCode = 1;
}
