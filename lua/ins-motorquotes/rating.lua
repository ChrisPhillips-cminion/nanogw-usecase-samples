-- Motor premium rating. Pure arithmetic over the validated request.
--
--   premium = (base + vehicle loading) x risk factor x (1 - excess discount)
--
-- The risk factor is a whole-number percentage so the sums stay exact.
-- Results go to the request as headers: X-Premium-Annual, X-Premium-Monthly
-- (annual plus 10% finance charge, in twelve parts) and X-Quote-Status, which
-- is REFERRED when the annual premium is over the straight-through limit.
local req = context:get_message('request')
local body = req.body:read() or {}
local driver = type(body.driver) == 'table' and body.driver or {}
local vehicle = type(body.vehicle) == 'table' and body.vehicle or {}
local age = tonumber(req.headers:get('X-Driver-Age')) or 40

local BASE = { comprehensive = 420, tpft = 310, tpo = 240 }
local LOADING = { comprehensive = 0.008, tpft = 0.005, tpo = 0 }
local DISCOUNT = { [0] = 0, [100] = 3, [250] = 6, [500] = 10 }
local REFER_ABOVE = 2500

local function num(v) return tonumber(v) or 0 end

local cover = BASE[body.cover] and body.cover or 'comprehensive'
local factor
if age < 21 then
  factor = 220
elseif age < 25 then
  factor = 180
elseif age < 30 then
  factor = 130
elseif age <= 65 then
  factor = 100
else
  factor = 125
end
factor = factor + 20 * num(driver.convictions) + 12 * num(driver.claimsLast5Years)
if num(driver.licenceYears) < 2 then factor = factor + 30 end

local subtotal = BASE[cover] + num(vehicle.value) * LOADING[cover]
local discount = DISCOUNT[num(body.voluntaryExcess)] or 0
local annual = subtotal * factor / 100 * (100 - discount) / 100
annual = math.floor(annual * 100 + 0.5) / 100
local monthly = math.floor(annual * 1.10 / 12 * 100 + 0.5) / 100

req.headers:set('X-Premium-Annual', string.format('%.2f', annual))
req.headers:set('X-Premium-Monthly', string.format('%.2f', monthly))
req.headers:set('X-Quote-Status', annual > REFER_ABOVE and 'REFERRED' or 'QUOTED')
-- The cover is copied to a header here, before the LoadBalancer: the load
-- balancer consumes the request body (defects/41), so $body('request').cover is
-- null by the time the response is built.
req.headers:set('X-Cover', cover)
console.info('motor rating cover=%s factor=%d annual=%.2f', cover, factor, annual)
