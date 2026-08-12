--[[
__startup.lua -- runs automatically when REAPER launches.

Installed by install.sh into REAPER's Scripts directory. Its only job is to
bring the reaper_control bridge up so the `rc` CLI works from the moment REAPER
is open, without anyone having to remember to start it.

If you have your own startup script, merge the dofile line below into it rather
than letting install.sh overwrite yours -- REAPER only runs one __startup.lua.
]]

local ok, err = pcall(function()
  local dir = debug.getinfo(1, 'S').source:match('@?(.*[/\\])')
  dofile(dir .. 'reaper_control/bridge.lua')
end)

if not ok then
  reaper.ShowConsoleMsg('reaper_control: bridge failed to start\n' .. tostring(err) .. '\n')
end
