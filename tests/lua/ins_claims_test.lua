package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
local C = '../../lua/ins-claims/claim-checks.lua'
local Q = '../../lua/ins-claims/claim-queued.lua'
T.suite_name('ins-claims / claim-checks.lua + claim-queued.lua')

local function days_ago(n) return os.date('%Y-%m-%d', os.time() - n * 86400) end
local function claim(o)
  o = o or {}
  return { policyNumber = 'POL-123456',
    incident = { date = o.date or days_ago(2), type = 'motor',
                 description = o.desc or 'Rear-ended at traffic lights',
                 estimatedLoss = o.loss or 1200 } }
end
local function run(o, headers) return H.run(C, { request = { body = claim(o), headers = headers } }) end
local function hdr(ctx, n) return ctx:get_message('request').headers:get(n) end

-- ---- incident window -------------------------------------------------------------------------
local c = run({ date = days_ago(2) })
T.eq('two days ago is ok', hdr(c, 'X-Incident-Status'), 'ok')
T.eq('and is 2 days', hdr(c, 'X-Incident-Days'), '2')
T.eq('today is ok', hdr(run({ date = days_ago(0) }), 'X-Incident-Status'), 'ok')
T.eq('today is 0 days', hdr(run({ date = days_ago(0) }), 'X-Incident-Days'), '0')
T.eq('exactly 30 days ago is ok', hdr(run({ date = days_ago(30) }), 'X-Incident-Status'), 'ok')
T.eq('31 days ago is late', hdr(run({ date = days_ago(31) }), 'X-Incident-Status'), 'late')
T.eq('tomorrow is in the future', hdr(run({ date = days_ago(-1) }), 'X-Incident-Status'), 'future')
T.eq('tomorrow is -1 days', hdr(run({ date = days_ago(-1) }), 'X-Incident-Days'), '-1')
T.eq('a date that does not exist is invalid', hdr(run({ date = '2026-02-31' }), 'X-Incident-Status'), 'invalid')
T.eq('the wrong format is invalid', hdr(run({ date = '1 March' }), 'X-Incident-Status'), 'invalid')
T.eq('month 13 is invalid', hdr(run({ date = '2026-13-01' }), 'X-Incident-Status'), 'invalid')
T.eq('a missing date is invalid', hdr(H.run(C, { request = { body = { incident = {} } } }), 'X-Incident-Status'), 'invalid')

-- ---- triage ------------------------------------------------------------------------------------------
T.eq('500 is fast-track', hdr(run({ loss = 500 }), 'X-Triage'), 'fast-track')
T.eq('0 is fast-track', hdr(run({ loss = 0 }), 'X-Triage'), 'fast-track')
T.eq('500.01 is standard', hdr(run({ loss = 500.01 }), 'X-Triage'), 'standard')
T.eq('10000 is standard', hdr(run({ loss = 10000 }), 'X-Triage'), 'standard')
T.eq('10000.01 is complex', hdr(run({ loss = 10000.01 }), 'X-Triage'), 'complex')
T.eq('an injury makes a small claim complex', hdr(run({ loss = 100, desc = 'Driver was injured' }), 'X-Triage'), 'complex')
T.eq('injury is flagged', hdr(run({ desc = 'Passenger injured' }), 'X-Injury'), 'true')
T.eq('"hospital" counts as injury', hdr(run({ desc = 'Taken to HOSPITAL as a precaution' }), 'X-Injury'), 'true')
T.eq('the match ignores case', hdr(run({ desc = 'INJURY to neck' }), 'X-Injury'), 'true')
T.eq('no injury is flagged false', hdr(run({}), 'X-Injury'), 'false')
T.eq('"injure" inside a longer word still counts (substring match, on purpose)', hdr(run({ desc = 'reinjured' }), 'X-Injury'), 'true')

-- ---- robustness -----------------------------------------------------------------------------------------
T.eq('forged headers are overwritten', hdr(run({ date = days_ago(40) }, { ['X-Incident-Status'] = 'ok', ['X-Triage'] = 'fast-track', ['X-Injury'] = 'false' }), 'X-Incident-Status'), 'late')
T.eq('forged triage is overwritten', hdr(run({ loss = 50000 }, { ['X-Triage'] = 'fast-track' }), 'X-Triage'), 'complex')
c = H.run(C, { request = { body = {} } })
T.eq('an empty body does not raise', hdr(c, 'X-Incident-Status'), 'invalid')
T.eq('and triage is fast-track (no loss)', hdr(c, 'X-Triage'), 'fast-track')
c = H.run(C, { request = { body = { incident = 'x' } } })
T.eq('wrong types do not raise', hdr(c, 'X-Incident-Status'), 'invalid')

-- ---- queued fallback ----------------------------------------------------------------------------------------
c = H.run(Q, { request = { body = {}, headers = { ['X-Claim-Ref'] = 'CLM-1', ['X-Triage'] = 'standard' } } })
local resp = c:get_message('response')
T.eq('the fallback answers 202', resp.status, 202)
T.eq('as JSON', resp.headers:get('Content-Type'), 'application/json')
local out = resp.body:read()
T.eq('with the claim reference', out.claimRef, 'CLM-1')
T.eq('status QUEUED', out.status, 'QUEUED')
T.eq('and the triage', out.triage, 'standard')
T.eq('and a message for the claimant', type(out.message), 'string')
T.eq('one warning is logged', #c.logs, 1)
T.finish()
