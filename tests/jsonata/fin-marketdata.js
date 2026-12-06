const P = 'fin-marketdata';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);
  const sym = (s) => ({ pathParams: { symbol: s } });
  const hdr = (h) => ({ messages: { request: { headers: h } } });

  // ---- symbol guard ---------------------------------------------------------------------
  const g = U.expr(P, 'guard-symbol');
  U.eq('AAPL passes', await U.evaluate(g, sym('AAPL')), false);
  U.eq('a single letter passes', await U.evaluate(g, sym('F')), false);
  U.eq('five letters pass', await U.evaluate(g, sym('GOOGL')), false);
  U.eq('six letters trip', await U.evaluate(g, sym('GOOGLE')), true);
  U.eq('lower case trips', await U.evaluate(g, sym('aapl')), true);
  U.eq('mixed case trips', await U.evaluate(g, sym('Aapl')), true);
  U.eq('a share class with a dot passes', await U.evaluate(g, sym('BRK.B')), false);
  U.eq('an injection attempt is too long', await U.evaluate(g, sym("A'; DROP")), true);

  // ---- weight -----------------------------------------------------------------------------
  const full = U.expr(P, 'switch-weight');
  const depth = (d) => ({ messages: { request: { query: d ? { depth: d } : {} } } });
  U.eq('depth=full selects the heavy case', await U.evaluate(full, depth('full')), true);
  U.eq('depth=top does not', await U.evaluate(full, depth('top')), false);
  U.eq('no depth does not', await U.evaluate(full, depth(undefined)), false);
  U.eq('full costs 5', U.resource(P, 'set-weight-full').spec.messageHeader.value, '5');
  U.eq('top costs 1', U.resource(P, 'set-weight-top').spec.messageHeader.value, '1');
  U.eq('the weight is a header on the request',
    U.resource(P, 'set-weight-top').spec.messageHeader.messageName, 'request');

  // ---- allowance ----------------------------------------------------------------------------
  const def = U.resource(P, 'feed-allowance-def').spec;
  U.eq('5 units a minute', [def.max, def.intervalLen, def.intervalUnit], [5, 1, 'minute']);
  const ext = def.extensions['dp-nano-gateway'].spec;
  U.eq('weight 5 is the integer 5', await U.evaluate(ext.weightExpr, hdr({ 'X-Request-Weight': '5' })), 5);
  U.eq('weight 1 is the integer 1', await U.evaluate(ext.weightExpr, hdr({ 'X-Request-Weight': '1' })), 1);
  const ctx = (c, s) => ({ telemetry: { client_id: c }, pathParams: { symbol: s } });
  U.eq('the allowance is per client and symbol', await U.evaluate(ext.dynamicValue, ctx('app-1', 'AAPL')), 'app-1|AAPL');
  U.eq('another symbol is another allowance', (await U.evaluate(ext.dynamicValue, ctx('app-1', 'MSFT'))) !== 'app-1|AAPL', true);
  U.eq('another client is another allowance', (await U.evaluate(ext.dynamicValue, ctx('app-2', 'AAPL'))) !== 'app-1|AAPL', true);
  U.eq('the allowance sits inside the cache, so a cache hit costs nothing',
    U.resource(P, 'cache-price').spec.execute[0].$ref, 'fin-marketdata:fin-marketdata-feed-allowance:1.0.0');

  // ---- cache keys ------------------------------------------------------------------------------
  const k = U.resource(P, 'cache-price').spec.inputs[0].custom.expression;
  const key = (c, s, w) => U.evaluate(k, { telemetry: { client_id: c }, pathParams: { symbol: s }, messages: { request: { headers: { 'X-Request-Weight': w } } } });
  const base = await key('app-1', 'AAPL', '1');
  U.eq('the price cache key is client|symbol|weight', base, 'app-1|AAPL|1');
  U.eq('full depth is a different entry from top', (await key('app-1', 'AAPL', '5')) !== base, true);
  U.eq('the price cache lasts 5 seconds', U.resource(P, 'cache-price').spec.expire.static.seconds, 5);
  const fk = U.resource(P, 'cache-conversion').spec.inputs[0].custom.expression;
  const fxKey = (c, f, t, a) => U.evaluate(fk, { telemetry: { client_id: c }, messages: { request: { body: { from: f, to: t, amount: a } } } });
  const fb = await fxKey('app-1', 'GBP', 'EUR', 100);
  U.eq('the FX cache key is client|from|to|amount', fb, 'app-1|GBP|EUR|100');
  U.eq('another pair is another key', (await fxKey('app-1', 'EUR', 'GBP', 100)) !== fb, true);
  U.eq('another amount is another key', (await fxKey('app-1', 'GBP', 'EUR', 101)) !== fb, true);
  U.eq('the FX cache lasts 30 seconds', U.resource(P, 'cache-conversion').spec.expire.static.seconds, 30);

  // ---- feed selection ------------------------------------------------------------------------------
  const pd = U.expr(P, 'primary-switch');
  U.eq('primary-down breaks the primary', await U.evaluate(pd, hdr({ 'X-Test-Feed': 'primary-down' })), true);
  U.eq('both-down breaks the primary too', await U.evaluate(pd, hdr({ 'X-Test-Feed': 'both-down' })), true);
  U.eq('no hook leaves the primary alone', await U.evaluate(pd, hdr({ 'X-Test-Feed': 'x' })), false);
  const sd = U.expr(P, 'secondary-switch');
  U.eq('both-down breaks the secondary', await U.evaluate(sd, hdr({ 'X-Test-Feed': 'both-down' })), true);
  U.eq('primary-down leaves the secondary alone', await U.evaluate(sd, hdr({ 'X-Test-Feed': 'primary-down' })), false);
  U.eq('the primary URL names the feed and the symbol', await U.evaluate(U.expr(P, 'primary-live'), sym('AAPL')),
    'http://echo.pi-sample.svc.cluster.local/echo?feed=primary&symbol=AAPL');
  U.eq('the secondary is on the other service', await U.evaluate(U.expr(P, 'secondary-live'), sym('AAPL')),
    'http://echo2.pi-sample.svc.cluster.local/echo?feed=secondary&symbol=AAPL');
  const cb = U.resource(P, 'primary-breaker').spec;
  U.eq('the breaker opens after 3 failures in 30 seconds and recovers after 10',
    [cb.breakConditions.reportedFailures.failureCount, cb.breakConditions.reportedFailures.failureDuration, cb.recoveryDuration], [3, 30, 10]);
  const or = U.resource(P, 'feed-failover').spec.options;
  U.eq('the failover has two options, primary first',
    [or.length, or[0][0].$ref.includes('primary-breaker'), or[1][0].$ref.includes('secondary-switch')], [2, true, true]);

  // ---- responses -----------------------------------------------------------------------------------------
  const p = await U.evaluate(U.expr(P, 'price-response'), {
    gtid: 's-1', vars: { feed: 'primary' }, pathParams: { symbol: 'AAPL' },
    messages: { request: { headers: { 'X-Request-Weight': '5' } } } });
  U.eq('price response', p, { symbol: 'AAPL', weight: 5, feed: 'primary', snapshotId: 's-1' });
  const c = await U.evaluate(U.expr(P, 'conversion-response'), {
    messages: { request: { headers: { 'X-Fx-Rate': '1.164557', 'X-Fx-Converted': '116.46' }, body: { from: 'GBP', to: 'EUR', amount: 100 } } } });
  U.eq('conversion response', c, { from: 'GBP', to: 'EUR', amount: 100, rate: 1.164557, converted: 116.46 });
  const unsup = U.expr(P, 'guard-currency');
  U.eq('an unsupported pair trips', await U.evaluate(unsup, hdr({ 'X-Fx-Supported': 'false' })), true);
  U.eq('a supported pair passes', await U.evaluate(unsup, hdr({ 'X-Fx-Supported': 'true' })), false);
  U.eq('a missing flag trips (fails closed)', await U.evaluate(unsup, hdr({})), true);
};
