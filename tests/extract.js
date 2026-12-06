// Pull every JSONata expression out of one Nano Gateway resource.
function expressions(doc) {
  const out = [];
  const s = doc.spec || {};
  const add = (where, expr, kind) => { if (typeof expr === 'string') out.push({ where, expr, kind: kind || 'expr' }); };
  switch (doc.kind) {
    case 'Set': {
      const jsonata = s.valueType === 'jsonata';
      const vals = [
        ['messageBody.value', s.messageBody && s.messageBody.value],
        ['variable.value', s.variable && s.variable.value],
        ['messageHeader.value', s.messageHeader && s.messageHeader.value],
        ['messageMethod.method', s.messageMethod && s.messageMethod.method],
        ['messageUri.path', s.messageUri && s.messageUri.path],
      ];
      for (const [w, v] of vals) {
        if (typeof v !== 'string') continue;
        if (jsonata) add(w, v);
        else if (/\$[a-zA-Z]/.test(v)) out.push({ where: w, expr: v, kind: 'literal-with-dollar' });
      }
      break;
    }
    case 'If': add('condition', s.condition); break;
    case 'Switch': (s.cases || []).forEach((c, i) => add(`cases[${i}].condition`, c.condition)); break;
    case 'Invoke': {
      const t = s.endpoint && s.endpoint.http && s.endpoint.http.target;
      if (t && t.urlType === 'jsonata') add('target.url', t.url);
      break;
    }
    case 'Cache': (s.inputs || []).forEach((i, n) => i.custom && add(`inputs[${n}]`, i.custom.expression)); break;
    case 'RateLimitDef':
    case 'CountLimitDef': {
      const e = s.extensions && s.extensions['dp-nano-gateway'] && s.extensions['dp-nano-gateway'].spec;
      if (e) for (const k of Object.keys(e)) if (typeof e[k] === 'string' && ['dynamicValue', 'weightExpr'].includes(k)) add(k, e[k]);
      break;
    }
    case 'SetAuthorization': {
      const j = s.basic && (s.basic.jsonata || s.basic.static);
      if (j) { add('basic.username', j.username); add('basic.password', j.password); }
      break;
    }
    case 'Throw': {
      const c = s.error && s.error.CustomError;
      if (c && c.messageType === 'jsonata') add('error.message', c.message);
      break;
    }
    case 'Redact':
    case 'Remove': {
      const caps = s.message && s.message.body && s.message.body.captures && s.message.body.captures.jsonata;
      (caps || []).forEach((c, i) => add(`captures[${i}]`, c, 'path'));
      break;
    }
    default: break;
  }
  return out;
}


module.exports = { expressions };
