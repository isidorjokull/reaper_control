-- Appends a temporary track so the caller can verify the undo point is named
-- from --desc. REAPER creates no undo point for a job that changes nothing, so
-- the probe has to make a real change. tests/undo_probe_cleanup.lua removes it.
reaper.InsertTrackAtIndex(L.track_count(), false)
L.set_track_name(L.track(L.track_count()), "RC UndoProbe")
return { tracks = L.track_count() }
