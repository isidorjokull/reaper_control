#!/usr/bin/env bash
# End-to-end tests against a live REAPER with the bridge running.
#
#   tests/integration.sh
#
# All mutations happen in a scratch project tab that is undone and closed at the
# end, so whatever the user has open is never touched.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RC="$REPO/bin/rc"
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
bad()  { echo "  FAIL $1${2:+  -- $2}"; fail=$((fail + 1)); }

expect_json() {  # label, expected, actual
  if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "got '$3', want '$2'"; fi
}

echo "integration: preflight"
if ! "$RC" status >/dev/null 2>&1; then
  echo "  bridge is not running. Start it with: rc start" >&2
  exit 1
fi
ok "bridge is alive"

echo "integration: round trip"
expect_json "returns a number" "7" "$("$RC" eval --readonly 'return 3 + 4' 2>/dev/null)"
expect_json "returns a string" '"hi"' "$("$RC" eval --readonly 'return "hi"' 2>/dev/null)"
expect_json "returns nothing" "" "$("$RC" eval --readonly 'return nil' 2>/dev/null)"

# UTF-8 must survive CLI -> job file -> Lua -> JSON -> CLI.
expect_json "utf8 round trip" '"Spøgelse"' \
  "$("$RC" eval --readonly 'return "Spøgelse"' 2>/dev/null)"

echo "integration: error handling"
if "$RC" eval --readonly 'error("boom")' >/dev/null 2>&1; then
  bad "runtime error exits nonzero"
else
  ok "runtime error exits nonzero"
fi
if "$RC" eval --readonly 'this is not lua' >/dev/null 2>&1; then
  bad "syntax error exits nonzero"
else
  ok "syntax error exits nonzero"
fi
# Capture first: with `set -o pipefail` a pipeline would report rc's (correct)
# nonzero exit rather than grep's match.
err_output="$("$RC" eval --readonly 'error("boom")' 2>&1)"
if grep -q "boom" <<<"$err_output"; then
  ok "error message is reported"
else
  bad "error message is reported" "$err_output"
fi

echo "integration: reading the live session"
if "$RC" tracks 2>/dev/null | grep -q '"idx"'; then
  ok "fast-lane track list"
else
  bad "fast-lane track list"
fi
if "$RC" snapshot 2>/dev/null | grep -q '"track_count"'; then
  ok "bridge snapshot"
else
  bad "bridge snapshot"
fi

echo "integration: rc_lib self-test"
# Uses a temporary track in the CURRENT project, removed again before returning.
# No project tabs: closing a dirty tab pops a modal, and a modal freezes the
# bridge. See tests/scratch_project.lua.
result="$("$RC" run "$REPO/tests/scratch_project.lua" --no-backup 2>&1)"
if grep -q '"failed": \[\]' <<<"$result"; then
  total="$(sed -n 's/.*"total": \([0-9]*\).*/\1/p' <<<"$result")"
  ok "self-test (${total:-?} assertions)"
else
  bad "self-test" "$(tr '\n' ' ' <<<"$result")"
fi

echo "integration: undo naming"
if "$RC" run "$REPO/tests/undo_probe.lua" --no-backup --desc "rc undo probe" >/dev/null 2>&1; then
  undo_name="$("$RC" eval --readonly 'return reaper.Undo_CanUndo2(0)' 2>/dev/null)"
  if grep -q "rc undo probe" <<<"$undo_name"; then
    ok "undo point carries --desc"
  else
    bad "undo point carries --desc" "top of undo stack is ${undo_name:-<empty>}"
  fi
  if "$RC" run "$REPO/tests/undo_probe_cleanup.lua" --no-backup 2>/dev/null \
     | grep -q '"removed": 1'; then
    ok "undo probe track removed"
  else
    bad "undo probe track removed"
  fi
else
  bad "undo probe ran"
fi

echo
echo "$((pass + fail)) checks, $fail failures"
[[ $fail -eq 0 ]]
