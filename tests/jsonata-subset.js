// What the DataPower Nano Gateway accepts from JSONata, as learnt on a live
// gateway. A construct outside this list passes `apic lint` and publishes, then
// stops the WHOLE API from starting, so check it before you publish.
const jsonata = require('jsonata');

// Documented on the "Built-in JSONata functions supported" page.
const DOCUMENTED = [
  'string', 'length', 'uppercase', 'lowercase', 'contains', 'base64encode',
  'base64decode', 'number', 'floor', 'random', 'boolean', 'not', 'exists',
  'error', 'body', 'bodyType', 'gtid', 'header', 'headers', 'httpMethod',
  'path', 'pathParameter', 'pathParameters', 'queryParameter',
  'queryParameters', 'relativeUrl', 'statusCode', 'statusMessage',
  'requestProperty', 'tid', 'variable', 'telemetry',
];
// Worked on a live gateway but are not on that page.
const OBSERVED = ['substring', 'substringBefore', 'substringAfter', 'min', 'max'];
const FUNCTIONS = new Set(DOCUMENTED.concat(OBSERVED));

const BINARY_OK = new Set(['+', '-', '*', '/', '=', '!=', '<', '>', '<=', '>=', 'and', 'or', '&']);
const NODE_BAD = {
  condition: 'a ternary (a ? b : c) is not supported; use an If or Switch policy',
  lambda: 'lambdas are not supported',
  transform: 'the transform operator is not supported',
  regex: 'regular expressions are not supported',
  parent: 'the parent operator is not supported',
  sort: 'the order-by operator is not supported',
  wildcard: 'wildcards are not supported',
  descendant: 'the descendant operator is not supported',
  partial: 'partial application is not supported',
};

function walk(node, fn, parentIsProcedure) {
  if (Array.isArray(node)) { node.forEach((n) => walk(n, fn)); return; }
  if (!node || typeof node !== 'object') return;
  if (node.type) fn(node);
  for (const k of Object.keys(node)) {
    if (k === 'position') continue;
    walk(node[k], fn);
  }
}

// Returns a list of problem strings (empty when the expression is acceptable).
function check(expr) {
  const problems = [];
  let ast;
  try {
    ast = jsonata(expr).ast();
  } catch (e) {
    return ['does not parse: ' + e.message];
  }
  const procedures = new Set();
  walk(ast, (n) => { if (n.type === 'function' && n.procedure) procedures.add(n.procedure); });
  walk(ast, (n) => {
    if (NODE_BAD[n.type]) problems.push(NODE_BAD[n.type]);
    if (n.type === 'binary' && !BINARY_OK.has(n.value)) problems.push(`operator "${n.value}" is not supported`);
    if (n.type === 'block' && n.expressions && n.expressions.length > 1) problems.push('multi-statement blocks ( a; b ) are not supported');
    if (n.type === 'function') {
      const name = n.procedure && n.procedure.value;
      if (!FUNCTIONS.has(name)) problems.push(`function $${name} is not on the supported list`);
    }
    if (n.type === 'variable' && !procedures.has(n)) problems.push(`variable $${n.value} used outside a function call (no variables or bindings)`);
  });
  return Array.from(new Set(problems));
}

module.exports = { check, FUNCTIONS };
