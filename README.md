# reaper_control

Drive a live REAPER session from the command line — and let Claude drive it for
you. Rename clips from track names, move items, query the project, fire actions.

```bash
./install.sh
export PATH="$PWD/bin:$PATH"
rc doctor
```

## Why not just OSC?

REAPER's OSC surface is a *control-surface* protocol: transport, mixer, sends,
FX params, and `/action/<id>`. It has **no media-item namespace**, so clip
names, item positions, lengths and takes are unreachable through it — and the
web control API has the same ceiling.

So `rc` uses three transports, cheapest first:

| Transport | Used for | Needs bridge |
|---|---|---|
| Web API `:8080` | track list, transport state | no |
| OSC `:8000` | transport nudges, firing actions | no |
| Lua job bridge | everything else — the full ReaScript API | yes |

## Usage

```bash
rc tracks                                  # track list
rc transport                               # playhead + play state
rc snapshot --items                        # whole project as JSON
rc eval --readonly 'return L.snapshot()'   # arbitrary Lua, no undo point
rc eval --desc "Rename clips" 'L.set_take_name(...)'
rc run cookbook/rename_items_to_track.lua
rc action 40044                            # play/stop over OSC
rc logs -n 40
rc start --force                           # restart the bridge
```

Every mutating job runs in one named REAPER undo block, so a 200-item rename is
a single Cmd+Z. Project snapshots land in `~/.reaper_control/backups/`.

## Layout

    bin/rc                 CLI (Python stdlib only)
    reaper/bridge.lua      the defer loop that runs inside REAPER
    reaper/rc_lib.lua      the `L` convenience layer jobs get for free
    reaper/rc_core.lua     pure helpers (JSON, headers) — unit-testable
    cookbook/              worked examples
    docs/PROTOCOL.md       the job/result wire format

## Tests

```bash
lua tests/test_rc_core.lua              # no REAPER needed
python3 -m unittest discover -s tests   # no REAPER needed
tests/integration.sh                    # live REAPER + bridge
```
# reaper_control
