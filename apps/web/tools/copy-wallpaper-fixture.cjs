const fs = require('node:fs');
const path = require('node:path');

const source = path.resolve(__dirname, '../../../fixtures/wallpaper');
const dest = path.resolve(__dirname, '../fixtures/wallpaper');
fs.mkdirSync(dest, { recursive: true });
for (const name of ['stars-hyg-v4-mag5.json', 'LICENSE-DATA', 'NOTICE', 'PROVENANCE.md']) {
  fs.copyFileSync(path.join(source, name), path.join(dest, name));
}
