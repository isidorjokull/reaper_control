# reaper_control

Lets Claude drive a live REAPER session on this machine: rename clips, read
track names, move items, fire actions — anything the ReaScript API can do.

## How to run things

Always go through `bin/rc`. Never edit files under `~/.reaper_control/` by hand.

```bash
rc doctor                       # check the whole setup first if anything is odd
rc status                       # is the bridge alive?
rc tracks                       # track list (fast lane, no bridge needed)
rc transport                    # playhead + play state (fast lane)
rc snapshot --items             # full project state incl. every media item
rc eval 'return L.track_name(3)'           # inline Lua
rc eval - <<'LUA'                          # multi-line Lua via stdin
return #L.track_items(3)
LUA
rc run cookbook/rename_items_to_track.lua  # a file
```

**Prefer the fast lane** (`rc tracks`, `rc transport`) for cheap reads. It is one
HTTP call to REAPER's web API on :8080 and does not involve the bridge at all.
Only reach for `rc eval` when you need the real ReaScript API.

**Mark pure queries `--readonly`.** It skips the undo block and the project
backup, so browsing the session does not pollute the user's undo history.

```bash
rc eval --readonly 'return L.snapshot()'
rc eval --desc "Rename clips on Spøgelse" 'L.set_take_name(...)'
```

`--desc` becomes the undo point name the user sees in REAPER. Always set it on
anything that mutates — it is what they read when deciding whether to undo.

## Writing jobs

A job is a Lua chunk executed inside REAPER. Return a value and it comes back as
JSON. Two globals are pre-loaded:

- `L` — helpers from `reaper/rc_lib.lua` (1-based indices, item/take/track
  convenience). **Read that file before writing a job**; it usually already has
  what you need.
- `RC` — `RC.log(...)` for progress lines, plus `RC.id`, `RC.desc`.

Raw `reaper.*` is always available for anything `L` does not cover.

```lua
-- @desc: Rename items to their track name
local tr, idx, name = L.the_track("Spøgelse")
local renamed = 0
for i, item in ipairs(L.track_items(tr)) do
  L.set_take_name(item, string.format("%s-%02d", name, i))
  renamed = renamed + 1
end
return { track = name, renamed = renamed }
```

### Renaming clips — the verified recipe

This is the pattern that works. `cookbook/rename_clip.lua` is the runnable form.

```bash
rc eval --desc "Rename clip to Test" - <<'LUA'
local FROM, TO = '03-Spøgelse-260811_1529.wav', 'Test'
local hits = {}
for i = 1, L.track_count() do
  for n, item in ipairs(L.track_items(i)) do
    if L.take_name(item) == FROM then hits[#hits+1] = { item = item, track = L.track_name(i) } end
  end
end
if #hits == 0 then error('no clip named ' .. FROM, 0) end
if #hits > 1 then error(('%d clips share that name'):format(#hits), 0) end
L.set_take_name(hits[1].item, TO)
return { track = hits[1].track, from = FROM, to = L.take_name(hits[1].item) }
LUA
```

Four things that matter here:

1. **Rename the take, not the item.** `L.set_take_name` writes `P_NAME` on the
   active take, which is the label REAPER draws on the clip. There is no
   separate "item name" in REAPER — the take name *is* the clip name.
2. **The `.wav` on disk keeps its recorded filename.** If the user actually
   means renaming the file, that is a different and far more dangerous
   operation — confirm before touching audio on disk.
3. **Always guard on match count.** Recorded takes routinely share names;
   REAPER only appends `-01`, `-02` on collisions within one recording pass. An
   unguarded loop renames the wrong clip eventually.
4. **Do a `--readonly` search first** and show the user the matches with track
   and position. That is how you catch "there are 9 clips with this name" before
   you have written anything.

## Naming clips from a script (recurring job)

The user records theatre/dubbing sessions where each character has a track, the
clips are named with bare cue numbers (`1`, `8B`), and they want the clips
labelled with the lines. **This comes up repeatedly, for different characters.
Use `bin/name-clips` — do not hand-roll it again.**

```bash
# See what it would do (default; changes nothing)
name-clips --script show.pages --character Ole --track "Spog Ready" \
           --alias "Spøgelset"

# Write the names
name-clips --script show.pages --character Ole --track "Spog Ready" \
           --alias "Spøgelset" --apply

# Just read the script, no REAPER needed
name-clips --script show.pages --character Ole --track x --list-cues
```

### How the naming works

Clip `8B` on the track becomes `Ole8B: <first 6 words of cue Ole8B>`. Controlled
by `--format` (default `{character}{number}: {line}`) and `--words` (default 6).

A "word" is a token containing a letter or digit. Bare punctuation (`–`, `!`)
rides along without counting — that is what makes the user's own example come
out as `Ole8B: Chasse Pas de bourre – glissade -glissade`.

Stage directions in parentheses are stripped, including an unclosed `(` running
to end of line, as are page numbers trailing the text. Neither is spoken.

### Always run the dry run first and show the user the table

`--apply` is opt-in for a reason. Scripts are messy and the mismatches are the
interesting part. Report them explicitly rather than papering over them:

