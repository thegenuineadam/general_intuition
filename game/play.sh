#!/bin/zsh
# Start Wizard GI with General Intuition playing it.
#
#   ./game/play.sh                  the story level, real GI (key, model and region from ../.env)
#   ./game/play.sh --mock           the story level, offline pretend GI, no key needed
#   STAGE=3 ./game/play.sh          the story level from step 3 (0 = start; 3 = first ring, 10 = cat)
#   ./game/play.sh --me             the story level, you play it yourself
#   ./game/play.sh --duel 2         a duel: 2 to 4 wizards, one GI session each
#   ./game/play.sh --duel 2 --mock  a duel with pretend GIs
#   ./game/play.sh --coop 2         castle co-op: 2 to 4 witches, one GI session each
#   ./game/play.sh --coop 3 --mock  co-op with pretend GIs
#
# It starts one bridge per GI player (ports 7777, 7778, ...), waits until every
# session runs, then opens the game. Closing the game ends the GI sessions.

set -u
cd "$(dirname "$0")/.."                      # the repository root, where .env lives
GODOT="${GODOT:-$HOME/Applications/Godot.app/Contents/MacOS/Godot}"
MINUTES="${MINUTES:-10}"
# Video quality sent to GI: higher = smaller frames. 26 was too big for the
# venue link (most frames dropped, GI stood still); 42 keeps ~3 KB frames.
export GI_H264_QP="${GI_H264_QP:-42}"
LOGS="${TMPDIR:-/tmp}"

MOCK=0
DUEL=0
COOP=0
PLAYERS=1
BACKEND="${GI_BACKEND:-python}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --me) exec "$GODOT" --path game -- --no-gi ;;
    --mock) MOCK=1 ;;
    --duel) DUEL=1; PLAYERS="${2:-2}"; shift ;;
    --coop) COOP=1; PLAYERS="${2:-2}"; shift ;;
    *) echo "Unknown option: $1"; exit 2 ;;
  esac
  shift
done
if (( PLAYERS < 1 || PLAYERS > 4 )); then echo "A duel or co-op game has 2 to 4 wizards."; exit 2; fi
if [[ "$BACKEND" != "python" && "$BACKEND" != "rust" ]]; then
  echo "GI_BACKEND must be 'python' or 'rust' (got '$BACKEND')."; exit 2
fi
if (( MOCK )) && [[ "$BACKEND" == "rust" ]]; then
  echo "The offline mock is currently available with GI_BACKEND=python."; exit 2
fi

PIDS=()
trap 'kill ${PIDS[@]} 2>/dev/null' EXIT
for (( i = 0; i < PLAYERS; i++ )); do
  LOG="$LOGS/wizard-gi-bridge-$i.log"
  if (( MOCK )); then
    .venv/bin/python -m gi_harness.bridge --mock --mock-port $((4433 + i)) --port $((7777 + i)) \
      --seconds $((MINUTES * 60)) > "$LOG" 2>&1 &
  elif [[ "$BACKEND" == "rust" ]]; then
    BIN="rust_bridge/target/release/gi-rust-bridge"
    if [[ ! -x "$BIN" ]]; then
      echo "Rust bridge not built. Run ./scripts/setup_rust_sdk.sh first."; exit 1
    fi
    "$BIN" --actions game/actions.json --port $((7777 + i)) --seconds $((MINUTES * 60)) > "$LOG" 2>&1 &
  else
    # The game's RESET ends its GI session ("Q"); the bridge then exits cleanly
    # and this loop starts a fresh one - a new GI instance - which the game
    # finds by itself. It stops on an error, or when the minutes are up.
    (
      trap 'kill $child 2>/dev/null; exit 0' TERM
      while :; do
        .venv/bin/python -m gi_harness.bridge --actions game/actions.json --port $((7777 + i)) \
          --seconds $((MINUTES * 60)) > "$LOG" 2>&1 &
        child=$!
        wait $child || exit 1
        grep -q " s are up" "$LOG" && exit 0
        sleep 0.3
      done
    ) &
  fi
  PIDS+=($!)
done

# Wait (up to 30 s) for every bridge to say its session is running.
for (( i = 0; i < PLAYERS; i++ )); do
  LOG="$LOGS/wizard-gi-bridge-$i.log"
  for _ in {1..60}; do
    grep -q "session running" "$LOG" 2>/dev/null && break
    if ! kill -0 ${PIDS[$((i + 1))]} 2>/dev/null; then
      echo "GI player $((i + 1))'s bridge stopped. Its log:"; cat "$LOG"; exit 1
    fi
    sleep 0.5
  done
  echo "GI player $((i + 1)) running. Log: $LOG"
done

# Voice steering in the background (VOICE=0 turns it off). The game's MIC
# button decides whether the words reach GI.
if (( ${VOICE:-1} )); then
  .venv/bin/python game/voice_steer.py > "$LOGS/wizard-gi-voice.log" 2>&1 &
  PIDS+=($!)
  echo "Voice steering on. Log: $LOGS/wizard-gi-voice.log  (VOICE=0 ./game/play.sh turns it off)"
fi

if (( COOP )); then
  "$GODOT" --path game -- --coop --agents=$PLAYERS
elif (( DUEL )); then
  "$GODOT" --path game -- --duel --agents=$PLAYERS
else
  "$GODOT" --path game -- --stage="${STAGE:-0}"
fi
