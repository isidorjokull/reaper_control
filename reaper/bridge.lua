--[[
bridge.lua -- reaper_control job bridge.

A persistent ReaScript that runs inside REAPER and executes Lua jobs dropped
into a spool directory by the `rc` CLI. Start it once (Actions list, or via the
__startup.lua installed alongside it) and it keeps running for the life of the
REAPER session.

Protocol
  ~/.reaper_control/jobs/<id>.lua        job in   (written atomically)
  ~/.reaper_control/results/<id>.json    result out (written atomically)
  ~/.reaper_control/bridge.status        heartbeat, refreshed ~1/sec
  ~/.reaper_control/backups/             pre-change project snapshots
  ~/.reaper_control/logs/bridge.log      diagnostics

Every job runs on REAPER's main thread inside a named undo block, so one Cmd+Z
reverts a whole batch. See docs/PROTOCOL.md.
]]

local SCRIPT_DIR = debug.getinfo(1, 'S').source:match('@?(.*[/\\])')
local core = dofile(SCRIPT_DIR .. 'rc_core.lua')
local lib = dofile(SCRIPT_DIR .. 'rc_lib.lua')

----------------------------------------------------------------------
-- Configuration
----------------------------------------------------------------------

local HOME = os.getenv('HOME') or ''
local ROOT = HOME .. '/.reaper_control'
local JOBS = ROOT .. '/jobs'
local RESULTS = ROOT .. '/results'
local BACKUPS = ROOT .. '/backups'
local LOGS = ROOT .. '/logs'
local STATUS = ROOT .. '/bridge.status'
local LOGFILE = LOGS .. '/bridge.log'

local MAX_JOBS_PER_TICK = 4      -- keep the UI responsive under a burst
local HEARTBEAT_INTERVAL = 1.0   -- seconds
local BACKUP_INTERVAL = 300      -- seconds between project snapshots
local BACKUP_KEEP = 60           -- snapshots retained before pruning
local LOG_MAX_BYTES = 1024 * 1024

-- Re-launching the action terminates the previous instance instead of running
-- two loops against the same spool.
if reaper.set_action_options then reaper.set_action_options(1) end

----------------------------------------------------------------------
-- Small IO helpers
----------------------------------------------------------------------

local function ensure_dirs()
  for _, d in ipairs({ ROOT, JOBS, RESULTS, BACKUPS, LOGS }) do
    reaper.RecursiveCreateDirectory(d, 0)
  end
end

local function read_file(path)
  local f = io.open(path, 'rb')
  if not f then return nil end
  local data = f:read('a')
  f:close()
  return data
end

local function write_file(path, data)
  local f = io.open(path, 'wb')
  if not f then return false, 'cannot open ' .. path end
  f:write(data)
  f:close()
  return true
end

-- Write via a dot-prefixed temp file then rename. The reader ignores dotfiles,
-- so it can never observe a partially written result.
local function write_atomic(dir, name, data)
  local tmp = dir .. '/.tmp-' .. name
  local final = dir .. '/' .. name
  local ok, err = write_file(tmp, data)
  if not ok then return false, err end
  local renamed, rerr = os.rename(tmp, final)
  if not renamed then
    os.remove(tmp)
    return false, tostring(rerr)
  end
  return true
end

local function log(fmt, ...)
  local line = ('[%s] %s\n'):format(os.date('%Y-%m-%d %H:%M:%S'),
                                    select('#', ...) > 0 and fmt:format(...) or fmt)
  local f = io.open(LOGFILE, 'ab')
  if f then
    f:write(line)
    local size = f:seek()
    f:close()
    if size > LOG_MAX_BYTES then
      os.remove(LOGFILE .. '.1')
      os.rename(LOGFILE, LOGFILE .. '.1')
    end
  end
end

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------

local state = {
  started_at = os.time(),
  jobs_done = 0,
  jobs_failed = 0,
  last_heartbeat = -1,
  last_backup = nil,
  last_job_id = nil,
}

----------------------------------------------------------------------
-- Project backups
----------------------------------------------------------------------

-- Copy the project file as it exists on disk. This captures the last *saved*
-- state; edits since the last save are covered by the undo block instead.
-- Throttled, because a burst of jobs should not produce a burst of copies.
local function maybe_backup()
  local now = os.time()
  if not core.backup_due(state.last_backup, now, BACKUP_INTERVAL) then return nil end

  local _, projfn = reaper.EnumProjects(-1, '')
  if not projfn or projfn == '' then
    return nil, 'project has never been saved -- no backup taken'
  end

  local data = read_file(projfn)
  if not data then return nil, 'could not read ' .. projfn end

  local base = projfn:match('([^/\\]+)%.[Rr][Pp][Pp]$') or 'project'
  local name = ('%s-%s.rpp'):format(base, os.date('%Y%m%d-%H%M%S'))
  local ok, err = write_atomic(BACKUPS, name, data)
  if not ok then return nil, err end

  state.last_backup = now
  log('backup -> %s', name)
  return BACKUPS .. '/' .. name
end

