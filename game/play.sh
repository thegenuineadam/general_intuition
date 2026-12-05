#!/bin/zsh
# Start Wizard GI with General Intuition playing it.
#
#   ./game/play.sh            real GI (key, model and region from ../.env)
#   ./game/play.sh --mock     the offline pretend GI, no key needed
#   ./game/play.sh --me       just the game, you play it yourself
#
# It starts the bridge from this repository, waits until the session runs,
# then opens the game. Closing the game ends the GI session.

set -u
cd "$(dirname "$0")/.."                      # the repository root, where .env lives
GODOT="${GODOT:-$HOME/Applications/Godot.app/Contents/MacOS/Godot}"
MINUTES="${MINUTES:-10}"
LOG="${TMPDIR:-/tmp}/wizard-gi-bridge.log"

if [[ "${1:-}" == "--me" ]]; then
  exec "$GODOT" --path game -- --no-gi
fi

if [[ "${1:-}" == "--mock" ]]; then
  .venv/bin/python -m gi_harness.bridge --mock --seconds $((MINUTES * 60)) > "$LOG" 2>&1 &
else
  .venv/bin/python -m gi_harness.bridge --actions game/actions.json --seconds $((MINUTES * 60)) > "$LOG" 2>&1 &
fi
BRIDGE=$!
trap 'kill $BRIDGE 2>/dev/null' EXIT

# Wait (up to 30 s) for the bridge to say the session is running.
for _ in {1..60}; do
  grep -q "session running" "$LOG" 2>/dev/null && break
  if ! kill -0 $BRIDGE 2>/dev/null; then
    echo "The bridge stopped. Its log:"; cat "$LOG"; exit 1
  fi
  sleep 0.5
done
echo "GI session running. Bridge log: $LOG"

"$GODOT" --path game
