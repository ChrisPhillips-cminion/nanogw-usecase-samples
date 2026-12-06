-- First notice of loss: incident date window and triage.
--
-- JSONata has no clock, so the date arithmetic is Lua. Results go to the
-- request as headers; later If, Switch and Set policies read them. The script
-- always overwrites them, so a caller cannot send their own.
--
--   X-Incident-Status  ok | future | late | invalid
--   X-Incident-Days    whole days since the incident (negative if in the future)
--   X-Triage           fast-track | standard | complex
--   X-Injury           true | false
local req = context:get_message('request')
local body = req.body:read() or {}
local incident = type(body.incident) == 'table' and body.incident or {}
local MAX_DAYS = 30

local function noon(y, m, d) return os.time({ year = y, month = m, day = d, hour = 12 }) end

local status, days = 'invalid', 0
local y, m, d = tostring(incident.date or ''):match('^(%d%d%d%d)-(%d%d)-(%d%d)$')
if y then
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  local t = noon(y, m, d)
  if os.date('%Y-%m-%d', t) == string.format('%04d-%02d-%02d', y, m, d) then
    local now = os.date('*t')
    days = math.floor((noon(now.year, now.month, now.day) - t) / 86400 + 0.5)
    if days < 0 then
      status = 'future'
    elseif days > MAX_DAYS then
      status = 'late'
    else
      status = 'ok'
    end
  end
end

-- Any mention of injury makes the claim complex, whatever it is worth.
local text = string.lower(tostring(incident.description or ''))
local injury = (string.find(text, 'injur', 1, true) ~= nil)
  or (string.find(text, 'hospital', 1, true) ~= nil)

local loss = tonumber(incident.estimatedLoss) or 0
local triage = 'standard'
if injury or loss > 10000 then
  triage = 'complex'
elseif loss <= 500 then
  triage = 'fast-track'
end

req.headers:set('X-Incident-Status', status)
req.headers:set('X-Incident-Days', string.format('%d', days))
req.headers:set('X-Triage', triage)
req.headers:set('X-Injury', injury and 'true' or 'false')
console.info('claim checks incident=%s days=%d triage=%s injury=%s', status, days, triage, tostring(injury))
