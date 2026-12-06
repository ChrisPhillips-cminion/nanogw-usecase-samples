package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
local S = '../../lua/fin-marketdata/fx-convert.lua'
T.suite_name('fin-marketdata / fx-convert.lua')

local function run(from, to, amount, headers)
  return H.run(S, { request = { body = { from = from, to = to, amount = amount }, headers = headers } })
end
local function hdr(ctx, n) return ctx:get_message('request').headers:get(n) end

local c = run('GBP', 'EUR', 100)
T.eq('GBP to EUR is supported', hdr(c, 'X-Fx-Supported'), 'true')
T.eq('rate is 0.92 / 0.79 to six places', hdr(c, 'X-Fx-Rate'), '1.164557')
T.eq('100 GBP is 116.46 EUR', hdr(c, 'X-Fx-Converted'), '116.46')
T.eq('100 USD is 15000.00 JPY', hdr(run('USD', 'JPY', 100), 'X-Fx-Converted'), '15000.00')
T.eq('100 JPY is 0.67 USD (rounded up)', hdr(run('JPY', 'USD', 100), 'X-Fx-Converted'), '0.67')
T.eq('10 EUR is 8.59 GBP', hdr(run('EUR', 'GBP', 10), 'X-Fx-Converted'), '8.59')
T.eq('the same currency keeps the amount', hdr(run('GBP', 'GBP', 12.34), 'X-Fx-Converted'), '12.34')
T.eq('the same currency has rate 1', hdr(run('GBP', 'GBP', 1), 'X-Fx-Rate'), '1.000000')
T.eq('0.01 USD is 0.01 GBP (0.0079 rounds up)', hdr(run('USD', 'GBP', 0.01), 'X-Fx-Converted'), '0.01')
T.eq('0.004 USD is 0.00 GBP (below half a penny)', hdr(run('USD', 'GBP', 0.004), 'X-Fx-Converted'), '0.00')
T.eq('a large amount keeps its precision', hdr(run('USD', 'JPY', 1000000), 'X-Fx-Converted'), '150000000.00')
T.eq('a decimal amount: 19.99 GBP is 23.28 EUR', hdr(run('GBP', 'EUR', 19.99), 'X-Fx-Converted'), '23.28')

c = run('GBP', 'XXX', 100)
T.eq('an unsupported target is not supported', hdr(c, 'X-Fx-Supported'), 'false')
T.eq('and converts to zero', hdr(c, 'X-Fx-Converted'), '0.00')
T.eq('an unsupported source is not supported', hdr(run('XXX', 'GBP', 100), 'X-Fx-Supported'), 'false')
T.eq('a lower-case code is not supported', hdr(run('gbp', 'eur', 100), 'X-Fx-Supported'), 'false')
T.eq('a missing amount is not supported', hdr(run('GBP', 'EUR', nil), 'X-Fx-Supported'), 'false')
T.eq('a text amount is not supported', hdr(run('GBP', 'EUR', 'lots'), 'X-Fx-Supported'), 'false')
T.eq('an empty body does not raise', hdr(H.run(S, { request = { body = {} } }), 'X-Fx-Supported'), 'false')
T.eq('a forged result header is overwritten', hdr(run('GBP', 'EUR', 100, { ['X-Fx-Converted'] = '999.00', ['X-Fx-Supported'] = 'false' }), 'X-Fx-Converted'), '116.46')
T.eq('and so is a forged flag', hdr(run('GBP', 'EUR', 100, { ['X-Fx-Supported'] = 'false' }), 'X-Fx-Supported'), 'true')
T.finish()
