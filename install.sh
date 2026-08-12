#!/usr/bin/env bash
# Install reaper_control into REAPER.
#
# Symlinks rather than copies, so editing this repo updates what REAPER runs the
# next time the bridge restarts. Re-running is safe.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RES="${REAPER_RESOURCE_PATH:-$HOME/Library/Application Support/REAPER}"
SCRIPTS="$RES/Scripts"
TARGET="$SCRIPTS/reaper_control"
STARTUP="$SCRIPTS/__startup.lua"
SPOOL="$HOME/.reaper_control"

if [[ ! -d "$RES" ]]; then
  echo "error: REAPER resource path not found at $RES" >&2
  echo "       set REAPER_RESOURCE_PATH and re-run" >&2
  exit 1
fi

mkdir -p "$SCRIPTS" "$SPOOL"/{jobs,results,backups,logs}

# --- script directory ------------------------------------------------------
if [[ -L "$TARGET" ]]; then
  rm "$TARGET"
elif [[ -e "$TARGET" ]]; then
  echo "error: $TARGET exists and is not a symlink; move it aside first" >&2
  exit 1
fi
ln -s "$REPO/reaper" "$TARGET"
echo "linked  $TARGET -> $REPO/reaper"

# --- startup script --------------------------------------------------------
# Never clobber an existing startup script the user wrote themselves.
if [[ -L "$STARTUP" ]]; then
  rm "$STARTUP"
  ln -s "$REPO/reaper/__startup.lua" "$STARTUP"
  echo "linked  $STARTUP"
elif [[ -e "$STARTUP" ]]; then
  if grep -q "reaper_control/bridge.lua" "$STARTUP"; then
    echo "ok      $STARTUP already starts the bridge"
  else
    echo "WARNING $STARTUP exists and does not start the bridge." >&2
    echo "        Add this line to it yourself:" >&2
    echo "        dofile(debug.getinfo(1,'S').source:match('@?(.*[/\\\\])')..'reaper_control/bridge.lua')" >&2
  fi
else
  ln -s "$REPO/reaper/__startup.lua" "$STARTUP"
  echo "linked  $STARTUP"
fi

# --- CLI on PATH -----------------------------------------------------------
echo
echo "Add the CLI to your PATH:"
echo "    export PATH=\"$REPO/bin:\$PATH\""
echo
echo "One-time step inside REAPER (the bridge needs an action ID to be"
echo "restartable without relaunching REAPER):"
echo "    1. Actions > Show action list..."
echo "    2. New action... > Load ReaScript..."
echo "    3. Choose: $TARGET/bridge.lua"
echo "    4. Select 'Script: bridge.lua' and click Run"
echo
echo "Then verify with:  $REPO/bin/rc doctor"
