#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');

const source = path.resolve(__dirname, '../../../fixtures/demo-house');
const dest = path.resolve(__dirname, '../fixtures/demo-house');
fs.accessSync(path.join(source, 'manifest.json'));
fs.rmSync(dest, { recursive: true, force: true });
fs.cpSync(source, dest, {
  recursive: true,
  filter: file => path.relative(source, file) !== 'stage-a-export',
});
require('./copy-wallpaper-fixture.cjs');
