// Run the offline public dashboard suites. Run with --integration to include the
// integration-track suites that also exercise house provisioning and hardware UI.
const { spawnSync } = require('node:child_process');
const path = require('node:path');

const suites = [
  'briefing', 'demo-polish', 'demo-wake-path', 'house-check', 'hub-nowcast',
  'part107', 'polish', 'rain-nowcast', 'rename', 'roborock', 'roles',
  'sleep-schedule', 'time-format', 'wake', 'weather-link', 'weather-source',
];
if (process.argv.includes('--integration')) {
  suites.push('climate', 'ha-client', 'onboarding', 'parity', 'smart-comfort');
}

for (const suite of suites) {
  const result = spawnSync(process.execPath, [path.join(__dirname, `test-${suite}.cjs`)], {
    cwd: path.resolve(__dirname, '../..'),
    env: { ...process.env, TZ: 'America/New_York' },
    stdio: 'inherit',
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exitCode = 1;
}
