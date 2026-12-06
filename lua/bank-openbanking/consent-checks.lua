-- Consent expiry check. PSD2 consents must be re-authorised at least every 90
-- days, so a consent whose expirationDate is past, malformed or more than 90
-- days away is refused. JSONata has no clock and no date parsing, so this is
-- a Lua job.
--
-- Result is written to the request as headers; later If policies read them.
-- They are always set by this script, so a caller cannot send their own.
local req = context:get_message('request')
local body = req.body:read() or {}
local MAX_DAYS = 90

local function at_noon(y, m, d)
  return os.time({ year = y, month = m, day = d, hour = 12 })
end

local status, days = 'invalid', 0
local y, m, d = tostring(body.expirationDate or ''):match('^(%d%d%d%d)-(%d%d)-(%d%d)$')
if y then
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  local t = at_noon(y, m, d)
  -- os.time normalises 2026-02-31 to 3 March; a round trip catches that.
  if os.date('%Y-%m-%d', t) == string.format('%04d-%02d-%02d', y, m, d) then
    local now = os.date('*t')
    local today = at_noon(now.year, now.month, now.day)
    days = math.floor((t - today) / 86400 + 0.5)
    if days < 0 then
      status = 'past'
    elseif days > MAX_DAYS then
      status = 'too-far'
    else
      status = 'ok'
    end
  end
end

req.headers:set('X-Consent-Expiry-Status', status)
req.headers:set('X-Consent-Days', string.format('%d', days))
console.info('consent expiry status=%s days=%d', status, days)
