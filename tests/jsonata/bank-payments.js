const P = 'bank-payments';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);

  // ---- guards -----------------------------------------------------------
  const noKey = U.expr(P, 'guard-idempotency-key');
  U.eq('missing Idempotency-Key trips the guard',
    await U.evaluate(noKey, { messages: { request: { headers: {} } } }), true);
  U.eq('present Idempotency-Key passes',
    await U.evaluate(noKey, { messages: { request: { headers: { 'idempotency-key': 'k1' } } } }), false);

  const noBearer = U.expr(P, 'guard-bearer');
  U.eq('missing Authorization trips the guard',
    await U.evaluate(noBearer, { messages: { request: { headers: {} } } }), true);
  U.eq('present Authorization passes',
    await U.evaluate(noBearer, { messages: { request: { headers: { Authorization: 'Bearer x' } } } }), false);

  const hdr = (h) => ({ messages: { request: { headers: h } } });
  U.eq('invalid debtor IBAN trips the guard',
    await U.evaluate(U.expr(P, 'guard-debtor-iban'), hdr({ 'X-Debtor-Iban-Valid': 'false' })), true);
  U.eq('a missing debtor flag trips the guard (fails closed)',
    await U.evaluate(U.expr(P, 'guard-debtor-iban'), hdr({})), true);
  U.eq('a missing creditor flag trips the guard (fails closed)',
    await U.evaluate(U.expr(P, 'guard-creditor-iban'), hdr({})), true);
  U.eq('a missing precision flag trips the guard (fails closed)',
    await U.evaluate(U.expr(P, 'guard-amount-precision'), hdr({})), true);
  U.eq('valid debtor IBAN passes',
    await U.evaluate(U.expr(P, 'guard-debtor-iban'), hdr({ 'X-Debtor-Iban-Valid': 'true' })), false);
  U.eq('invalid creditor IBAN trips the guard',
    await U.evaluate(U.expr(P, 'guard-creditor-iban'), hdr({ 'X-Creditor-Iban-Valid': 'false' })), true);
  U.eq('same account trips the guard',
    await U.evaluate(U.expr(P, 'guard-same-account'), hdr({ 'X-Same-Account': 'true' })), true);
  U.eq('different accounts pass',
    await U.evaluate(U.expr(P, 'guard-same-account'), hdr({ 'X-Same-Account': 'false' })), false);
  U.eq('bad precision trips the guard',
    await U.evaluate(U.expr(P, 'guard-amount-precision'), hdr({ 'X-Amount-Precision-Valid': 'false' })), true);

  const approval = U.expr(P, 'guard-approval');
  U.eq('high value without a token trips the guard',
    await U.evaluate(approval, hdr({ 'X-Payment-Band': 'high' })), true);
  U.eq('high value with a token passes',
    await U.evaluate(approval, hdr({ 'X-Payment-Band': 'high', 'X-Approval-Token': 't' })), false);
  U.eq('standard value needs no token',
    await U.evaluate(approval, hdr({ 'X-Payment-Band': 'standard' })), false);

  const pid = U.expr(P, 'guard-payment-id');
  const withId = (id) => ({ pathParams: { paymentId: id } });
  U.eq('PAY-123 passes', await U.evaluate(pid, withId('PAY-123')), false);
  U.eq('ABC-123 trips the guard', await U.evaluate(pid, withId('ABC-123')), true);
  U.eq('an id with no dash trips the guard', await U.evaluate(pid, withId('PAY123')), true);
  U.eq('lower case pay- trips the guard', await U.evaluate(pid, withId('pay-1')), true);

  // ---- idempotency key ----------------------------------------------------
  const key = U.resource(P, 'idempotent-payment').spec.inputs[0].custom.expression;
  const base = {
    telemetry: { client_id: 'app-1' },
    messages: { request: { headers: { 'Idempotency-Key': 'k1' }, body: { debtorIban: 'GB1', amount: 12.5 } } },
  };
  U.eq('cache key joins client, key, debtor and amount',
    await U.evaluate(key, base), 'app-1|k1|GB1|12.5');
  const other = JSON.parse(JSON.stringify(base));
  other.messages.request.body.amount = 99;
  U.eq('a different amount is a different cache key',
    await U.evaluate(key, other) !== await U.evaluate(key, base), true);
  const otherClient = JSON.parse(JSON.stringify(base));
  otherClient.telemetry.client_id = 'app-2';
  U.eq('a different client is a different cache key',
    await U.evaluate(key, otherClient) !== await U.evaluate(key, base), true);

  // ---- receipt -------------------------------------------------------------
  const receipt = U.expr(P, 'receipt');
  const ctx = {
    gtid: 'g-1',
    messages: {
      request: { headers: { 'X-Payment-Band': 'standard', 'Idempotency-Key': 'k1', Authorization: 'Bearer abc' } },
      // the echo service's JSON reply is the body of the `core` message
      core: { body: {
        method: 'POST', path: '/echo',
        headers: { authorization: 'Bearer abc' },
        body: { debtorIban: 'GB82WEST12345698765432', creditorIban: 'DE89370400440532013000', amount: 120.5, currency: 'GBP', reference: 'Invoice 7' },
      } },
    },
  };
  const r = await U.evaluate(receipt, ctx);
  U.eq('receipt masks the middle of the debtor IBAN', r.debtorAccount, 'GB82**********5432');
  U.eq('receipt never contains the full debtor IBAN', JSON.stringify(r).includes('GB82WEST12345698765432'), false);
  U.eq('receipt reports ACCEPTED', r.status, 'ACCEPTED');
  U.eq('receipt carries the amount and currency', [r.amount, r.currency], [120.5, 'GBP']);
  U.eq('receipt shows the bearer was forwarded', r.bearerForwarded, true);
  U.eq('receipt shows how the core system was called', r.core, { method: 'POST', path: '/echo' });
  U.eq('receipt carries the idempotency key and band', [r.idempotencyKey, r.band], ['k1', 'standard']);
  U.eq('receipt id is the global transaction id', r.paymentId, 'g-1');
  ctx.messages.core.body.headers = {};
  U.eq('receipt says the bearer was NOT forwarded when the core did not see it',
    (await U.evaluate(receipt, ctx)).bearerForwarded, false);

  // ---- status lookup ----------------------------------------------------------
  const url = U.expr(P, 'invoke-status');
  U.eq('status lookup builds the upstream URL from the path parameter',
    await U.evaluate(url, withId('PAY-42')), 'http://echo.pi-sample.svc.cluster.local/echo?paymentId=PAY-42');
  const status = U.expr(P, 'status-response');
  const s = await U.evaluate(status, { messages: { statusResult: { body: { query: { paymentId: 'PAY-42' } } } } });
  U.eq('status response reads the id the core system saw', s.paymentId, 'PAY-42');
};
