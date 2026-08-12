--[[
rc_lib.lua -- convenience layer over the raw ReaScript API.

Loaded by bridge.lua and exposed to every job as the global `L`. Jobs can always
fall back to raw reaper.* calls; this just removes the boilerplate that would
otherwise appear in every single job (walking tracks, walking items, reading and
writing take names).

Index convention: everything here is 1-based to match Lua, while the raw REAPER
API is 0-based. The `idx` field on returned tables is the 1-based number you see
in REAPER's track panel.
]]

local L = {}

----------------------------------------------------------------------
-- Tracks
----------------------------------------------------------------------

-- Raw MediaTrack for a 1-based track index.
function L.track(idx)
  return reaper.GetTrack(0, idx - 1)
end

function L.track_count()
  return reaper.CountTracks(0)
end

function L.track_name(tr)
  if type(tr) == 'number' then tr = L.track(tr) end
  if not tr then return nil end
  local _, name = reaper.GetSetMediaTrackInfo_String(tr, 'P_NAME', '', false)
  return name
end

function L.set_track_name(tr, name)
  if type(tr) == 'number' then tr = L.track(tr) end
  if not tr then return false end
  return reaper.GetSetMediaTrackInfo_String(tr, 'P_NAME', name, true)
end

-- Find tracks by name. Exact match by default; set `pattern` true to treat the
-- needle as a Lua pattern. Matching is case-insensitive either way.
function L.find_tracks(needle, pattern)
  local out = {}
  local lowered = needle:lower()
  for i = 1, L.track_count() do
    local name = L.track_name(i) or ''
    local hit
    if pattern then
      hit = name:lower():find(lowered) ~= nil
    else
      hit = name:lower() == lowered
    end
    if hit then out[#out + 1] = { idx = i, name = name, track = L.track(i) } end
  end
  return out
end

-- Exactly one track by name, or an error naming the ambiguity. Jobs that mutate
-- should prefer this over find_tracks so a typo fails loudly instead of
-- silently editing the wrong track.
function L.the_track(needle)
  local hits = L.find_tracks(needle)
  if #hits == 0 then
    hits = L.find_tracks(needle, true)
  end
  if #hits == 0 then error(('no track matching %q'):format(needle), 0) end
  if #hits > 1 then
    local names = {}
    for _, h in ipairs(hits) do names[#names + 1] = ('%d:%s'):format(h.idx, h.name) end
    error(('%d tracks match %q (%s)'):format(#hits, needle, table.concat(names, ', ')), 0)
  end
  return hits[1].track, hits[1].idx, hits[1].name
end

function L.selected_tracks()
  local out = {}
  for i = 0, reaper.CountSelectedTracks(0) - 1 do
    local tr = reaper.GetSelectedTrack(0, i)
    out[#out + 1] = { track = tr, name = L.track_name(tr),
                      idx = math.floor(reaper.GetMediaTrackInfo_Value(tr, 'IP_TRACKNUMBER')) }
  end
  return out
end

----------------------------------------------------------------------
-- Items and takes
----------------------------------------------------------------------

function L.take_name(item)
  local take = reaper.GetActiveTake(item)
  if not take then return nil end
  local _, name = reaper.GetSetMediaItemTakeInfo_String(take, 'P_NAME', '', false)
  return name
end

function L.set_take_name(item, name)
  local take = reaper.GetActiveTake(item)
  if not take then return false end
  return reaper.GetSetMediaItemTakeInfo_String(take, 'P_NAME', name, true)
end

-- Plain description of one item: enough to reason about without another round
-- trip, cheap enough to return for a whole track.
function L.item_info(item, track_idx)
  local pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION')
  local len = reaper.GetMediaItemInfo_Value(item, 'D_LENGTH')
  return {
    name = L.take_name(item),
    pos = pos,
    length = len,
    ['end'] = pos + len,
    muted = reaper.GetMediaItemInfo_Value(item, 'B_MUTE') == 1,
    selected = reaper.IsMediaItemSelected(item),
    track = track_idx,
  }
end

-- All items on a track, in timeline order. Accepts a MediaTrack or 1-based index.
function L.track_items(tr)
  local idx
  if type(tr) == 'number' then idx, tr = tr, L.track(tr) end
  local out = {}
  if not tr then return out end
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    out[#out + 1] = reaper.GetTrackMediaItem(tr, i)
  end
  return out, idx
end

function L.selected_items()
  local out = {}
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    out[#out + 1] = reaper.GetSelectedMediaItem(0, i)
  end
  return out
end

-- Move an item to an absolute position (seconds), clamped at zero. Returns the
-- position actually applied.
function L.move_item(item, pos)
  if pos < 0 then pos = 0 end
  reaper.SetMediaItemInfo_Value(item, 'D_POSITION', pos)
  return pos
end

function L.nudge_item(item, delta)
  local pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION')
  return L.move_item(item, pos + delta)
end

----------------------------------------------------------------------
-- Whole-project snapshots
----------------------------------------------------------------------

-- Everything worth knowing about the project in one call. `with_items` is off
-- by default because a big session can have thousands of items.
function L.snapshot(with_items)
  local tracks = {}
  for i = 1, L.track_count() do
    local tr = L.track(i)
    local entry = {
      idx = i,
      name = L.track_name(tr),
      item_count = reaper.CountTrackMediaItems(tr),
      muted = reaper.GetMediaTrackInfo_Value(tr, 'B_MUTE') == 1,
      soloed = reaper.GetMediaTrackInfo_Value(tr, 'I_SOLO') > 0,
      selected = reaper.IsTrackSelected(tr),
    }
    if with_items then
      local items = {}
      for j, item in ipairs(L.track_items(tr)) do
        items[j] = L.item_info(item, i)
      end
      entry.items = items
    end
    tracks[#tracks + 1] = entry
  end
  local _, projfn = reaper.EnumProjects(-1, '')
  return {
    project = reaper.GetProjectName(0, ''),
    path = projfn,
    track_count = #tracks,
    cursor = reaper.GetCursorPosition(),
    playstate = reaper.GetPlayState(),
    tracks = tracks,
  }
end

----------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------

-- Run an action by numeric ID or by named command ID ("_SWS_...").
function L.action(id, proj)
  if type(id) == 'string' then
    local num = reaper.NamedCommandLookup(id)
    if num == 0 then error(('unknown action %q'):format(id), 0) end
    id = num
  end
  reaper.Main_OnCommand(id, 0, proj)
  return id
end

return L
