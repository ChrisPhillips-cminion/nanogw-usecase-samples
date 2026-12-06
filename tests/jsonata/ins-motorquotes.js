const P = 'ins-motorquotes';

module.exports = async (U) => {
  U.suite(`${P} / JSONata`);
  const hdr = (h) => ({ messages: { request: { headers: h } } });

  // ---- one guard per reason ---------------------------------------------------------
  const reasons = ['dob-invalid', 'under-age', 'over-age', 'licence-history', 'convictions', 'vehicle-value', 'vehicle-age'];
  for (const r of reasons) {
    const g = U.expr(P, `guard-${r}`);
    U.eq(`guard-${r} trips on its own reason`, await U.evaluate(g, hdr({ 'X-Eligibility': r })), true);
    for (const other of reasons.filter((x) => x !== r).slice(0, 2)) {
      U.eq(`guard-${r} ignores "${other}"`, await U.evaluate(g, hdr({ 'X-Eligibility': other })), false);
    }
    U.eq(`guard-${r} passes "ok"`, await U.evaluate(g, hdr({ 'X-Eligibility': 'ok' })), false);
    const t = U.resource(P, `guard-${r}-throw`).spec.error.CustomError;
    U.eq(`guard-${r} answers 422 with a message`, [t.status, t.message.startsWith('not eligible: ')], [422, true]);
  }

  // ---- cache key -----------------------------------------------------------------------
  const key = U.resource(P, 'cache-quote').spec.inputs[0].custom.expression;
  const body = () => ({
    driver: { dateOfBirth: '1990-05-01', licenceYears: 10, convictions: 0, claimsLast5Years: 1 },
    vehicle: { registration: 'AB12CDE', year: 2022, value: 15000 },
    cover: 'comprehensive', voluntaryExcess: 250,
  });
  const ctx = (b, client) => ({ telemetry: { client_id: client || 'app-1' }, messages: { request: { body: b } } });
  const base = await U.evaluate(key, ctx(body()));
  U.eq('the cache key joins every rating input', base, 'app-1|1990-05-01|10|0|1|AB12CDE|2022|15000|comprehensive|250');
  const vary = async (label, mutate) => {
    const b = body(); mutate(b);
    U.eq(`a different ${label} is a different key`, (await U.evaluate(key, ctx(b))) !== base, true);
  };
  await vary('date of birth', (b) => { b.driver.dateOfBirth = '1990-05-02'; });
  await vary('licence length', (b) => { b.driver.licenceYears = 11; });
  await vary('conviction count', (b) => { b.driver.convictions = 1; });
  await vary('claim count', (b) => { b.driver.claimsLast5Years = 0; });
  await vary('registration', (b) => { b.vehicle.registration = 'ZZ99ZZZ'; });
  await vary('vehicle year', (b) => { b.vehicle.year = 2021; });
  await vary('vehicle value', (b) => { b.vehicle.value = 15001; });
  await vary('cover', (b) => { b.cover = 'tpo'; });
  await vary('excess', (b) => { b.voluntaryExcess = 500; });
  U.eq('a different client is a different key', (await U.evaluate(key, ctx(body(), 'app-2'))) !== base, true);
  U.eq('the cache lasts 60 seconds', U.resource(P, 'cache-quote').spec.expire.static.seconds, 60);

  // ---- store switch and fallback -----------------------------------------------------------
  const down = U.expr(P, 'store-switch');
  U.eq('X-Test-Store: down picks the failing store', await U.evaluate(down, hdr({ 'X-Test-Store': 'down' })), true);
  U.eq('another value does not', await U.evaluate(down, hdr({ 'X-Test-Store': 'up' })), false);
  U.eq('the stored-by variable reads the instance that answered',
    await U.evaluate(U.expr(P, 'set-stored-by'), { messages: { core: { body: { instance: 'echo2-1' } } } }), 'echo2-1');
  U.eq('the fallback records "unavailable"', U.resource(P, 'set-stored-none').spec.variable.value, "'unavailable'");
  const lb = U.resource(P, 'store-lb').spec.roundRobinHttp.endpoints.map((e) => e.endpoint.url);
  U.eq('the store is on two different services', new Set(lb).size, 2);

  // ---- response -----------------------------------------------------------------------------------
  const q = await U.evaluate(U.expr(P, 'quote-response'), {
    gtid: 'q-1', vars: { storedBy: 'echo-1' },
    messages: { request: {
      headers: { 'X-Quote-Status': 'QUOTED', 'X-Driver-Age': '35', 'X-Premium-Annual': '470.00',
                 'X-Premium-Monthly': '43.08', 'X-Cover': 'comprehensive' },
      // the cover is read from the header, not the body: the LoadBalancer to
      // the quote store consumes the request body before this runs
      body: {} } } });
  U.eq('quote response', q, {
    quoteId: 'q-1', status: 'QUOTED', cover: 'comprehensive', driverAge: 35,
    annualPremium: 470, monthlyPremium: 43.08, currency: 'GBP', storedBy: 'echo-1' });
  U.eq('premiums are numbers, not strings', [typeof q.annualPremium, typeof q.monthlyPremium], ['number', 'number']);

  // ---- the schedule template ------------------------------------------------------------------------
  const tpl = U.resource(P, 'schedule-template').spec.template;
  U.eq('the template reads the quote id', tpl.includes('{{{message.body.quoteId}}}'), true);
  U.eq('the template does not HTML-escape (triple braces throughout)', /\{\{[^{]/.test(tpl.replace(/\{\{\{/g, '')), false);
  U.eq('the schedule type is plain text', U.resource(P, 'schedule-content-type').spec.messageHeader.value, 'text/plain; charset=utf-8');
};
