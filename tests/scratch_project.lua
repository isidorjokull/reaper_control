-- @desc: reaper_control self-test
--
-- Exercises rc_lib against the live REAPER.
--
-- Isolation strategy: a temporary track appended at the END of the current
-- project, removed again before returning, wrapped so cleanup runs on the error
-- path too. Net change to the project is zero, and the whole thing is one undo
-- point.
--
-- It deliberately does NOT use a separate project tab. Closing a tab that has
-- unsaved changes pops a "Save changes?" modal, and a modal stops defer
-- callbacks -- which freezes the bridge until a human clicks it away. No job
-- should ever be able to open a dialog. See CLAUDE.md, "Never open a dialog".
--
--   rc run tests/scratch_project.lua

local checks = {}
local function check(name, cond, detail)
  checks[#checks + 1] = { name = name, ok = cond and true or false, detail = tostring(detail) }
end

local tracks_before = L.track_count()
local items_before = reaper.CountMediaItems(0)

reaper.InsertTrackAtIndex(tracks_before, false)
local idx = tracks_before + 1
local tr = L.track(idx)

local ok, err = pcall(function()
  L.set_track_name(tr, "RC SelfTest")
  check("track name round trip", L.track_name(tr) == "RC SelfTest", L.track_name(tr))
  check("track count grew by one", L.track_count() == tracks_before + 1, L.track_count())
  check("track() is 1-based", L.track(idx) == tr)

  local item = reaper.AddMediaItemToTrack(tr)
  reaper.AddTakeToMediaItem(item)
  reaper.SetMediaItemInfo_Value(item, "D_POSITION", 5.0)
  reaper.SetMediaItemInfo_Value(item, "D_LENGTH", 2.0)

  L.set_take_name(item, "Clip A")
  check("take name round trip", L.take_name(item) == "Clip A", L.take_name(item))

  local items = L.track_items(tr)
  check("track_items finds it", #items == 1, #items)

  local info = L.item_info(items[1], idx)
  check("item position", math.abs(info.pos - 5.0) < 1e-9, info.pos)
  check("item end", math.abs(info["end"] - 7.0) < 1e-9, info["end"])
  check("item muted is false not nil", info.muted == false, tostring(info.muted))

  L.move_item(item, 12.5)
  check("move_item", math.abs(reaper.GetMediaItemInfo_Value(item, "D_POSITION") - 12.5) < 1e-9)

  L.nudge_item(item, -2.5)
  check("nudge_item", math.abs(reaper.GetMediaItemInfo_Value(item, "D_POSITION") - 10.0) < 1e-9)

  L.move_item(item, -99)
  check("move clamps at zero", reaper.GetMediaItemInfo_Value(item, "D_POSITION") == 0)

  -- Renaming a clip from its track name: the flagship use case.
  L.set_take_name(item, ("%s %02d"):format(L.track_name(tr), 1))
  check("rename from track name", L.take_name(item) == "RC SelfTest 01", L.take_name(item))

  -- the_track must refuse rather than guess.
  check("the_track errors on miss", not pcall(L.the_track, "NoSuchTrackAnywhere"))
  check("the_track finds by name", (select(3, L.the_track("RC SelfTest"))) == "RC SelfTest")
  check("find_tracks substring", #L.find_tracks("rc selftest", true) >= 1)

  local snap = L.snapshot(true)
  check("snapshot covers every track", #snap.tracks == L.track_count(), #snap.tracks)
  check("snapshot has our item", #snap.tracks[idx].items == 1)

  check("action lookup", L.action(40044) == 40044)
end)

-- Cleanup runs on both paths: a failed assertion must not leave a track behind.
reaper.DeleteTrack(tr)

check("track count restored", L.track_count() == tracks_before, L.track_count())
check("item count restored", reaper.CountMediaItems(0) == items_before,
      reaper.CountMediaItems(0))
if not ok then check("body ran without error", false, err) end

local failed = {}
for _, c in ipairs(checks) do
  if not c.ok then failed[#failed + 1] = c.name .. " (" .. c.detail .. ")" end
end
return { total = #checks, failed = failed }
