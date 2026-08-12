-- @desc: Nudge selected items
--
-- Shifts every selected item by DELTA seconds. Negative moves earlier; items
-- are clamped at zero so nothing falls off the front of the timeline.
--
--   rc run cookbook/nudge_selected.lua

local DELTA = 0.25

local items = L.selected_items()
if #items == 0 then error('no items selected', 0) end

local moved = {}
for _, item in ipairs(items) do
  local before = reaper.GetMediaItemInfo_Value(item, 'D_POSITION')
  local after = L.nudge_item(item, DELTA)
  moved[#moved + 1] = { name = L.take_name(item), from = before, to = after }
end
return { delta = DELTA, moved = moved }
