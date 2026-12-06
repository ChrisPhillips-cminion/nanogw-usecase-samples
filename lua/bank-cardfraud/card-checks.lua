-- Card authorisation checks: Luhn, expiry and a small risk score.
--
-- JSONata cannot loop over digits or read a clock, so this is a Lua job.
-- Results go onto the request as headers; later If, RateLimit and Set policies
-- read them. The script always overwrites them, so a caller cannot send their
-- own. The full card number is never copied into a header, only the first six
-- digits (BIN) and the last four, which is what a receipt may show.
local req = context:get_message('request')
local body = req.body:read() or {}
local card = type(body.card) == 'table' and body.card or {}
local merchant = type(body.merchant) == 'table' and body.merchant or {}

-- ---- card number ------------------------------------------------------------
local pan = tostring(card.pan or ''):gsub('[ %-]', '')
local pan_ok = false
if pan:match('^%d+$') and #pan >= 13 and #pan <= 19 then
  local sum, double = 0, false
  for i = #pan, 1, -1 do
    local d = tonumber(pan:sub(i, i))
    if double then
      d = d * 2
      if d > 9 then d = d - 9 end
    end
    sum = sum + d
    double = not double
  end
  pan_ok = (sum % 10 == 0)
end

-- ---- expiry (MM/YY, valid until the end of that month) ---------------------------
local expiry = 'invalid'
local mm, yy = tostring(card.expiry or ''):match('^(%d%d)/(%d%d)$')
if mm then
  mm, yy = tonumber(mm), tonumber(yy) + 2000
  if mm >= 1 and mm <= 12 then
    local now = os.date('*t')
    if yy < now.year or (yy == now.year and mm < now.month) then
      expiry = 'expired'
    else
      expiry = 'ok'
    end
  end
end

-- ---- risk score -----------------------------------------------------------------------
local amount = tonumber(body.amount) or 0
local score = 0
if amount >= 2000 then
  score = score + 4
elseif amount >= 500 then
  score = score + 2
end
if body.channel == 'ecom' then score = score + 1 end
-- gambling, crypto exchanges, money transfer
local risky_mcc = { ['7995'] = true, ['6051'] = true, ['4829'] = true }
if risky_mcc[tostring(merchant.mcc or '')] then score = score + 3 end
if merchant.country ~= 'GB' then score = score + 1 end

local band, weight = 'low', 1
if score >= 6 then
  band, weight = 'high', 5
elseif score >= 3 then
  band, weight = 'medium', 3
end

req.headers:set('X-Pan-Valid', pan_ok and 'true' or 'false')
req.headers:set('X-Pan-Bin', pan_ok and pan:sub(1, 6) or 'unknown')
req.headers:set('X-Pan-Last4', pan_ok and pan:sub(-4) or 'unknown')
req.headers:set('X-Card-Expiry-Status', expiry)
req.headers:set('X-Risk-Score', string.format('%d', score))
req.headers:set('X-Risk-Band', band)
req.headers:set('X-Risk-Weight', string.format('%d', weight))
console.info('card checks pan_ok=%s expiry=%s score=%d band=%s', tostring(pan_ok), expiry, score, band)
