-- Motor quote eligibility. Writes X-Eligibility ('ok' or the first reason that
-- applies) and X-Driver-Age to the request. The rules live in Lua because they
-- need today's date; JSONata has no clock. Later If policies read the header.
-- The script always overwrites it, so a caller cannot send their own.
local req = context:get_message('request')
local body = req.body:read() or {}
local driver = type(body.driver) == 'table' and body.driver or {}
local vehicle = type(body.vehicle) == 'table' and body.vehicle or {}
local now = os.date('*t')

local MIN_AGE, MAX_AGE = 18, 85
local MAX_CONVICTIONS = 3
local MAX_VEHICLE_VALUE = 100000
local MAX_VEHICLE_AGE = 25

local age = -1
local y, m, d = tostring(driver.dateOfBirth or ''):match('^(%d%d%d%d)-(%d%d)-(%d%d)$')
if y then
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  -- a date that does not exist (2000-02-31) is not a date of birth
  local t = os.time({ year = y, month = m, day = d, hour = 12 })
  if os.date('%Y-%m-%d', t) == string.format('%04d-%02d-%02d', y, m, d) then
    age = now.year - y
    if now.month < m or (now.month == m and now.day < d) then age = age - 1 end
  end
end

local function num(v) return tonumber(v) or 0 end

local result = 'ok'
if age < 0 then
  result = 'dob-invalid'
elseif age < MIN_AGE then
  result = 'under-age'
elseif age > MAX_AGE then
  result = 'over-age'
elseif num(driver.licenceYears) > age - 17 then
  -- cannot have held a licence since before the minimum driving age
  result = 'licence-history'
elseif num(driver.convictions) > MAX_CONVICTIONS then
  result = 'convictions'
elseif num(vehicle.value) > MAX_VEHICLE_VALUE then
  result = 'vehicle-value'
elseif num(vehicle.year) > 0 and now.year - num(vehicle.year) > MAX_VEHICLE_AGE then
  result = 'vehicle-age'
end

req.headers:set('X-Eligibility', result)
req.headers:set('X-Driver-Age', string.format('%d', age))
console.info('motor eligibility result=%s age=%d', result, age)
