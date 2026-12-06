package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
T.suite_name('bank-cardfraud / card-checks.lua')

local SCRIPT = '../../lua/bank-cardfraud/card-checks.lua'
local now = os.date('*t')
local function expiry_in(months)
  local m = now.month + months
  local y = now.year
  while m > 12 do m = m - 12; y = y + 1 end
  while m < 1 do m = m + 12; y = y - 1 end
  return string.format('%02d/%02d', m, y % 100)
end

local function auth(o)
  o = o or {}
  local b = {
    card = { pan = o.pan or '4111111111111111', expiry = o.expiry or expiry_in(12), cvv = '123' },
    amount = o.amount or 20,
    currency = 'GBP',
    channel = o.channel or 'pos',
    merchant = { id = 'M1', mcc = o.mcc or '5411', country = o.country or 'GB' },
  }
  if o.nocard then b.card = nil end
  return b
end
local function run(o, headers)
  return H.run(SCRIPT, { request = { body = auth(o), headers = headers } })
end
local function hdr(ctx, n) return ctx:get_message('request').headers:get(n) end

-- ---- Luhn ---------------------------------------------------------------------------------
local c = run({})
T.eq('a valid Visa test number passes', hdr(c, 'X-Pan-Valid'), 'true')
T.eq('BIN is the first six digits', hdr(c, 'X-Pan-Bin'), '411111')
T.eq('last four is the last four', hdr(c, 'X-Pan-Last4'), '1111')
T.eq('a valid Mastercard test number passes', hdr(run({ pan = '5555555555554444' }), 'X-Pan-Valid'), 'true')
T.eq('a valid Amex test number (15 digits) passes', hdr(run({ pan = '378282246310005' }), 'X-Pan-Valid'), 'true')
T.eq('spaces are ignored', hdr(run({ pan = '4111 1111 1111 1111' }), 'X-Pan-Valid'), 'true')
T.eq('dashes are ignored', hdr(run({ pan = '4111-1111-1111-1111' }), 'X-Pan-Valid'), 'true')
c = run({ pan = '4111111111111112' })
T.eq('one digit wrong fails the checksum', hdr(c, 'X-Pan-Valid'), 'false')
T.eq('a failed number leaks no BIN', hdr(c, 'X-Pan-Bin'), 'unknown')
T.eq('a failed number leaks no last four', hdr(c, 'X-Pan-Last4'), 'unknown')
T.eq('letters fail', hdr(run({ pan = '4111abcd11111111' }), 'X-Pan-Valid'), 'false')
T.eq('too short fails', hdr(run({ pan = '411111111111' }), 'X-Pan-Valid'), 'false')
T.eq('too long fails', hdr(run({ pan = '41111111111111111111' }), 'X-Pan-Valid'), 'false')
T.eq('empty fails', hdr(run({ pan = '' }), 'X-Pan-Valid'), 'false')
T.eq('a missing card does not raise and fails', hdr(run({ nocard = true }), 'X-Pan-Valid'), 'false')

-- the full number must never be written to a header
local leaked = false
for _, name in ipairs({ 'X-Pan-Valid', 'X-Pan-Bin', 'X-Pan-Last4', 'X-Card-Expiry-Status', 'X-Risk-Score', 'X-Risk-Band', 'X-Risk-Weight' }) do
  local v = hdr(c, name) or ''
  if v:find('4111111111111112', 1, true) then leaked = true end
end
T.eq('the full number is in no header', leaked, false)
T.eq('the full number is not logged', (c.logs[1] or ''):find('4111111111111112', 1, true) == nil, true)