- **A clip with no cue in the script** — left alone. Tell the user; it usually
  means a take was recorded that never got written down.
- **A cue with no text** — left alone. The cue exists but the line is missing
  from that version of the script.
- **A cue with no clip** — reported as "cues in the script with no clip".

Ask before inventing a name for any of these. On the 2026-08-11 run the user
chose to leave all three unmatched clips (`4B`, `7`, `Ole Alle end`) untouched.

### Character names are not consistent in scripts

Cue 5 of the Ole track was written `Spøgelset 5`, not `Ole5` — the script used
the character's role name in one place. **Always check for a gap in the cue
numbering** and grep the script for the missing number before concluding the
line does not exist. Pass `--alias` for each spelling found.

### Reading .pages files

Modern `.pages` is IWA — compressed protobuf, with no plain-text or PDF payload
inside the zip. `name-clips` handles it by driving Pages to export a `.docx`,
which is faithful for text. If Pages is missing, ask the user to export by hand.

### Never open a dialog

**This is the one rule that can hang the bridge.** `defer` callbacks stop firing
while a modal dialog is up, so a job that opens one freezes the bridge until a
human clicks it away. Every subsequent `rc` command times out with "status is
stale", and nothing recovers on its own.

Do not call, from a job:

- `reaper.ShowMessageBox`, `reaper.GetUserInputs`, `reaper.GetUserFileNameForRead`
- `reaper.Main_SaveProject` on an untitled project (prompts for a filename)
- `reaper.Main_SaveProjectEx` with option flags — some prompt; `options=0` writes
  a copy without clearing the dirty flag, which is rarely what you want
- **Close current project tab (40860) on a project with unsaved changes** —
  pops "Save changes?"
- any action that prompts (render dialogs, import, consolidate…)

If the bridge goes stale, look at REAPER: there is almost certainly a dialog
waiting. Tell the user to dismiss it; you cannot do it from here.

### Rules

1. **Index base.** `L.*` is 1-based (matches the track numbers the user sees).
   Raw `reaper.*` is 0-based. Do not mix them up.
2. **Use `L.the_track(name)` for mutations.** It errors on zero or ambiguous
   matches instead of silently editing the wrong track.
3. **Return data, do not print.** `reaper.ShowConsoleMsg` goes to a window the
   user has to look at; a return value comes back to you as JSON.
4. **One job per logical change.** The bridge wraps each job in a single undo
   block, so a batch of 200 renames is one Cmd+Z. Splitting it into 200 jobs
   gives the user 200 undo steps to press.
5. **Never call `reaper.defer` from a job.** The job must return; a deferred
   callback outlives it and will never produce a result.
6. **Check before you destroy.** For anything that deletes or overwrites in
   bulk, run a `--readonly` pass first and show the user what would change.

## Safety model

Chosen deliberately by the user:

- Every mutating job runs inside one named REAPER undo block → one Cmd+Z reverts
  the whole batch.
- Before mutating jobs, the bridge copies the project file to
  `~/.reaper_control/backups/` (throttled to once per 5 min, last 60 kept).
  **This captures the last _saved_ state.** Unsaved edits are covered by undo,
  not by the backup — say so if the user asks how protected they are.

## Architecture

```
bin/rc  --job-->  ~/.reaper_control/jobs/     --polls 30Hz-->  reaper/bridge.lua
        <-json--  ~/.reaper_control/results/  <--writes------  (inside REAPER)
        fast lane: http://127.0.0.1:8080/_/  ·  OSC udp:8000
```

- `reaper/rc_core.lua` — pure helpers (JSON, headers). No `reaper.*`, so it is
  unit-testable with the standalone `lua` binary.
- `reaper/rc_lib.lua` — the `L` convenience layer.
- `reaper/bridge.lua` — the `defer` loop that executes jobs.
- `bin/rc` — the client. Python stdlib only, no dependencies, on purpose.

**Why not OSC for everything?** REAPER's OSC surface is a control-surface
protocol: transport, mixer, FX params, `/action/<id>`. It has no media-item
namespace at all, so clip names, item positions, and takes are unreachable
through it. Same ceiling on the web API. That is why the bridge exists. OSC is
still the right tool for transport nudges and firing actions — `rc action`,
`rc osc`.

## Tests

```bash
lua tests/test_rc_core.lua                      # pure Lua, no REAPER
python3 -m unittest discover -s tests           # CLI, no REAPER
tests/integration.sh                            # needs a live REAPER + bridge
```

Integration tests operate on a scratch project tab and never touch whatever the
user has open.

## Gotchas

- The bridge only picks up files not starting with `.` — writes are
  temp-then-rename so a half-written job is never executed. Preserve that if you
  touch the spool code.
- A job file is deleted *before* it runs. Deliberate: a job that hard-crashes
  REAPER must not be replayed on next launch.
- After `git pull`, restart the bridge (`rc start --force`) — REAPER has the old
  Lua loaded in memory.
- REAPER's Lua is 5.4. `math.type`, integer division, and goto are available.
