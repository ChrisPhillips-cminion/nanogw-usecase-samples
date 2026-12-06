-- Payment pre-flight checks that JSONata cannot do: the IBAN mod-97 checksum,
-- a two-decimal amount check and a high-value band.
--
-- The result goes onto the request as X-* headers. Later If policies read them
-- with $header(), and the backend receives them too. They are always *set*,
-- never trusted from the caller, so a client cannot send its own.
local req = context:get_message('request')
local body = req.body:read() or {}

-- ISO 13616: move the first four characters to the end, turn letters into
-- numbers (A=10 .. Z=35) and the whole string must be 1 modulo 97.
local function iban_ok(value)
  if type(value) ~= 'string' then return false end
  local s = string.upper((value:gsub('%s', '')))
  if #s < 15 or #s > 34 then return false end
  if not s:match('^%a%a%d%d%w+$') then return false end
  local r = s:sub(5) .. s:sub(1, 4)
  local rem = 0
  for i = 1, #r do
    local c = r:sub(i, i)
    if c:match('%d') then
      rem = (rem * 10 + tonumber(c)) % 97
    elseif c:match('%u') then
      rem = (rem * 100 + (string.byte(c) - 55)) % 97
    else
      return false
    end
  end
  return rem == 1
end

local function normalise(value)
  if type(value) ~= 'string' then return '' end
  return string.upper((value:gsub('%s', '')))
end

local function flag(b) if b then return 'true' end return 'false' end

local amount = tonumber(body.amount) or 0
local cents = amount * 100
local two_decimals = math.abs(cents - math.floor(cents + 0.5)) < 0.000001

req.headers:set('X-Debtor-Iban-Valid', flag(iban_ok(body.debtorIban)))
req.headers:set('X-Creditor-Iban-Valid', flag(iban_ok(body.creditorIban)))
req.headers:set('X-Same-Account',
  flag(normalise(body.debtorIban) ~= '' and normalise(body.debtorIban) == normalise(body.creditorIban)))
req.headers:set('X-Amount-Precision-Valid', flag(two_decimals))
if amount > 10000 then
  req.headers:set('X-Payment-Band', 'high')
else
  req.headers:set('X-Payment-Band', 'standard')
end

console.info('payment checks debtor=%s creditor=%s band=%s',
  flag(iban_ok(body.debtorIban)), flag(iban_ok(body.creditorIban)),
  amount > 10000 and 'high' or 'standard')
