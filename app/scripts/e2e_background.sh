#!/bin/sh
# End-to-end: real brain (fake provider) + skydive-client in background mode + FixtureApp.
# Types "Jev" into FixtureApp's search field and presses Search through the
# brain's command path, then reads the result back over AX. Injects input
# only into FixtureApp; never moves the real pointer.
#
#   PYTHON=/path/to/venv/python app/scripts/e2e_background.sh
#
# Needs: Python with the brain's deps (websockets, pillow), a debug build
# (swift build --product skydive-client) and build/FixtureApp.app (scripts/bundle.sh).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/app"
PY="${PYTHON:-python3}"
export SKYDIVE_PORT="${E2E_PORT:-18765}"
SKYDIVE_CLIENT="$APP/.build/debug/skydive-client"
LOG="${E2E_LOG:-$ROOT/.scratch/e2e}"
mkdir -p "$LOG"
cleanup() {
  [ -n "${CLIENTPID:-}" ] && kill "$CLIENTPID" 2>/dev/null || true
  [ -n "${BRAINPID:-}" ] && kill "$BRAINPID" 2>/dev/null || true
  if [ -n "${FIXTUREPID:-}" ]; then
    kill "$FIXTUREPID" 2>/dev/null || true
    wait "$FIXTUREPID" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Never take over a fixture owned by another run. No Apple Events access.
if pgrep -x FixtureApp >/dev/null; then echo "Another FixtureApp is open" >&2; exit 2; fi
front_pid() { swift -e 'import AppKit; print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)'; }

echo "== brain: skydive serve --provider fake:scripted --decider local"
PYTHONPATH="$ROOT/src" "$PY" -c 'import sys; from skydive.cli import main; sys.exit(main())' \
  serve --port "$SKYDIVE_PORT" --provider fake:scripted --decider local >"$LOG/brain.log" 2>&1 &
BRAINPID=$!
sleep 2
kill -0 "$BRAINPID" || exit 2

echo "== FixtureApp (opened in the background, never activated)"
FRONT_BEFORE="$(front_pid)"
"$APP/build/FixtureApp.app/Contents/MacOS/FixtureApp" >"$LOG/fixture.log" 2>&1 &
FIXTUREPID=$!
sleep 2
[ "$FRONT_BEFORE" -gt 0 ] && [ "$(pgrep -x FixtureApp)" = "$FIXTUREPID" ] || exit 2
FIELD="$("$SKYDIVE_CLIENT" locate --app FixtureApp --id search-field --in-app-frame)"
BUTTON="$("$SKYDIVE_CLIENT" locate --app FixtureApp --id search-button --in-app-frame)"
echo "   search-field at frame px $FIELD, search-button at $BUTTON"

echo "== skydive-client connect --mode background --target-app FixtureApp --capture app (Private mode)"
"$SKYDIVE_CLIENT" connect --brain "ws://127.0.0.1:$SKYDIVE_PORT" --mode background --target-app FixtureApp --capture app --confirm yes --once 40 \
  >"$LOG/skydive-client.log" 2>&1 &
CLIENTPID=$!
sleep 4

echo "== frame guard: frames must show only FixtureApp"
SEND="$("$SKYDIVE_CLIENT" locate --app FixtureApp --id send-button --in-app-frame)"
INFO="$("$SKYDIVE_CLIENT" locate --app FixtureApp --id search-field --in-app-frame --json)"
PYTHONPATH="$ROOT/src" "$PY" "$APP/scripts/frame_guard.py" --window-info "$INFO" "$FIELD" "$BUTTON" "$SEND"

echo "== brain act (through the safety gate and computer.commands)"
"$PY" "$APP/scripts/brain_ctl.py" act "click $FIELD" 'type "Jev"' "click $BUTTON" | tee "$LOG/act.json"
sleep 1

FRONT_AFTER="$(front_pid)"
VALUE="$("$SKYDIVE_CLIENT" read --app FixtureApp --id search-field)"
RESULT="$("$SKYDIVE_CLIENT" read --app FixtureApp --id result-label)"
echo "== client log"
grep -E "session.created|cmd |nack|error|safety" "$LOG/skydive-client.log" || true
echo "== AX read-back: field=[$VALUE] result=[$RESULT]"
echo "== frontmost before=[$FRONT_BEFORE] after=[$FRONT_AFTER]"
if [ "$RESULT" = "Results for Jev" ] && [ "$FRONT_AFTER" = "$FRONT_BEFORE" ] && [ "$FRONT_AFTER" != "$FIXTUREPID" ]; then
  echo "PASS"
else
  echo "FAIL"
  exit 1
fi
