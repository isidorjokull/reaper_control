-- @desc: Remove reaper_control undo probe
-- Removes the temporary track left by tests/undo_probe.lua.
local hits = L.find_tracks("RC UndoProbe")
for _, h in ipairs(hits) do reaper.DeleteTrack(h.track) end
return { removed = #hits, tracks = L.track_count() }
