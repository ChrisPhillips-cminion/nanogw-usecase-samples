const P = 'bank-cardfraud';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);
  const hdr = (h) => ({ messages: { request: { headers: h } } });

  // ---- guards ---------------------------------------------------------------------
  const pan = U.expr(P, 'guard-pan');
  U.eq('a failed checksum trips', await U.evaluate(pan, hdr({ 'X-Pan-Valid': 'false' })), true);
  U.eq('a passed checksum does not', await U.evaluate(pan, hdr({ 'X-Pan-Valid': 'true' })), false);
  U.eq('a missing flag trips (fails closed)', await U.evaluate(pan, hdr({})), true);

  const expired = U.expr(P, 'guard-expired');
  U.eq('expired trips', await U.evaluate(expired, hdr({ 'X-Card-Expiry-Status': 'expired' })), true);
  U.eq('ok does not', await U.evaluate(expired, hdr({ 'X-Card-Expiry-Status': 'ok' })), false);
  const bad = U.expr(P, 'guard-expiry-invalid');
  U.eq('invalid trips', await U.evaluate(bad, hdr({ 'X-Card-Expiry-Status': 'invalid' })), true);
  U.eq('ok does not trip the invalid guard', await U.evaluate(bad, hdr({ 'X-Card-Expiry-Status': 'ok' })), false);

  const risk = U.expr(P, 'guard-risk');
  U.eq('high risk trips', await U.evaluate(risk, hdr({ 'X-Risk-Band': 'high' })), true);
  U.eq('medium does not', await U.evaluate(risk, hdr({ 'X-Risk-Band': 'medium' })), false);
  U.eq('low does not', await U.evaluate(risk, hdr({ 'X-Risk-Band': 'low' })), false);

  // ---- weighted allowance -----------------------------------------------------------
  const def = U.resource(P, 'card-allowance-def').spec;
  U.eq('the allowance is 6 a minute', [def.max, def.intervalUnit, def.intervalLen], [6, 'minute', 1]);
  const ext = def.extensions['dp-nano-gateway'].spec;
  const w = (v) => U.evaluate(ext.weightExpr, hdr({ 'X-Risk-Weight': v }));
  U.eq('weight 1 is the number 1', await w('1'), 1);
  U.eq('weight 3 is the number 3', await w('3'), 3);
  U.eq('weight is an integer (the gateway returns 500 for a non-integer)', Number.isInteger(await w('5')), true);
  U.eq('the allowance key is BIN then last four',
    await U.evaluate(ext.dynamicValue, hdr({ 'X-Pan-Bin': '411111', 'X-Pan-Last4': '1111' })), '4111111111');
  U.eq('the key contains no full card number', (await U.evaluate(ext.dynamicValue, hdr({ 'X-Pan-Bin': '411111', 'X-Pan-Last4': '1111' }))).length, 10);

  // ---- engine switch ------------------------------------------------------------------
  const sw = (h) => hdr(h);
  const flakyCond = U.expr(P, 'engine-switch', 0);
  const downCond = U.expr(P, 'engine-switch', 1);
  U.eq('X-Test-Engine: flaky picks the flaky engine', await U.evaluate(flakyCond, sw({ 'X-Test-Engine': 'flaky' })), true);
  U.eq('flaky is not down', await U.evaluate(downCond, sw({ 'X-Test-Engine': 'flaky' })), false);
  U.eq('X-Test-Engine: down picks the dead engine', await U.evaluate(downCond, sw({ 'X-Test-Engine': 'down' })), true);
  U.eq('no header: not flaky', await U.evaluate(flakyCond, sw({}), { allowUndefined: true }) === true, false);
  U.eq('no header: not down', await U.evaluate(downCond, sw({}), { allowUndefined: true }) === true, false);
  U.eq('an unknown value falls through to the live engine',
    (await U.evaluate(flakyCond, sw({ 'X-Test-Engine': 'x' }))) || (await U.evaluate(downCond, sw({ 'X-Test-Engine': 'x' }))), false);
  U.eq('the flaky engine uses the gateway transaction id as its key',
    await U.evaluate(U.expr(P, 'engine-flaky'), { gtid: 'g-7' }),
    'http://echo.pi-sample.svc.cluster.local/flaky?fail=1&key=g-7');

  // ---- stand-in ---------------------------------------------------------------------------
  const small = U.expr(P, 'stand-in-switch');
  const amt = (a) => ({ messages: { request: { body: { amount: a } } } });
  U.eq('30 is within stand-in', await U.evaluate(small, amt(30)), true);
  U.eq('30.01 is not', await U.evaluate(small, amt(30.01)), false);
  U.eq('5 is within stand-in', await U.evaluate(small, amt(5)), true);
  U.eq('1000 is not', await U.evaluate(small, amt(1000)), false);

  // ---- redaction paths -----------------------------------------------------------------------
  U.eq('the security code is removed', U.resource(P, 'remove-cvv').spec.message.body.captures.jsonata, ['$.card.cvv']);
  U.eq('the card number is redacted', U.resource(P, 'redact-pan').spec.message.body.captures.jsonata, ['$.card.pan']);
  U.eq('Remove runs before the engine call and Redact too',
    ['Remove', 'Redact'], [U.resource(P, 'remove-cvv').kind, U.resource(P, 'redact-pan').kind]);

  // ---- responses ---------------------------------------------------------------------------------
  const ctx = {
    gtid: 'a-1',
    messages: {
      request: {
        headers: { 'X-Risk-Band': 'medium', 'X-Risk-Score': '3', 'X-Pan-Bin': '411111', 'X-Pan-Last4': '1111' },
        body: { amount: 600, currency: 'GBP', card: { pan: '*****' } },
      },
      core: { body: { path: '/echo', body: { card: { pan: '*****' }, amount: 600 } } },
    },
  };
  const r = await U.evaluate(U.expr(P, 'approved-response'), ctx);
  U.eq('approved: decision and mode', [r.decision, r.mode], ['APPROVED', 'ONLINE']);
  U.eq('approved: id is the gateway transaction id', r.authorisationId, 'a-1');
  U.eq('approved: risk band and numeric score', [r.riskBand, r.riskScore], ['medium', 3]);
  U.eq('approved: card shows BIN and last four only', r.card, { bin: '411111', last4: '1111' });
  U.eq('approved: the engine saw a redacted number', r.upstream.panSeen, '*****');
  U.eq('approved: the engine saw no security code', r.upstream.cvvSeen, false);
  U.eq('approved: the response holds no card number', JSON.stringify(r).includes('4111111111111111'), false);
  ctx.messages.core.body.body.card.cvv = '123';
  U.eq('approved: would report cvvSeen true if a code leaked',
    (await U.evaluate(U.expr(P, 'approved-response'), ctx)).upstream.cvvSeen, true);
  const flaky = { gtid: 'a-2', messages: { request: ctx.messages.request, core: { body: { instance: 'echo-1', call: 2, outcome: 'success' } } } };
  const f = await U.evaluate(U.expr(P, 'approved-response'), flaky);
  U.eq('approved after a retry: carries the engine call count', f.upstream.engineCall, 2);
  U.eq('approved after a retry: has no panSeen', 'panSeen' in f.upstream, false);

  const s = await U.evaluate(U.expr(P, 'stand-in-response'), ctx);
  U.eq('stand-in: decision and mode', [s.decision, s.mode], ['APPROVED', 'STAND_IN']);
  U.eq('stand-in: has no upstream block', 'upstream' in s, false);
};
