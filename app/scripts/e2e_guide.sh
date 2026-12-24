#!/bin/sh
set -eu
# Guide mode, end to end and dry: FixtureApp asks "where do I search", the
# scripted fake planner answers with a spoken line, a point at the search
# field's pixels and an acting click. Pass when the brain snapped the point to
# the field's element (`point #N`), the client re-read it (AX id search-field),
# the overlay landed on it with the label, the click was refused before it
# reached the client, and FixtureApp is untouched. No model, no microphone, no
# input: the brain and the client run in Guide mode, which never acts.
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/app"
PY="${PYTHON:-$ROOT/.venv/bin/python}"
SKYDIVE_CLIENT="$APP/.build/debug/skydive-client"
LOG="${E2E_LOG:-$ROOT/.scratch/e2e-guide}"
PORT="${E2E_PORT:-8799}"  # not the app's 8765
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

echo "== FixtureApp (opened in the background, never activated)"
FRONT_BEFORE="$(front_pid)"
"$APP/build/FixtureApp.app/Contents/MacOS/FixtureApp" >"$LOG/fixture.log" 2>&1 &
FIXTUREPID=$!
sleep 2
[ "$FRONT_BEFORE" -gt 0 ] && [ "$(pgrep -x FixtureApp)" = "$FIXTUREPID" ] || exit 2
FIELD="$("$SKYDIVE_CLIENT" locate --app FixtureApp --id search-field --in-app-frame)"
echo "   search-field at frame px $FIELD"

# The planner's reply: pixels a little off the field's centre, plus a click
# that Guide must refuse.
read -r field_x field_y <<END
$FIELD
END
FX=$(( field_x + 6 ))
FY=$(( field_y + 1 ))
printf '%s\n' 'say "Type what you want to find in the search box at the top."' \
  "point $FX $FY \"Search here\"" "click $FX $FY" 'type "Jev"' >"$LOG/script.txt"

echo "== brain: serve --provider fake:scripted (port $PORT)"
SKYDIVE_FAKE_SCRIPT_FILE="$LOG/script.txt" PYTHONPATH="$ROOT/src" "$PY" \
  -c 'import sys; from skydive.cli import main; sys.exit(main())' \
  serve --port "$PORT" --provider fake:scripted --decider local >"$LOG/brain.log" 2>&1 &
BRAINPID=$!
sleep 2
kill -0 "$BRAINPID" || exit 2

echo "== skydive-client connect --mode guide --target-app FixtureApp --capture app --overlay --text \"where do I search\""
"$SKYDIVE_CLIENT" connect --brain "ws://127.0.0.1:$PORT" --mode guide --target-app FixtureApp --capture app --overlay \
  --text "where do I search" --once 14 >"$LOG/skydive-client.log" 2>&1 &
CLIENTPID=$!
wait "$CLIENTPID" || true
CLIENTPID=""

FRONT_AFTER="$(front_pid)"
VALUE="$("$SKYDIVE_CLIENT" read --app FixtureApp --id search-field)"
RESULT="$("$SKYDIVE_CLIENT" read --app FixtureApp --id result-label)"
echo "== client log"
grep -E "session.created|say |cmd |guide |overlay landed|error" "$LOG/skydive-client.log" || true

POINT_CMD="$(grep -E 'cmd c_[0-9]+ ok point #[0-9]+ "Search here" +via=overlay' "$LOG/skydive-client.log" | grep -c 'id=search-field' || true)"
AT="$(sed -n 's/.*guide point at \([0-9.]*,[0-9.]*\) rect .* label "Search here".*/\1/p' "$LOG/skydive-client.log" | head -1)"
LANDED="$(sed -n 's/.*overlay landed at \([0-9.]*,[0-9.]*\) labels \["Search here"\].*/\1/p' "$LOG/skydive-client.log" | head -1)"
ACTED="$(grep -cE 'cmd c_[0-9]+ .*(click|type) ' "$LOG/skydive-client.log" || true)"
echo "== point cmd on search-field: $POINT_CMD; guide point at [$AT]; overlay landed at [$LANDED]"
echo "== acting lines that reached the client: $ACTED"
echo "== AX read-back: field=[$VALUE] result=[$RESULT]; frontmost before=[$FRONT_BEFORE] after=[$FRONT_AFTER]"

near() {  # two "x,y" points within 1 pt
  "$PY" -c 'import sys; a=[float(v) for v in sys.argv[1].split(",")]; b=[float(v) for v in sys.argv[2].split(",")]; sys.exit(0 if max(abs(a[0]-b[0]), abs(a[1]-b[1])) <= 1 else 1)' "$1" "$2"
}
if [ "$POINT_CMD" -ge 1 ] && [ -n "$AT" ] && [ -n "$LANDED" ] && near "$AT" "$LANDED" && [ "$ACTED" = "0" ] \
  && [ -z "$VALUE" ] && [ "$RESULT" = "No search yet" ] && [ "$FRONT_AFTER" = "$FRONT_BEFORE" ]; then
  echo "PASS"
else
  echo "FAIL"
  exit 1
fi
