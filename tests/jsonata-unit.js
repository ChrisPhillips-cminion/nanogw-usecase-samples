#!/usr/bin/env node
// Run every tests/jsonata/*.js suite. Usage: node jsonata-unit.js [suite ...]
const fs = require('fs');
const path = require('path');
const U = require('./unit-lib');

(async () => {
  const dir = path.join(__dirname, 'jsonata');
  const want = process.argv.slice(2);
  const files = fs.readdirSync(dir).filter((f) => f.endsWith('.js')).sort()
    .filter((f) => want.length === 0 || want.includes(f.replace(/\.js$/, '')));
  for (const f of files) await require(path.join(dir, f))(U);
  console.log(`\nJSONata unit tests: ${U.T.passed} passed, ${U.T.failed} failed`);
  process.exit(U.T.failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
