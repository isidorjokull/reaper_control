-- @desc: List items
-- @readonly: true
--
-- Every item in the project with name, position and length. Pure query: no undo
-- point, no backup.
--
--   rc run cookbook/list_items.lua --readonly

local out = {}
for i = 1, L.track_count() do
  local tr = L.track(i)
  for _, item in ipairs(L.track_items(tr)) do
    out[#out + 1] = L.item_info(item, i)
  end
end
table.sort(out, function(a, b) return a.pos < b.pos end)
return out
