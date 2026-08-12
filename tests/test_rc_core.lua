-- Unit tests for rc_core.lua. Run with:  lua tests/test_rc_core.lua
-- No REAPER required -- that is the whole point of keeping rc_core pure.

local here = debug.getinfo(1, 'S').source:match('@?(.*[/\\])')
package.path = here .. '../reaper/?.lua;' .. package.path
local core = require('rc_core')

local failures, count = 0, 0

local function check(name, cond, detail)
  count = count + 1
  if cond then
    io.write('  ok   ', name, '\n')
  else
    failures = failures + 1
    io.write('  FAIL ', name, tostring(detail and ('  -- ' .. detail) or ''), '\n')
  end
end

local function eq(name, got, want)
  check(name, got == want, string.format('got %s, want %s', tostring(got), tostring(want)))
end

io.write('rc_core: json encoding\n')
eq('nil', core.encode(nil), 'null')
eq('true', core.encode(true), 'true')
eq('false', core.encode(false), 'false')
eq('integer', core.encode(42), '42')
eq('float', core.encode(1.5), '1.5')
eq('whole float', core.encode(3.0), '3')
eq('negative', core.encode(-7), '-7')
eq('nan', core.encode(0 / 0), 'null')
eq('inf', core.encode(math.huge), 'null')
eq('string', core.encode('hi'), '"hi"')
eq('quote escape', core.encode('a"b'), '"a\\"b"')
eq('backslash escape', core.encode('a\\b'), '"a\\\\b"')
eq('newline escape', core.encode('a\nb'), '"a\\nb"')
eq('control escape', core.encode('a\1b'), '"a\\u0001b"')

-- REAPER track names are UTF-8; the encoder must not mangle them.
eq('utf8 passthrough', core.encode('Sp\195\184gelse'), '"Sp\195\184gelse"')

eq('array', core.encode({ 1, 2, 3 }), '[1,2,3]')
eq('nested array', core.encode({ { 1 }, { 2 } }), '[[1],[2]]')
eq('object sorted', core.encode({ b = 2, a = 1 }), '{"a":1,"b":2}')
eq('mixed object', core.encode({ name = 'RK', idx = 1 }), '{"idx":1,"name":"RK"}')
-- Empty tables encode as [] rather than {}: jobs overwhelmingly return lists,
-- and a zero-match query should stay iterable on the client side.
eq('empty table', core.encode({}), '[]')
eq('array of objects', core.encode({ { n = 'a' } }), '[{"n":"a"}]')

-- Regression: an and/or key lookup silently turns every false into null, which
-- would corrupt booleans like item.muted and item.selected in every snapshot.
eq('false value in object', core.encode({ muted = false }), '{"muted":false}')
eq('false among others', core.encode({ a = false, b = true, c = 0 }),
   '{"a":false,"b":true,"c":0}')
eq('false in array', core.encode({ true, false, true }), '[true,false,true]')
eq('nested false', core.encode({ x = { ok = false } }), '{"x":{"ok":false}}')
check('function placeholder', core.encode(print) == '"<function>"')

do
  local cyc = {}
  cyc.self = cyc
  local ok = pcall(core.encode, cyc)
  check('cyclic rejected', not ok)
end

io.write('rc_core: is_array\n')
check('1..n is array', (core.is_array({ 'a', 'b' })))
check('holes not array', not (core.is_array({ [1] = 'a', [3] = 'c' })))
check('string keys not array', not (core.is_array({ x = 1 })))
check('zero index not array', not (core.is_array({ [0] = 'a' })))

io.write('rc_core: headers\n')
do
  local h = core.parse_headers('-- @desc: Rename stuff\n-- @readonly: true\nreturn 1\n')
  eq('desc', h.desc, 'Rename stuff')
  eq('readonly', h.readonly, 'true')
end
do
  -- A header-looking comment after real code must not be picked up.
  local h = core.parse_headers('return 1\n-- @desc: nope\n')
  eq('stops at code', h.desc, nil)
end
do
  local h = core.parse_headers('\n\n-- @backup: false\nreturn 1')
  eq('leading blanks ok', h.backup, 'false')
end
do
  local h = core.parse_headers('-- just a comment\nreturn 1')
  eq('plain comment ignored', h.desc, nil)
end
do
  local h = core.parse_headers('-- @DESC: Upper\nreturn 1')
  eq('key lowercased', h.desc, 'Upper')
end

io.write('rc_core: truthy/falsy\n')
check('truthy true', core.truthy('true'))
check('truthy 1', core.truthy('1'))
check('truthy yes', core.truthy('YES'))
check('truthy nil', not core.truthy(nil))
check('truthy false', not core.truthy('false'))
check('falsy false', core.falsy('false'))
check('falsy 0', core.falsy('0'))
check('falsy nil', not core.falsy(nil))

io.write('rc_core: job filenames\n')
check('accepts .lua', core.is_job_filename('20260811-abc.lua'))
check('rejects dotfile', not core.is_job_filename('.tmp-20260811-abc.lua'))
check('rejects non-lua', not core.is_job_filename('readme.txt'))
check('rejects nil', not core.is_job_filename(nil))
eq('id strip', core.job_id_from_filename('20260811-abc.lua'), '20260811-abc')

io.write('rc_core: results\n')
do
  local r = core.ok_result('j1', { 5 }, { elapsed_ms = 12 })
  check('ok flag', r.ok == true)
  eq('ok id', r.id, 'j1')
  eq('ok extra', r.elapsed_ms, 12)
  local e = core.err_result('j2', 'boom', 'tb')
  check('err flag', e.ok == false)
  eq('err message', e.error, 'boom')
end

io.write('rc_core: backup throttle\n')
check('first backup due', core.backup_due(nil, 1000, 300))
check('within interval not due', not core.backup_due(1000, 1100, 300))
check('after interval due', core.backup_due(1000, 1400, 300))

io.write(string.format('\n%d checks, %d failures\n', count, failures))
os.exit(failures == 0 and 0 or 1)
