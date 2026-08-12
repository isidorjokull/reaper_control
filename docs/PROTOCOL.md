# The job protocol

The bridge and the CLI communicate through a spool directory. There is no
socket, no port, and no daemon outside REAPER.

```
~/.reaper_control/
  jobs/<id>.lua          job in    (written by rc, deleted by the bridge)
  results/<id>.json      result out (written by the bridge, deleted by rc)
  bridge.status          heartbeat JSON, rewritten ~1/sec
  backups/               pre-change project snapshots
  logs/bridge.log        bridge diagnostics, rotated at 1 MB
```

## Why files instead of a socket

ReaScript API calls are only legal on REAPER's main thread. A Lua script inside
REAPER cannot open a listening socket, and even if it could, the callback would
arrive on the wrong thread. The one thing REAPER does give you is
`reaper.defer(fn)` — a callback that runs on the main thread once per UI frame.
So the bridge is a `defer` loop that polls a directory, and the filesystem is
the message broker.

## Atomicity

Both sides write to a dot-prefixed temp file and then `rename()` it into place.
`rename` is atomic within a filesystem, and both readers skip dotfiles, so
neither side can ever observe a partially written file. That is the entire
locking protocol.

## Ordering

Job IDs are `YYYYMMDDThhmmss-microseconds-random4`. Lexicographic order equals
chronological order, so the bridge's plain `table.sort` of filenames is a FIFO
queue. It drains at most 4 jobs per tick to keep the UI responsive under a burst.

## Job format

A job is a Lua chunk. Leading comment lines may carry metadata; parsing stops at
the first line that is neither blank nor a comment, so a header-looking comment
inside the body is never picked up.

```lua
-- @desc: Rename items on Spøgelse    undo point name shown in REAPER
-- @readonly: true                    skip the undo block and the backup
-- @backup: false                     skip the backup only

return { ok = true }
```

Two globals are injected before the chunk runs:

- `L` — the helper layer from `rc_lib.lua`
- `RC` — `RC.log(...)`, `RC.id`, `RC.desc`, `RC.json`, `RC.version`

## Result format

```json
{
  "id": "20260811T174233-004211-9f3c",
  "ok": true,
  "value": { "renamed": 12 },
  "elapsed_ms": 3.412,
  "readonly": false,
  "undo": "Rename items on Spøgelse",
  "backup": "/Users/you/.reaper_control/backups/Song-20260811-174233.rpp",
  "log": ["renamed Clip A -> Spøgelse 01"]
}
```

On failure:

```json
{
  "id": "...",
  "ok": false,
  "error": "no track matching \"Sp0gelse\"",
  "traceback": "stack traceback: ...",
  "elapsed_ms": 0.21
}
```

`value` is whatever the chunk returned, encoded by `rc_core.encode`. Empty
tables encode as `[]`. Values the encoder cannot represent (functions,
userdata such as a raw `MediaItem`) become `"<userdata>"` rather than failing
the whole job.

## Lifecycle guarantees

- A job file is deleted **before** the chunk runs. A job that hard-crashes
  REAPER therefore costs one job, not a crash loop on every relaunch.
- The chunk runs under `xpcall` with a traceback handler; the tick that calls it
  runs under `pcall`. A failing job can never stop the loop.
- `PreventUIRefresh` and the undo block are closed on both the success and the
  error path.
- The bridge removes `bridge.status` via `reaper.atexit`, so a clean REAPER quit
  leaves no misleading heartbeat.
- If the CLI times out it withdraws the job file, so an abandoned job cannot
  execute later against a project that has since changed.

## Modal dialogs freeze the bridge

`defer` callbacks do not fire while a modal dialog is open in REAPER. A job that
opens one therefore stops the loop dead: the heartbeat goes stale, every pending
job sits unprocessed, and the CLI times out with "bridge last responded Ns ago".
Nothing recovers until a human dismisses the dialog.

There is no way for the bridge to defend itself against this — by the time the
dialog is up, the code that would close it cannot run. The only defence is not
calling anything that prompts. See CLAUDE.md, "Never open a dialog", for the
list.

This is also why the test suite works inside a temporary track in the current
project rather than a separate project tab: closing a tab with unsaved changes
prompts, and a test that can hang the bridge is worse than no test.

## Backups

Before a mutating job, the bridge copies the project `.rpp` into `backups/`,
throttled to once per 5 minutes, keeping the newest 60.

This captures the last **saved** state of the project. Edits made since the last
save are covered by the undo block, not by the backup. If the project has never
been saved, no backup is taken and `backup_note` explains why.
