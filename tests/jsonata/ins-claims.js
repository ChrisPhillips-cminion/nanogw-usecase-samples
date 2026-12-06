const P = 'ins-claims';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);
  const hdr = (h) => ({ messages: { request: { headers: h } } });

  // ---- incident guards ---------------------------------------------------------------
  for (const [name, status, msg] of [
    ['guard-incident-invalid', 'invalid', 'incident date must be a real date written YYYY-MM-DD'],
    ['guard-incident-future', 'future', 'incident date is in the future'],
    ['guard-incident-late', 'late', 'claims must be reported within 30 days of the incident'],
  ]) {
    const g = U.expr(P, name);
    U.eq(`${name} trips on "${status}"`, await U.evaluate(g, hdr({ 'X-Incident-Status': status })), true);
    U.eq(`${name} passes "ok"`, await U.evaluate(g, hdr({ 'X-Incident-Status': 'ok' })), false);
    const t = U.resource(P, `${name}-throw`).spec.error.CustomError;
    U.eq(`${name} answers 422 with its message`, [t.status, t.message], [422, msg]);
  }

  // ---- claim reference ------------------------------------------------------------------
  U.eq('the claim reference is CLM- plus the gateway transaction id',
    await U.evaluate(U.expr(P, 'set-claim-ref'), { gtid: 'abc-123' }), 'CLM-abc-123');
  const refSet = U.resource(P, 'set-claim-ref').spec;
  U.eq('the reference is written to the request header X-Claim-Ref',
    [refSet.messageHeader.messageName, refSet.messageHeader.headerName, refSet.valueType], ['request', 'X-Claim-Ref', 'jsonata']);

  // ---- duplicate detection -----------------------------------------------------------------
  const dup = U.resource(P, 'duplicate-check-def').spec;
  U.eq('one claim is allowed per incident', dup.max, 1);
  U.eq('and the count never counts back down', dup.autoDecrement, false);
  const key = dup.extensions['dp-nano-gateway'].spec.dynamicValue;
  const claim = (policy, date, type) => ({ messages: { request: { body: { policyNumber: policy, incident: { date, type } } } } });
  const k0 = await U.evaluate(key, claim('POL-000001', '2026-11-01', 'motor'));
  U.eq('the key joins policy, date and type', k0, 'POL-000001|2026-11-01|motor');
  U.eq('another policy is another key', (await U.evaluate(key, claim('POL-000002', '2026-11-01', 'motor'))) !== k0, true);
  U.eq('another date is another key', (await U.evaluate(key, claim('POL-000001', '2026-11-02', 'motor'))) !== k0, true);
  U.eq('another type is another key', (await U.evaluate(key, claim('POL-000001', '2026-11-01', 'travel'))) !== k0, true);
  U.eq('the key holds no personal data', k0.includes('nationalId'), false);

  // ---- PII ---------------------------------------------------------------------------------------
  U.eq('national id and date of birth are removed',
    U.resource(P, 'remove-pii').spec.message.body.captures.jsonata, ['$.claimant.nationalId', '$.claimant.dateOfBirth']);

  // ---- queue routing -------------------------------------------------------------------------------
  const qs = [0, 1, 2].map((n) => U.expr(P, 'queue-switch', n));
  const typ = (t) => ({ messages: { request: { body: { incident: { type: t } } } } });
  U.eq('motor goes to case 1 only', [await U.evaluate(qs[0], typ('motor')), await U.evaluate(qs[1], typ('motor')), await U.evaluate(qs[2], typ('motor'))], [true, false, false]);
  U.eq('property goes to case 2 only', [await U.evaluate(qs[0], typ('property')), await U.evaluate(qs[1], typ('property')), await U.evaluate(qs[2], typ('property'))], [false, true, false]);
  U.eq('travel goes to case 3 only', [await U.evaluate(qs[0], typ('travel')), await U.evaluate(qs[1], typ('travel')), await U.evaluate(qs[2], typ('travel'))], [false, false, true]);
  U.eq('each case sets the queue name',
    [U.resource(P, 'set-queue-motor'), U.resource(P, 'set-queue-property'), U.resource(P, 'set-queue-travel')].map((r) => r.spec.variable.value),
    ["'motor-assessors'", "'property-assessors'", "'travel-assessors'"]);
  U.eq('the assessor URL carries the queue and posts the claim',
    await U.evaluate(U.expr(P, 'assessor-live'), { vars: { queue: 'motor-assessors' } }),
    'http://echo.pi-sample.svc.cluster.local/echo?queue=motor-assessors');
  U.eq('the assessor call is a POST', U.resource(P, 'assessor-live').spec.endpoint.http.verb, 'POST');
  const sw = U.expr(P, 'assessor-switch');
  U.eq('X-Test-Assessor: down picks the failing endpoint', await U.evaluate(sw, hdr({ 'X-Test-Assessor': 'down' })), true);
  U.eq('anything else does not', await U.evaluate(sw, hdr({ 'X-Test-Assessor': 'up' })), false);

  // ---- receipt -----------------------------------------------------------------------------------------
  const ctx = {
    messages: {
      request: { headers: { 'X-Claim-Ref': 'CLM-1', 'X-Triage': 'standard', 'X-Injury': 'false' } },
      core: { body: { path: '/echo', query: { queue: 'motor-assessors' }, body: { claimant: { name: 'Ada' }, incident: { type: 'motor' } } } },
    },
  };
  const r = await U.evaluate(U.expr(P, 'receipt'), ctx);
  U.eq('receipt basics', [r.claimRef, r.status, r.triage, r.injury, r.claimantName], ['CLM-1', 'RECEIVED', 'standard', false, 'Ada']);
  U.eq('receipt shows the queue and that no PII arrived',
    r.assessor, { queue: 'motor-assessors', path: '/echo', receivedNationalId: false, receivedDateOfBirth: false });
  ctx.messages.request.headers['X-Injury'] = 'true';
  ctx.messages.core.body.body.claimant.nationalId = 'AB123456C';
  const r2 = await U.evaluate(U.expr(P, 'receipt'), ctx);
  U.eq('injury flag is a boolean', r2.injury, true);
  U.eq('the receipt would show a leak', r2.assessor.receivedNationalId, true);

  // ---- lookup -------------------------------------------------------------------------------------------
  const id = U.expr(P, 'guard-claim-id');
  const withId = (v) => ({ pathParams: { claimId: v } });
  U.eq('CLM-1 passes', await U.evaluate(id, withId('CLM-1')), false);
  U.eq('a gateway-made reference passes', await U.evaluate(id, withId('CLM-00000000-0000-4000-8000-fcd0af9c440f')), false);
  U.eq('PAY-1 trips', await U.evaluate(id, withId('PAY-1')), true);
  U.eq('no dash trips', await U.evaluate(id, withId('CLM1')), true);
  U.eq('lower case trips', await U.evaluate(id, withId('clm-1')), true);
  U.eq('lookup URL carries the id',
    await U.evaluate(U.expr(P, 'invoke-lookup'), withId('CLM-9')), 'http://echo.pi-sample.svc.cluster.local/echo?claimId=CLM-9');
  U.eq('lookup response reads the id the claims system saw',
    (await U.evaluate(U.expr(P, 'lookup-response'), { messages: { lookup: { body: { query: { claimId: 'CLM-9' } } } } })).claimId, 'CLM-9');
};
