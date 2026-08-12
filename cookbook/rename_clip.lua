-- @desc: Rename clip
--
-- Renames one clip, matched by its exact current name, anywhere in the project.
-- This is the verified recipe -- it renames the TAKE, which is the label REAPER
-- draws on the item in the arrange view. The .wav file on disk is not touched.
--
-- Refuses to act on zero or multiple matches: recorded takes very often share a
-- name (REAPER only appends -01, -02 when a name would collide within a single
-- recording pass), so an unguarded rename hits the wrong clip sooner or later.
--
--   rc run cookbook/rename_clip.lua

local FROM = '03-Spøgelse-260811_1529.wav'
local TO = 'Test'

local hits = {}
for i = 1, L.track_count() do
  for n, item in ipairs(L.track_items(i)) do
    if L.take_name(item) == FROM then
      hits[#hits + 1] = {
        item = item,
        track = L.track_name(i),
        n = n,
        pos = reaper.GetMediaItemInfo_Value(item, 'D_POSITION'),
      }
    end
  end
end

if #hits == 0 then
  error(('no clip named %q'):format(FROM), 0)
end

if #hits > 1 then
  local where = {}
  for _, h in ipairs(hits) do
    where[#where + 1] = ('%s item %d @ %.2fs'):format(h.track, h.n, h.pos)
  end
  error(('%d clips are named %q (%s) -- narrow it down by track or position')
        :format(#hits, FROM, table.concat(where, '; ')), 0)
end

L.set_take_name(hits[1].item, TO)

return {
  track = hits[1].track,
  pos = hits[1].pos,
  from = FROM,
  to = L.take_name(hits[1].item),  -- read back, do not assume the write took
}