-- Keep the backup directory from growing without bound.
local function prune_backups()
  local names = {}
  local i = 0
  while true do
    local n = reaper.EnumerateFiles(BACKUPS, i)
    if not n then break end
    if n:sub(-4) == '.rpp' then names[#names + 1] = n end
    i = i + 1
  end
  if #names <= BACKUP_KEEP then return end
  table.sort(names)  -- timestamped names sort chronologically
  for k = 1, #names - BACKUP_KEEP do
    os.remove(BACKUPS .. '/' .. names[k])
  end
end

----------------------------------------------------------------------
-- Job execution
----------------------------------------------------------------------

local function run_job(id, src)
  local headers = core.parse_headers(src)
  local readonly = core.truthy(headers.readonly)
  local desc = headers.desc
  if desc == nil or desc == '' then desc = 'reaper_control: ' .. id end

  local chunk, load_err = load(src, '=job:' .. id, 't')
  if not chunk then
    return core.err_result(id, 'syntax error: ' .. tostring(load_err), nil, { readonly = readonly })
  end

  -- Per-job facilities visible to the job body as globals.
  local logs = {}
  _G.RC = {
    id = id,
    desc = desc,
    readonly = readonly,
    version = core.VERSION,
    json = core.encode,
    log = function(...)
      local parts = {}
      for n = 1, select('#', ...) do parts[n] = tostring((select(n, ...))) end
      logs[#logs + 1] = table.concat(parts, '\t')
    end,
  }
  _G.L = lib

  local backup_path, backup_note
  if not readonly and not core.falsy(headers.backup) then
    backup_path, backup_note = maybe_backup()
    if backup_path then prune_backups() end
  end

  local started = reaper.time_precise()

  if not readonly then reaper.Undo_BeginBlock2(0) end
  reaper.PreventUIRefresh(1)

  local ok, result = xpcall(chunk, function(err)
    return { message = tostring(err), traceback = debug.traceback('', 2) }
  end)

  reaper.PreventUIRefresh(-1)
  if not readonly then
    reaper.Undo_EndBlock2(0, desc, -1)
    reaper.UpdateArrange()
  end

  local elapsed = (reaper.time_precise() - started) * 1000
  local extra = {
    elapsed_ms = math.floor(elapsed * 1000 + 0.5) / 1000,
    readonly = readonly,
    undo = (not readonly) and desc or nil,
    backup = backup_path,
    backup_note = backup_note,
    log = #logs > 0 and logs or nil,
  }

  if ok then
    return core.ok_result(id, result, extra)
  end
  return core.err_result(id, result.message, result.traceback, extra)
end

local function process_job(filename)
  local id = core.job_id_from_filename(filename)
  local path = JOBS .. '/' .. filename
  local src = read_file(path)

  -- Claim the job before running it. If a job hard-crashes REAPER, it must not
  -- be picked up again on the next launch and crash it a second time.
  os.remove(path)

  if not src then
    log('job %s vanished before it could be read', id)
    return
  end

  state.last_job_id = id
  local ok, envelope = pcall(run_job, id, src)
  if not ok then
    envelope = core.err_result(id, 'bridge failure: ' .. tostring(envelope))
  end

  if envelope.ok then
    state.jobs_done = state.jobs_done + 1
  else
    state.jobs_failed = state.jobs_failed + 1
    log('job %s failed: %s', id, tostring(envelope.error))
  end

  local wrote, werr = write_atomic(RESULTS, id .. '.json', core.encode(envelope))
  if not wrote then log('could not write result for %s: %s', id, tostring(werr)) end
end

local function pending_jobs()
  local names = {}
  local i = 0
  while true do
    local n = reaper.EnumerateFiles(JOBS, i)
    if not n then break end
    if core.is_job_filename(n) then names[#names + 1] = n end
    i = i + 1
  end
  table.sort(names)  -- ids are timestamp-prefixed, so this is FIFO
  return names
end

----------------------------------------------------------------------
-- Heartbeat
----------------------------------------------------------------------

local function heartbeat()
  local _, projfn = reaper.EnumProjects(-1, '')
  write_atomic(ROOT, 'bridge.status', core.encode({
    ok = true,
    version = core.VERSION,
    ts = os.time(),
    started_at = state.started_at,
    reaper = reaper.GetAppVersion(),
    project = reaper.GetProjectName(0, ''),
    project_path = projfn,
    jobs_done = state.jobs_done,
    jobs_failed = state.jobs_failed,
    last_job_id = state.last_job_id,
  }))
end

----------------------------------------------------------------------
-- Main loop
----------------------------------------------------------------------

local function pump()
  local now = reaper.time_precise()
  if now - state.last_heartbeat >= HEARTBEAT_INTERVAL then
    state.last_heartbeat = now
    heartbeat()
  end

  local jobs = pending_jobs()
  for n = 1, math.min(#jobs, MAX_JOBS_PER_TICK) do
    process_job(jobs[n])
  end
end

local function tick()
  -- One bad tick must never kill the loop; that is the difference between a
  -- bridge you trust and one you keep restarting.
  local ok, err = pcall(pump)
  if not ok then log('tick error: %s', tostring(err)) end
  reaper.defer(tick)
end

local function shutdown()
  os.remove(STATUS)
  log('bridge stopped (%d done, %d failed)', state.jobs_done, state.jobs_failed)
end

ensure_dirs()
log('bridge %s started, REAPER %s', core.VERSION, tostring(reaper.GetAppVersion()))
reaper.atexit(shutdown)
tick()
