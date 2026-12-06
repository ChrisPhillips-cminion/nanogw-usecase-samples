// Evaluate the JSONata expressions that are deployed in the sample policies,
// against a mock of the gateway's context functions ($body, $header, ...).
//
// Standard JSONata is a superset of the Nano Gateway subset, so a passing test
// shows the logic is right, not that the gateway will accept it - that is what
// check-jsonata.js is for. One difference matters: on the gateway an
// expression whose whole result selects nothing fails the request with a 500.
// evaluate() therefore throws when the result is undefined.
const fs = require('fs');
const path = require('path');
const YAML = require('yaml');
const jsonata = require('jsonata');
const { expressions } = require('./extract');

const root = path.resolve(__dirname, '..');
const T = { passed: 0, failed: 0 };

function resource(project, suffix) {
  const file = path.join(root, project, `${project}-${suffix}.yml`);
  return YAML.parse(fs.readFileSync(file, 'utf8'));
}

// The (only or n-th) expression in a policy.
function expr(project, suffix, n) {
  const list = expressions(resource(project, suffix));
  if (!list.length) throw new Error(`${project}-${suffix} has no JSONata expression`);
  return list[n || 0].expr;
}

// ctx = { messages: {name: {headers, body, query, path}}, vars, telemetry, gtid, pathParams }
async function evaluate(expression, ctx, opts) {
  const c = ctx || {};
  const msgs = c.messages || {};
  const lc = (o) => { const r = {}; for (const k of Object.keys(o || {})) r[k.toLowerCase()] = o[k]; return r; };
  const e = jsonata(expression);
  e.registerFunction('body', (n) => (msgs[n] || {}).body);
  e.registerFunction('header', (n, h) => lc((msgs[n] || {}).headers)[String(h).toLowerCase()]);
  e.registerFunction('queryParameter', (n, q) => ((msgs[n] || {}).query || {})[q]);
  e.registerFunction('pathParameter', (p) => (c.pathParams || {})[p]);
  e.registerFunction('gtid', () => c.gtid || 'GTID-0000');
  e.registerFunction('telemetry', (k) => (c.telemetry || {})[k]);
  e.registerFunction('variable', (k) => (c.vars || {})[k]);
  const out = await e.evaluate({});
  if (out === undefined && !(opts && opts.allowUndefined)) throw new Error('expression selected nothing (the gateway would return 500)');
  return out;
}

function same(a, b) { return JSON.stringify(a) === JSON.stringify(b); }

function eq(label, got, want) {
  if (same(got, want)) { T.passed++; console.log(`  ok    ${label}`); }
  else { T.failed++; console.log(`  FAIL  ${label}\n          got:  ${JSON.stringify(got)}\n          want: ${JSON.stringify(want)}`); }
}

async function throws(label, p) {
  try { await p; T.failed++; console.log(`  FAIL  ${label}\n          expected an error`); }
  catch (e) { T.passed++; console.log(`  ok    ${label}`); }
}

function suite(name) { console.log(`== ${name}`); }

module.exports = { expr, evaluate, eq, throws, suite, resource, T };
