#!/usr/bin/env node
// Static check of every JSONata expression in every sample project.
// Usage: node check-jsonata.js [project ...]
const fs = require('fs');
const path = require('path');
const YAML = require('yaml');
const { check } = require('./jsonata-subset');
const { expressions } = require('./extract');

const root = path.resolve(__dirname, '..');
const wanted = process.argv.slice(2);
const projects = fs.readdirSync(root, { withFileTypes: true })
  .filter((d) => d.isDirectory() && fs.existsSync(path.join(root, d.name, `${d.name}.yml`)))
  .map((d) => d.name)
  .filter((n) => wanted.length === 0 || wanted.includes(n));

let total = 0; let errors = 0; let warnings = 0;
for (const proj of projects) {
  const dir = path.join(root, proj);
  const files = fs.readdirSync(dir).filter((f) => f.endsWith('.yml') && !f.endsWith('-spec.yml'));
  let n = 0;
  for (const f of files) {
    let doc;
    try { doc = YAML.parse(fs.readFileSync(path.join(dir, f), 'utf8')); } catch (e) { console.log(`ERROR ${proj}/${f}: not valid YAML: ${e.message}`); errors++; continue; }
    for (const e of expressions(doc)) {
      n++; total++;
      if (e.kind === 'literal-with-dollar') {
        console.log(`WARN  ${proj}/${f} ${e.where}: Set has no valueType: jsonata, so "${e.expr}" is literal text`);
        warnings++; continue;
      }
      let problems = check(e.expr);
      // Remove/Redact capture paths start at the root `$`; that is a path, not a variable binding.
      if (e.kind === 'path') problems = problems.filter((m) => !m.startsWith('variable $ used'));
      for (const p of problems) { console.log(`ERROR ${proj}/${f} ${e.where}: ${p}\n        ${e.expr.replace(/\n/g, ' ').slice(0, 160)}`); errors++; }
    }
  }
  console.log(`${proj}: ${n} JSONata expressions checked`);
}
console.log(`\n${total} expressions, ${errors} errors, ${warnings} warnings`);
process.exit(errors ? 1 : 0);
