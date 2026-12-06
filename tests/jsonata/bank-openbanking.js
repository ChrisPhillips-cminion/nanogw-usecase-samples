const P = 'bank-openbanking';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);
  const hdr = (h) => ({ messages: { request: { headers: h } } });

  // ---- consent expiry guards (read the headers the Lua script sets) -------------
  for (const [suffix, status] of [['guard-expiry-invalid', 'invalid'], ['guard-expiry-past', 'past'], ['guard-expiry-too-far', 'too-far']]) {
    const e = U.expr(P, suffix);
    U.eq(`${suffix} trips on "${status}"`, await U.evaluate(e, hdr({ 'X-Consent-Expiry-Status': status })), true);
    U.eq(`${suffix} passes on "ok"`, await U.evaluate(e, hdr({ 'X-Consent-Expiry-Status': 'ok' })), false);
  }

  // ---- bearer, consent and scope guards -------------------------------------------
  U.eq('no bearer trips', await U.evaluate(U.expr(P, 'guard-bearer'), hdr({})), true);
  U.eq('a bearer passes', await U.evaluate(U.expr(P, 'guard-bearer'), hdr({ Authorization: 'Bearer x' })), false);
  U.eq('no consent id trips', await U.evaluate(U.expr(P, 'guard-consent-id'), hdr({})), true);
  U.eq('a consent id passes', await U.evaluate(U.expr(P, 'guard-consent-id'), hdr({ 'X-Consent-Id': 'c1' })), false);
  U.eq('no scope header trips the presence guard', await U.evaluate(U.expr(P, 'guard-scope-present'), hdr({})), true);

  const bal = U.expr(P, 'guard-scope-balances');
  U.eq('balances scope present passes', await U.evaluate(bal, hdr({ 'X-Consent-Scope': 'accounts,balances' })), false);
  U.eq('balances scope absent trips', await U.evaluate(bal, hdr({ 'X-Consent-Scope': 'transactions' })), true);
  const tx = U.expr(P, 'guard-scope-transactions');
  U.eq('transactions scope present passes', await U.evaluate(tx, hdr({ 'X-Consent-Scope': 'transactions' })), false);
  U.eq('transactions scope absent trips', await U.evaluate(tx, hdr({ 'X-Consent-Scope': 'balances' })), true);
  // The scope guards are only safe because the presence guard runs first:
  // $contains(undefined, ...) is undefined, not false.
  U.eq('with no scope header the scope guard selects nothing - it would not stop the call',
    await U.evaluate(bal, hdr({}), { allowUndefined: true }), undefined);

  // ---- date order -----------------------------------------------------------------
  const order = U.expr(P, 'guard-date-order');
  const q = (query) => ({ messages: { request: { query } } });
  U.eq('toDate before fromDate trips', await U.evaluate(order, q({ fromDate: '2026-03-01', toDate: '2026-02-01' })), true);
  U.eq('toDate equal to fromDate passes', await U.evaluate(order, q({ fromDate: '2026-03-01', toDate: '2026-03-01' })), false);
  U.eq('toDate after fromDate passes', await U.evaluate(order, q({ fromDate: '2026-03-01', toDate: '2026-04-01' })), false);
  U.eq('no toDate passes', await U.evaluate(order, q({ fromDate: '2026-03-01' })), false);
  U.eq('dates compare across a year boundary', await U.evaluate(order, q({ fromDate: '2026-01-01', toDate: '2025-12-31' })), true);

  // ---- unattended limit applies only without PSU-IP-Address -------------------------
  const unattended = U.expr(P, 'if-unattended');
  U.eq('no PSU-IP-Address is unattended', await U.evaluate(unattended, hdr({})), true);
  U.eq('with PSU-IP-Address is attended', await U.evaluate(unattended, hdr({ 'PSU-IP-Address': '203.0.113.9' })), false);
  U.eq('the limit is keyed on the account id',
    await U.evaluate(U.resource(P, 'unattended-limit-def').spec.extensions['dp-nano-gateway'].spec.dynamicValue,
      { pathParams: { accountId: 'ACC-9' } }), 'ACC-9');
  U.eq('the limit is 4 a day',
    [U.resource(P, 'unattended-limit-def').spec.max, U.resource(P, 'unattended-limit-def').spec.intervalUnit], [4, 'day']);

  // ---- page size --------------------------------------------------------------------
  const given = U.expr(P, 'switch-limit', 0);
  const clamp = U.expr(P, 'set-limit-clamped');
  const lim = async (v) => U.evaluate(clamp, q({ limit: v }));
  U.eq('the switch looks for a limit', await U.evaluate(given, q({ limit: '10' })), true);
  U.eq('the switch is false with no limit', await U.evaluate(given, q({})), false);
  U.eq('10 stays 10', await lim('10'), '10');
  U.eq('100 stays 100', await lim('100'), '100');
  U.eq('101 is clamped to 100', await lim('101'), '100');
  U.eq('1000 is clamped to 100', await lim('1000'), '100');
  U.eq('0 is raised to 1', await lim('0'), '1');
  U.eq('1 stays 1', await lim('1'), '1');
  U.eq('the default is 25', U.resource(P, 'set-limit-default').spec.variable.value, "'25'");

  // ---- upstream URLs ------------------------------------------------------------------
  U.eq('balances URL carries account and type',
    await U.evaluate(U.expr(P, 'invoke-balances'), { pathParams: { accountId: 'ACC-1' } }),
    'http://echo.pi-sample.svc.cluster.local/echo?accountId=ACC-1&type=balances');
  U.eq('transactions URL carries account, from date and the clamped limit',
    await U.evaluate(U.expr(P, 'invoke-transactions'), {
      pathParams: { accountId: 'ACC-1' }, vars: { limit: '100' },
      messages: { request: { query: { fromDate: '2026-01-01' } } } }),
    'http://echo.pi-sample.svc.cluster.local/echo?accountId=ACC-1&fromDate=2026-01-01&limit=100');

  // ---- cache key ----------------------------------------------------------------------
  const key = U.resource(P, 'cache-balances').spec.inputs[0].custom.expression;
  const k = (client, acct) => U.evaluate(key, { telemetry: { client_id: client }, pathParams: { accountId: acct } });
  U.eq('cache key is client|account', await k('app-1', 'ACC-1'), 'app-1|ACC-1');
  U.eq('another account is another key', (await k('app-1', 'ACC-2')) !== (await k('app-1', 'ACC-1')), true);
  U.eq('another client is another key', (await k('app-2', 'ACC-1')) !== (await k('app-1', 'ACC-1')), true);
  U.eq('the cache lives 10 seconds', U.resource(P, 'cache-balances').spec.expire.static.seconds, 10);

  // ---- responses ------------------------------------------------------------------------
  const core = { body: { path: '/echo', query: { accountId: 'ACC-1', type: 'balances', limit: '25' }, headers: { authorization: 'Bearer abc' } } };
  const b = await U.evaluate(U.expr(P, 'balances-response'), {
    pathParams: { accountId: 'ACC-1' },
    messages: { request: { headers: { 'X-Request-Id': 'REQ-1', Authorization: 'Bearer abc' } }, core } });
  U.eq('balances echo the account and the normalised request id', [b.accountId, b.requestId], ['ACC-1', 'REQ-1']);
  U.eq('balances list two balance types', b.balances.map((x) => x.type), ['closingBooked', 'interimAvailable']);
  U.eq('balances show what the account system saw', b.upstream, { path: '/echo', accountId: 'ACC-1', type: 'balances', bearerForwarded: true });

  const t = await U.evaluate(U.expr(P, 'transactions-response'), {
    pathParams: { accountId: 'ACC-1' },
    messages: { request: { query: { fromDate: '2026-01-01', toDate: '2026-02-01' }, headers: { Authorization: 'Bearer abc' } }, core } });
  U.eq('transactions report the dates and the limit the account system saw',
    [t.fromDate, t.toDate, t.limit], ['2026-01-01', '2026-02-01', 25]);
  U.eq('transactions without toDate drop the field',
    'toDate' in await U.evaluate(U.expr(P, 'transactions-response'), {
      pathParams: { accountId: 'ACC-1' },
      messages: { request: { query: { fromDate: '2026-01-01' }, headers: { Authorization: 'Bearer abc' } }, core } }), false);

  const c = await U.evaluate(U.expr(P, 'consent-response'), {
    gtid: 'g-9',
    messages: { request: { headers: { 'X-Consent-Days': '30' }, body: { permissions: ['balances'], expirationDate: '2027-01-01' } } } });
  U.eq('consent response', c, { consentId: 'g-9', status: 'AWAITING_AUTHORISATION', validDays: 30, permissions: ['balances'], expirationDate: '2027-01-01' });
};
