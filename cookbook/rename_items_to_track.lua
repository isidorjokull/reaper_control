-- @desc: Rename items to their track name
--
-- Renames every media item on a track to "<track name> NN", numbered in
-- timeline order. Edit TRACK below, or leave it nil to act on selected items.
--
--   rc run cookbook/rename_items_to_track.lua

local TRACK = nil          -- e.g. "Spøgelse"; nil = use the current selection
local PATTERN = '%s %02d'  -- track name, index

local renamed = {}

local function rename(item, name, n)
  local before = L.take_name(item)
  local after = PATTERN:format(name, n)
  if before ~= after then
    L.set_take_name(item, after)
    renamed[#renamed + 1] = { from = before, to = after }
  end
end

if TRACK then
  local tr, _, name = L.the_track(TRACK)
  for i, item in ipairs(L.track_items(tr)) do
    rename(item, name, i)
  end
else
  local items = L.selected_items()
  if #items == 0 then error('nothing selected and TRACK is nil', 0) end
  -- Group by track so numbering restarts per track.
  local counters = {}
  for _, item in ipairs(items) do
    local tr = reaper.GetMediaItemTrack(item)
    counters[tr] = (counters[tr] or 0) + 1
    rename(item, L.track_name(tr) or 'Item', counters[tr])
  end
end

return { count = #renamed, renamed = renamed }
