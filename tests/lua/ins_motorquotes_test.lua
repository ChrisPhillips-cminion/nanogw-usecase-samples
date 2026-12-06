package.path = './?.lua;' .. package.path
local H = require('harness')
local T = require('t')
local E = '../../lua/ins-motorquotes/eligibility.lua'
local R = '../../lua/ins-motorquotes/rating.lua'
local now = os.date('*t')

T.suite_name('ins-motorquotes / eligibility.lua + rating.lua')

local function dob(age, extra_days)
  -- a birthday that makes the driver exactly `age` today, or a few days younger
  local t = os.time({ year = now.year - age, month = now.month, day = now.day, hour = 12 })
  return os.date('%Y-%m-%d', t + (extra_days or 0) * 86400)
end
local function quote(o)
  o = o or {}
  return {
    driver = { dateOfBirth = o.dob or dob(35), licenceYears = o.licence or 10,
               convictions = o.convictions or 0, claimsLast5Years = o.claims or 0 },
    vehicle = { registration = 'AB12CDE', make = 'Ford', year = o.year or (now.year - 3),
                value = o.value or 10000, annualMileage = 8000 },
    cover = o.cover or 'comprehensive',
    voluntaryExcess = o.excess or 250,
  }
end
local function elig(o, headers) return H.run(E, { request = { body = quote(o), headers = headers } }) end
local function rate(o, age)
  return H.run(R, { request = { body = quote(o), headers = { ['X-Driver-Age'] = tostring(age or 35) } } })
end
local function hdr(ctx, n) return ctx:get_message('request').headers:get(n) end

-- ---- eligibility -------------------------------------------------------------------------
local c = elig()
T.eq('a 35 year old with a clean record is ok', hdr(c, 'X-Eligibility'), 'ok')
T.eq('and is 35', hdr(c, 'X-Driver-Age'), '35')
T.eq('exactly 18 today is ok', hdr(elig({ dob = dob(18), licence = 0 }), 'X-Eligibility'), 'ok')
T.eq('17 is under-age', hdr(elig({ dob = dob(17), licence = 0 }), 'X-Eligibility'), 'under-age')
T.eq('turning 18 tomorrow is still under-age', hdr(elig({ dob = dob(18, 1), licence = 0 }), 'X-Eligibility'), 'under-age')
T.eq('turning 18 tomorrow is 17', hdr(elig({ dob = dob(18, 1), licence = 0 }), 'X-Driver-Age'), '17')
T.eq('85 is ok', hdr(elig({ dob = dob(85) }), 'X-Eligibility'), 'ok')
T.eq('86 is over-age', hdr(elig({ dob = dob(86) }), 'X-Eligibility'), 'over-age')
T.eq('a date that does not exist is dob-invalid', hdr(elig({ dob = '2000-02-31' }), 'X-Eligibility'), 'dob-invalid')
T.eq('the wrong format is dob-invalid', hdr(elig({ dob = '01/02/1990' }), 'X-Eligibility'), 'dob-invalid')
T.eq('an invalid date has age -1', hdr(elig({ dob = 'x' }), 'X-Driver-Age'), '-1')
T.eq('a licence held since age 17 is ok', hdr(elig({ dob = dob(30), licence = 13 }), 'X-Eligibility'), 'ok')
T.eq('a licence held longer than that is licence-history', hdr(elig({ dob = dob(30), licence = 14 }), 'X-Eligibility'), 'licence-history')
T.eq('3 convictions is ok', hdr(elig({ convictions = 3 }), 'X-Eligibility'), 'ok')
T.eq('4 convictions is convictions', hdr(elig({ convictions = 4 }), 'X-Eligibility'), 'convictions')
T.eq('a vehicle worth 100000 is ok', hdr(elig({ value = 100000 }), 'X-Eligibility'), 'ok')
T.eq('a vehicle worth more is vehicle-value', hdr(elig({ value = 100001 }), 'X-Eligibility'), 'vehicle-value')
T.eq('a 25 year old vehicle is ok', hdr(elig({ year = now.year - 25 }), 'X-Eligibility'), 'ok')
T.eq('a 26 year old vehicle is vehicle-age', hdr(elig({ year = now.year - 26 }), 'X-Eligibility'), 'vehicle-age')
T.eq('the first failing rule wins (age before convictions)',
  hdr(elig({ dob = dob(17), licence = 0, convictions = 9 }), 'X-Eligibility'), 'under-age')
