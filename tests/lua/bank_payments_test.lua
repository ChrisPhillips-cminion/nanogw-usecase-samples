package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
T.suite_name('bank-payments / payment-checks.lua')

local SCRIPT = '../../lua/bank-payments/payment-checks.lua'
local function run(body)
  return H.run(SCRIPT, { request = { body = body } })
end
local function hdr(ctx, name) return ctx:get_message('request').headers:get(name) end

-- Known-good IBANs from the public ISO 13616 / national examples.
local GB = 'GB82WEST12345698765432'
local DE = 'DE89370400440532013000'
local FR = 'FR1420041010050500013M02606'

local c = run({ debtorIban = GB, creditorIban = DE, amount = 120.5 })
T.eq('GB IBAN accepted', hdr(c, 'X-Debtor-Iban-Valid'), 'true')
T.eq('DE IBAN accepted', hdr(c, 'X-Creditor-Iban-Valid'), 'true')
T.eq('different accounts', hdr(c, 'X-Same-Account'), 'false')
T.eq('two decimals ok', hdr(c, 'X-Amount-Precision-Valid'), 'true')
T.eq('standard band', hdr(c, 'X-Payment-Band'), 'standard')

c = run({ debtorIban = FR, creditorIban = GB, amount = 5 })
T.eq('FR IBAN with a letter in the BBAN accepted', hdr(c, 'X-Debtor-Iban-Valid'), 'true')

c = run({ debtorIban = 'GB82 WEST 1234 5698 7654 32', creditorIban = DE, amount = 1 })
T.eq('spaces are ignored', hdr(c, 'X-Debtor-Iban-Valid'), 'true')

c = run({ debtorIban = 'gb82west12345698765432', creditorIban = DE, amount = 1 })
T.eq('lower case is accepted', hdr(c, 'X-Debtor-Iban-Valid'), 'true')

c = run({ debtorIban = 'GB82WEST12345698765433', creditorIban = DE, amount = 1 })
T.eq('one digit wrong fails the checksum', hdr(c, 'X-Debtor-Iban-Valid'), 'false')

c = run({ debtorIban = GB, creditorIban = 'DE89370400440532013001', amount = 1 })
T.eq('creditor checksum failure', hdr(c, 'X-Creditor-Iban-Valid'), 'false')
T.eq('debtor still valid', hdr(c, 'X-Debtor-Iban-Valid'), 'true')

c = run({ debtorIban = 'GB82', creditorIban = DE, amount = 1 })
T.eq('too short', hdr(c, 'X-Debtor-Iban-Valid'), 'false')

c = run({ debtorIban = 'GB82WEST1234569876543!', creditorIban = DE, amount = 1 })
T.eq('punctuation rejected', hdr(c, 'X-Debtor-Iban-Valid'), 'false')

c = run({ debtorIban = GB, creditorIban = GB, amount = 1 })
T.eq('same account detected', hdr(c, 'X-Same-Account'), 'true')

c = run({ debtorIban = GB, creditorIban = 'gb82 west 1234 5698 7654 32', amount = 1 })
T.eq('same account detected through formatting', hdr(c, 'X-Same-Account'), 'true')

c = run({ debtorIban = GB, creditorIban = DE, amount = 10000 })
T.eq('10000 is still standard', hdr(c, 'X-Payment-Band'), 'standard')
c = run({ debtorIban = GB, creditorIban = DE, amount = 10000.01 })
T.eq('10000.01 is high value', hdr(c, 'X-Payment-Band'), 'high')

c = run({ debtorIban = GB, creditorIban = DE, amount = 10.123 })
T.eq('three decimals rejected', hdr(c, 'X-Amount-Precision-Valid'), 'false')
c = run({ debtorIban = GB, creditorIban = DE, amount = 0.1 })
T.eq('0.1 is fine despite binary floating point', hdr(c, 'X-Amount-Precision-Valid'), 'true')
c = run({ debtorIban = GB, creditorIban = DE, amount = 19.99 })
T.eq('19.99 is fine despite binary floating point', hdr(c, 'X-Amount-Precision-Valid'), 'true')

-- A caller must not be able to send the result headers themselves.
local ctx = H.run(SCRIPT, { request = {
  body = { debtorIban = 'GB82WEST12345698765433', creditorIban = DE, amount = 1 },
  headers = { ['X-Debtor-Iban-Valid'] = 'true', ['X-Payment-Band'] = 'standard' } } })
T.eq('a spoofed X-Debtor-Iban-Valid is overwritten', hdr(ctx, 'X-Debtor-Iban-Valid'), 'false')
ctx = H.run(SCRIPT, { request = {
  body = { debtorIban = GB, creditorIban = DE, amount = 50000 },
  headers = { ['X-Payment-Band'] = 'standard' } } })
T.eq('a spoofed X-Payment-Band is overwritten', hdr(ctx, 'X-Payment-Band'), 'high')

-- Missing or malformed input must not raise an error (a Lua error is a 500).
c = run({})
T.eq('empty body does not raise', hdr(c, 'X-Debtor-Iban-Valid'), 'false')
T.eq('empty body is not "same account"', hdr(c, 'X-Same-Account'), 'false')
c = run({ debtorIban = 12345, creditorIban = {}, amount = 'abc' })
T.eq('wrong types do not raise', hdr(c, 'X-Creditor-Iban-Valid'), 'false')
T.eq('non-numeric amount is treated as zero', hdr(c, 'X-Payment-Band'), 'standard')

T.eq('one log line written', #ctx.logs, 1)
T.finish()
