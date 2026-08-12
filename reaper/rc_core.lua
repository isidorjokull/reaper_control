--[[
rc_core.lua -- pure helpers for the reaper_control bridge.

Deliberately contains NO reaper.* calls so it can be loaded and unit-tested by a
standalone lua interpreter (see tests/test_rc_core.lua). Everything that touches
REAPER lives in bridge.lua.
]]

local M = {}

M.VERSION = "1.0.0"

----------------------------------------------------------------------
-- JSON encoding
----------------------------------------------------------------------

local ESCAPES = {
  ['"'] = '\\"',
  ['\\'] = '\\\\',
  ['\b'] = '\\b',
  ['\f'] = '\\f',
  ['\n'] = '\\n',
  ['\r'] = '\\r',
  ['\t'] = '\\t',
}

-- Escape a Lua string into a JSON string literal. Bytes >= 0x20 pass through
-- untouched, which keeps REAPER's UTF-8 track names (æ, ø, å) intact.
function M.escape_string(s)
  return (s:gsub('[%z\1-\31\\"]', function(c)
    return ESCAPES[c] or string.format('\\u%04x', c:byte())
  end))
end

local function encode_number(v)
  if v ~= v then return 'null' end                    -- NaN
  if v == math.huge or v == -math.huge then return 'null' end
  if math.type and math.type(v) == 'integer' then
    return string.format('%d', v)
  end
  if v == math.floor(v) and math.abs(v) < 1e15 then
    return string.format('%d', v)
  end
  return (string.format('%.17g', v))
end

-- A table is treated as a JSON array when its keys are exactly 1..n. The empty
-- table counts as an array (encodes to []) -- see the note in the tests.
function M.is_array(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= 'number' then return false end
    if k % 1 ~= 0 or k < 1 then return false end
    n = n + 1
  end
  for i = 1, n do
    if t[i] == nil then return false end
  end
  return true, n
end

local encode_value

local function encode_table(v, depth, seen)
  if depth > 64 then error('json: nesting too deep', 0) end
  if seen[v] then error('json: cyclic reference', 0) end
  seen[v] = true

  local out
  local arr, n = M.is_array(v)
  if arr then
    local parts = {}
    for i = 1, n do
      parts[i] = encode_value(v[i], depth + 1, seen)
    end
    out = '[' .. table.concat(parts, ',') .. ']'
  else
    -- Sort keys so output is deterministic and diffable.
    local keys = {}
    for k in pairs(v) do
      if type(k) == 'string' or type(k) == 'number' then
        keys[#keys + 1] = tostring(k)
      end
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
      -- Deliberately not an `and/or` chain: that idiom cannot carry a `false`
      -- value through, and would silently encode every false as null.
      local val = v[k]
      if val == nil then val = v[tonumber(k)] end
      parts[#parts + 1] = '"' .. M.escape_string(k) .. '":' .. encode_value(val, depth + 1, seen)
    end
    out = '{' .. table.concat(parts, ',') .. '}'
  end

  seen[v] = nil
  return out
end

encode_value = function(v, depth, seen)
  local t = type(v)
  if v == nil then return 'null' end
  if t == 'boolean' then return v and 'true' or 'false' end
  if t == 'number' then return encode_number(v) end
  if t == 'string' then return '"' .. M.escape_string(v) .. '"' end
  if t == 'table' then return encode_table(v, depth, seen) end
  -- functions, userdata, threads: describe rather than fail, so a job that
  -- accidentally returns a MediaItem still produces a readable result.
  return '"<' .. t .. '>"'
end

function M.encode(v)
  return encode_value(v, 0, {})
end

----------------------------------------------------------------------
-- Job headers
----------------------------------------------------------------------

-- Jobs may carry metadata in leading comment lines:
--   -- @desc: Rename items on Spogelse
--   -- @readonly: true
--   -- @backup: false
-- Parsing stops at the first line that is not a comment or blank, so headers
-- can never be picked up from comments buried inside the job body.
function M.parse_headers(src)
  local h = {}
  for line in (src .. '\n'):gmatch('(.-)\r?\n') do
    local trimmed = line:match('^%s*(.-)%s*$')
    if trimmed == '' then
      -- keep scanning
    elseif trimmed:sub(1, 2) == '--' then
      local key, value = trimmed:match('^%-%-%s*@([%w_]+)%s*:%s*(.-)%s*$')
      if key then h[key:lower()] = value end
    else
      break
    end
  end
  return h
end

function M.truthy(v)
  if v == nil then return false end
  v = tostring(v):lower()
  return v == 'true' or v == '1' or v == 'yes' or v == 'on'
end

function M.falsy(v)
  if v == nil then return false end
  v = tostring(v):lower()
  return v == 'false' or v == '0' or v == 'no' or v == 'off'
end

----------------------------------------------------------------------
-- Result envelopes
----------------------------------------------------------------------

function M.ok_result(id, value, extra)
  local r = { id = id, ok = true, value = value }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end

function M.err_result(id, message, traceback, extra)
  local r = { id = id, ok = false, error = message, traceback = traceback }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end

----------------------------------------------------------------------
-- Misc
----------------------------------------------------------------------

-- Job files are picked up in filename order; anything starting with a dot is a
-- partially written temp file and must be ignored (see the atomic-rename
-- protocol in bin/rc).
function M.is_job_filename(name)
  if type(name) ~= 'string' then return false end
  if name:sub(1, 1) == '.' then return false end
  return name:sub(-4) == '.lua'
end

function M.job_id_from_filename(name)
  return (name:gsub('%.lua$', ''))
end

-- Decide whether a backup is due. Returns true when we have never backed up in
-- this bridge session, or when the throttle interval has elapsed.
function M.backup_due(last_backup_time, now, interval)
  if last_backup_time == nil then return true end
  return (now - last_backup_time) >= (interval or 300)
end

return M
