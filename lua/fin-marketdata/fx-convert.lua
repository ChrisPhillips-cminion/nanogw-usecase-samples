-- Currency conversion through a USD pivot.
--
-- The table is units of each currency per one US dollar. JSONata has no way to
-- look a value up in a table, and rounding money to two places half-up needs
-- arithmetic JSONata only partly has, so this is Lua. It writes the answer to
-- the request as headers; the Set policy that builds the response reads them.
--   X-Fx-Supported  true | false
--   X-Fx-Rate       target units per one source unit, six places
--   X-Fx-Converted  the converted amount, two places, rounded half up
local req = context:get_message('request')
local body = req.body:read() or {}

local PER_USD = { USD = 1, GBP = 0.79, EUR = 0.92, JPY = 150 }

local from, to = PER_USD[tostring(body.from)], PER_USD[tostring(body.to)]
local amount = tonumber(body.amount)

if from and to and amount then
  local rate = to / from
  local converted = math.floor(amount * rate * 100 + 0.5) / 100
  req.headers:set('X-Fx-Supported', 'true')
  req.headers:set('X-Fx-Rate', string.format('%.6f', rate))
  req.headers:set('X-Fx-Converted', string.format('%.2f', converted))
else
  req.headers:set('X-Fx-Supported', 'false')
  req.headers:set('X-Fx-Rate', '0.000000')
  req.headers:set('X-Fx-Converted', '0.00')
end
console.info('fx convert supported=%s', tostring(from ~= nil and to ~= nil and amount ~= nil))