-- ---- expiry ------------------------------------------------------------------------------------
T.eq('a card valid for a year is ok', hdr(run({ expiry = expiry_in(12) }), 'X-Card-Expiry-Status'), 'ok')
T.eq('this month is still ok', hdr(run({ expiry = expiry_in(0) }), 'X-Card-Expiry-Status'), 'ok')
T.eq('last month is expired', hdr(run({ expiry = expiry_in(-1) }), 'X-Card-Expiry-Status'), 'expired')
T.eq('two years ago is expired', hdr(run({ expiry = expiry_in(-24) }), 'X-Card-Expiry-Status'), 'expired')
T.eq('month 13 is invalid', hdr(run({ expiry = '13/30' }), 'X-Card-Expiry-Status'), 'invalid')
T.eq('month 00 is invalid', hdr(run({ expiry = '00/30' }), 'X-Card-Expiry-Status'), 'invalid')
T.eq('a four digit year is invalid', hdr(run({ expiry = '12/2030' }), 'X-Card-Expiry-Status'), 'invalid')
T.eq('text is invalid', hdr(run({ expiry = 'soon' }), 'X-Card-Expiry-Status'), 'invalid')

-- ---- risk -----------------------------------------------------------------------------------------
c = run({ amount = 20 })
T.eq('a small domestic card-present payment is low', hdr(c, 'X-Risk-Band'), 'low')
T.eq('and scores 0', hdr(c, 'X-Risk-Score'), '0')
T.eq('and weighs 1', hdr(c, 'X-Risk-Weight'), '1')
c = run({ amount = 600, channel = 'ecom' })
T.eq('an online payment of 600 is medium', hdr(c, 'X-Risk-Band'), 'medium')
T.eq('and scores 3', hdr(c, 'X-Risk-Score'), '3')
T.eq('and weighs 3', hdr(c, 'X-Risk-Weight'), '3')
c = run({ amount = 2500, channel = 'ecom', mcc = '7995', country = 'US' })
T.eq('a large online gambling payment abroad is high', hdr(c, 'X-Risk-Band'), 'high')
T.eq('and scores 9', hdr(c, 'X-Risk-Score'), '9')
T.eq('and weighs 5', hdr(c, 'X-Risk-Weight'), '5')
T.eq('499.99 is not in the 500 tier', hdr(run({ amount = 499.99 }), 'X-Risk-Score'), '0')
T.eq('500 is in the 500 tier', hdr(run({ amount = 500 }), 'X-Risk-Score'), '2')
T.eq('1999.99 is still the 500 tier', hdr(run({ amount = 1999.99 }), 'X-Risk-Score'), '2')
T.eq('2000 is in the 2000 tier', hdr(run({ amount = 2000 }), 'X-Risk-Score'), '4')
T.eq('a risky MCC adds 3', hdr(run({ mcc = '6051' }), 'X-Risk-Score'), '3')
T.eq('money transfer is a risky MCC', hdr(run({ mcc = '4829' }), 'X-Risk-Score'), '3')
T.eq('a foreign merchant adds 1', hdr(run({ country = 'FR' }), 'X-Risk-Score'), '1')
T.eq('score 5 is still medium', hdr(run({ amount = 600, mcc = '6051' }), 'X-Risk-Band'), 'medium')
T.eq('score 6 is high', hdr(run({ amount = 2000, channel = 'ecom', country = 'FR' }), 'X-Risk-Band'), 'high')
T.eq('a non-numeric amount adds nothing (only the unknown-country point)', hdr(H.run(SCRIPT, { request = { body = { card = {}, amount = 'lots' } } }), 'X-Risk-Score'), '1')

-- ---- robustness -------------------------------------------------------------------------------------
c = run({}, { ['X-Risk-Band'] = 'low', ['X-Pan-Valid'] = 'true' })
T.eq('a forged risk band is overwritten', hdr(run({ amount = 2500, channel = 'ecom', mcc = '7995', country = 'US' }, { ['X-Risk-Band'] = 'low' }), 'X-Risk-Band'), 'high')
T.eq('a forged valid flag is overwritten', hdr(run({ pan = '4111111111111112' }, { ['X-Pan-Valid'] = 'true' }), 'X-Pan-Valid'), 'false')
c = H.run(SCRIPT, { request = { body = {} } })
T.eq('an empty body does not raise', hdr(c, 'X-Pan-Valid'), 'false')
c = H.run(SCRIPT, { request = { body = { card = 'text', merchant = 5 } } })
T.eq('wrong types do not raise', hdr(c, 'X-Pan-Valid'), 'false')
T.finish()