T.eq('a forged X-Eligibility header is overwritten', hdr(elig({ dob = dob(17), licence = 0 }, { ['X-Eligibility'] = 'ok' }), 'X-Eligibility'), 'under-age')
T.eq('an empty body does not raise', hdr(H.run(E, { request = { body = {} } }), 'X-Eligibility'), 'dob-invalid')
T.eq('wrong types do not raise', hdr(H.run(E, { request = { body = { driver = 'x', vehicle = 5 } } }), 'X-Eligibility'), 'dob-invalid')

-- ---- rating --------------------------------------------------------------------------------------
-- comprehensive, value 10000: (420 + 80) x 1.00 x 0.94 = 470.00; monthly 470 x 1.1 / 12 = 43.08
c = rate()
T.eq('the reference quote is 470.00 a year', hdr(c, 'X-Premium-Annual'), '470.00')
T.eq('and 43.08 a month', hdr(c, 'X-Premium-Monthly'), '43.08')
T.eq('and is QUOTED', hdr(c, 'X-Quote-Status'), 'QUOTED')
T.eq('age 22 uses factor 180: 500 x 1.8 x 0.94', hdr(rate({}, 22), 'X-Premium-Annual'), '846.00')
T.eq('age 27 uses factor 130: 500 x 1.3 x 0.94', hdr(rate({}, 27), 'X-Premium-Annual'), '611.00')
T.eq('age 70 uses factor 125: 500 x 1.25 x 0.94', hdr(rate({}, 70), 'X-Premium-Annual'), '587.50')
T.eq('age 20 uses factor 220: 500 x 2.2 x 0.94', hdr(rate({}, 20), 'X-Premium-Annual'), '1034.00')
T.eq('age 65 is still factor 100', hdr(rate({}, 65), 'X-Premium-Annual'), '470.00')
T.eq('age 29 is still factor 130', hdr(rate({}, 29), 'X-Premium-Annual'), '611.00')
T.eq('each conviction adds 20 points: 500 x 1.2 x 0.94', hdr(rate({ convictions = 1 }), 'X-Premium-Annual'), '564.00')
T.eq('each claim adds 12 points: 500 x 1.24 x 0.94', hdr(rate({ claims = 2 }), 'X-Premium-Annual'), '582.80')
T.eq('under two years licensed adds 30 points: 500 x 1.3 x 0.94', hdr(rate({ licence = 1 }), 'X-Premium-Annual'), '611.00')
T.eq('third party, fire and theft: (310 + 50) x 0.94', hdr(rate({ cover = 'tpft' }), 'X-Premium-Annual'), '338.40')
T.eq('third party only has no vehicle loading: 240 x 0.94', hdr(rate({ cover = 'tpo' }), 'X-Premium-Annual'), '225.60')
T.eq('no excess gives no discount: 500', hdr(rate({ excess = 0 }), 'X-Premium-Annual'), '500.00')
T.eq('100 excess is 3% off: 485', hdr(rate({ excess = 100 }), 'X-Premium-Annual'), '485.00')
T.eq('500 excess is 10% off: 450', hdr(rate({ excess = 500 }), 'X-Premium-Annual'), '450.00')
T.eq('an unknown excess gives no discount', hdr(rate({ excess = 777 }), 'X-Premium-Annual'), '500.00')
c = rate({ value = 80000, dob = dob(19), licence = 1, convictions = 2, claims = 2 }, 19)
T.eq('a young driver of an expensive car is over the straight-through limit', hdr(c, 'X-Premium-Annual'), '3128.70')
T.eq('and is REFERRED', hdr(c, 'X-Quote-Status'), 'REFERRED')
c = rate({ value = 80000, dob = dob(35) }, 35)
T.eq('a high premium alone below the limit is QUOTED', hdr(c, 'X-Quote-Status'), 'QUOTED')
T.eq('an unknown cover is rated as comprehensive', hdr(rate({ cover = 'gold' }), 'X-Premium-Annual'), '470.00')
T.eq('a forged X-Quote-Status header is overwritten',
  hdr(H.run(R, { request = { body = quote({ value = 80000, dob = dob(19), licence = 1, convictions = 2, claims = 2 }),
    headers = { ['X-Driver-Age'] = '19', ['X-Quote-Status'] = 'QUOTED' } } }), 'X-Quote-Status'), 'REFERRED')
T.eq('an empty body does not raise', hdr(H.run(R, { request = { body = {} } }), 'X-Quote-Status'), 'QUOTED')
T.finish()
