-- Minimal stand-in for the Nano Gateway Lua runtime, so the scripts that are
-- deployed in the LuaScript policies can be unit tested on a laptop.
--
-- It implements only the surface the samples use, all of which was observed
-- on a live gateway (see the Lua worked-examples post):
--   context:get_message(name)   context:create_message(name)
--   context:get(key)            context:set(key, value)
--   message.status / message.headers:get,set / message.body:read,write
--   console.info / console.error / console.warn, json.encode
-- It is NOT the gateway. It cannot tell you that a script is valid Lua 5.1
-- for the gateway; run `luac5.1 -p` or deploy and call every operation.
local M = {}

local function lower(s) return type(s) == 'string' and string.lower(s) or s end

local function new_headers(init)
  local h = { map = {} }
  for k, v in pairs(init or {}) do h.map[lower(k)] = v end
  function h:get(name) return self.map[lower(name)] end
  function h:set(name, value) self.map[lower(name)] = value end
  return h
end

local function new_body(value)
  local b = { value = value }
  function b:read() return self.value end
  function b:write(v) self.value = v end
  return b
end

function M.message(spec)
  spec = spec or {}
  return { status = spec.status or 200,
           headers = new_headers(spec.headers),
           body = new_body(spec.body) }
end

-- Encode like the gateway does for `body:write(table)`: compact JSON, keys
-- sorted so that tests are stable, whole numbers without a decimal point.
local function encode(v)
  local t = type(v)
  if t == 'nil' then return 'null'
  elseif t == 'boolean' then return tostring(v)
  elseif t == 'number' then
    if v == math.floor(v) and math.abs(v) < 2^53 then return string.format('%d', v) end
    return string.format('%.14g', v)
  elseif t == 'string' then
    return '"' .. v:gsub('[%c"\\]', function(c)
      local map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
      return map[c] or string.format('\\u%04x', c:byte())
    end) .. '"'
  elseif t == 'table' then
    local n = 0
    for _ in pairs(v) do n = n + 1 end
    if n == #v then
      local parts = {}
      for i = 1, #v do parts[i] = encode(v[i]) end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = encode(k) .. ':' .. encode(v[k]) end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  error('cannot encode ' .. t)
end
M.encode = encode

-- spec = { request = {headers=, body=, status=}, vars = {} }
function M.new_context(spec)
  spec = spec or {}
  local ctx = { messages = {}, vars = spec.vars or {}, logs = {} }
  ctx.messages.request = M.message(spec.request or {})
  function ctx:get_message(name) return self.messages[name] end
  function ctx:create_message(name)
    self.messages[name] = M.message({})
    return self.messages[name]
  end
  function ctx:get(k) return self.vars[k] end
  function ctx:set(k, v) self.vars[k] = v end
  return ctx
end

-- Run a script file against a context. Returns the context, so the test can
-- inspect the request headers it changed and the response it created.
function M.run(path, spec)
  local f = assert(io.open(path, 'r'))
  local src = f:read('*a')
  f:close()
  local ctx = M.new_context(spec)
  local function log(level)
    return function(fmt, ...)
      local ok, line = pcall(string.format, fmt, ...)
      ctx.logs[#ctx.logs + 1] = level .. ' ' .. (ok and line or tostring(fmt))
    end
  end
  local env = setmetatable({
    context = ctx,
    console = { info = log('info'), warn = log('warn'), error = log('error'),
                debug = log('debug') },
    json = { encode = function(v) return encode(v) end },
  }, { __index = _G })
  local chunk, err = load(src, '=' .. path, 't', env)
  if not chunk then error('script does not compile: ' .. tostring(err), 0) end
  chunk()
  return ctx
end

return M
