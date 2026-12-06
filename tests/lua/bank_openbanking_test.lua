package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
T.suite_name('bank-openbanking / consent-checks.lua')

local SCRIPT = '../../lua/bank-openbanking/consent-checks.lua'
local function in_days(n) return os.date('%Y-%m-%d', os.time() + n * 86400) end
local function run(date, headers)
  return H.run(SCRIPT, { request = { body = { expirationDate = date }, headers = headers } })
end
local function hdr(ctx, n) return ctx:get_message('request').headers:get(n) end

local c = run(in_days(30))
T.eq('30 days is ok', hdr(c, 'X-Consent-Expiry-Status'), 'ok')
T.eq('30 days is reported as 30', hdr(c, 'X-Consent-Days'), '30')
c = run(in_days(0))
T.eq('today is ok (0 days)', hdr(c, 'X-Consent-Expiry-Status'), 'ok')
c = run(in_days(90))
T.eq('exactly 90 days is ok', hdr(c, 'X-Consent-Expiry-Status'), 'ok')
c = run(in_days(91))
T.eq('91 days is too far', hdr(c, 'X-Consent-Expiry-Status'), 'too-far')
c = run(in_days(-1))
T.eq('yesterday is past', hdr(c, 'X-Consent-Expiry-Status'), 'past')
T.eq('yesterday is -1 days', hdr(c, 'X-Consent-Days'), '-1')
c = run('2026-02-31')
T.eq('a date that does not exist is invalid', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')
c = run('31/12/2026')
T.eq('wrong format is invalid', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')
c = run('2026-13-01')
T.eq('month 13 is invalid', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')
c = run(nil)
T.eq('missing date is invalid', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')
c = run(12345)
T.eq('a number is invalid', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')
c = H.run(SCRIPT, { request = { body = {} } })
T.eq('an empty body does not raise', hdr(c, 'X-Consent-Expiry-Status'), 'invalid')

c = run(in_days(120), { ['X-Consent-Expiry-Status'] = 'ok' })
T.eq('a forged status header is overwritten', hdr(c, 'X-Consent-Expiry-Status'), 'too-far')
T.eq('one log line', #c.logs, 1)
T.finish()
