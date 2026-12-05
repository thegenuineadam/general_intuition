"""How fast GI reacts, from a verbose log (play_browser.py --log FILE).

    python examples/reaction_report.py logs/run.jsonl

Splits the time from the browser capturing a picture to GI's key landing in
the page into stages, and prints which keys GI asked for.
"""
import collections
import json
import statistics
import sys


def pct(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))] if values else float("nan")


def row(name, values):
    if not values:
        print(f"  {name:<44} (none)")
        return
    print(f"  {name:<44} median {statistics.median(values):6.0f} ms   p10 {pct(values, .1):6.0f}   "
          f"p90 {pct(values, .9):6.0f}   (n={len(values)})")


def main(path):
    events = [json.loads(line) for line in open(path, encoding="utf-8")]
    frames = {}                                   # at_ms -> frame event
    steps = {}                                    # anchor_at_ms -> step event (first)
    for e in events:
        if e["ev"] == "frame" and "at_ms" in e:
            frames[e["at_ms"]] = e
        elif e["ev"] == "step" and "anchor_at_ms" in e:
            steps.setdefault(e["anchor_at_ms"], e)

    def frame_for(at_ms):
        if at_ms in frames:
            return frames[at_ms]
        near = min(frames, key=lambda a: abs(a - at_ms), default=None)
        return frames[near] if near is not None and abs(near - at_ms) < 1 else None

    # Pair edges with the state that made them, and browser keys with their edges.
    last_apply, pending = None, collections.defaultdict(collections.deque)
    chains = []
    for e in events:
        if e["ev"] == "apply":
            last_apply = e
        elif e["ev"] == "edge" and e.get("kind") == "button" and last_apply:
            pending[(e["name"], e["pressed"])].append((last_apply, e))
        elif e["ev"] == "browser_key" and pending[(e["name"], e["pressed"])]:
            apply, edge = pending[(e["name"], e["pressed"])].popleft()
            frame = frame_for(apply.get("anchor_at_ms"))
            step = steps.get(apply.get("anchor_at_ms"))
            if frame and step and frame.get("captured_ms") is not None:
                chains.append(dict(captured=frame["captured_ms"], sent=frame["t"], arrived=step["t"],
                                   applied=apply["t"], in_page=e["t"], due=apply["t"] - apply["late_ms"]))

    ready = next((e for e in events if e["ev"] == "ready"), {})
    print(f"model {ready.get('model')}: decides every {ready.get('decision_every_ms')} ms, "
          f"actions due {ready.get('delay_ms')} ms after the frame they answer")
    print(f"\nKey presses traced end to end: {len(chains)}")
    row("1. picture captured -> frame sent", [c["sent"] - c["captured"] for c in chains])
    row("2. frame sent -> GI's step arrives", [c["arrived"] - c["sent"] for c in chains])
    row("3. step arrives -> state applied", [c["applied"] - c["arrived"] for c in chains])
    row("4. state applied -> key in the page", [c["in_page"] - c["applied"] for c in chains])
    row("TOTAL picture captured -> key in the page", [c["in_page"] - c["captured"] for c in chains])

    # Every step, not only those that changed a key: the round trip to GI.
    sent_at = {f["at_ms"]: f["t"] for f in frames.values()}
    trips = [s["t"] - sent_at[a] for a, s in steps.items() if a in sent_at]
    print("\nAll steps:")
    row("frame sent -> GI's step arrives", trips)
    applies = [e for e in events if e["ev"] == "apply"]
    row("state applied after its due time", [a["late_ms"] for a in applies])
    print(f"  states applied late (after their due time): {sum(a['late_ms'] > 0 for a in applies)}/{len(applies)}")

    asked = collections.Counter(k for e in events if e["ev"] == "step" for st in e["states"]
                                for k in st.get("keyboard", {}).get("held", []))
    with_state = sum(1 for e in events if e["ev"] == "step" and e["states"])
    print(f"\nKeys GI held, out of {with_state} decisions: {dict(asked)}")
    # Does the game see what the harness holds? (needs window.gameState.keys)
    held, samples, missed = set(), 0, collections.Counter()
    for e in events:
        if e["ev"] == "browser_key":
            (held.add if e["pressed"] else held.discard)(e["name"])
        elif e["ev"] == "game" and "keys" in e:
            samples += 1
            for k in held - set(e["keys"]):
                missed[k] += 1
    if samples:
        print(f"Game samples where a key the harness held was NOT held in the game: "
              f"{sum(1 for _ in missed.elements())} of {samples} {dict(missed) or ''}")
    frames_n = sum(1 for e in events if e["ev"] == "frame")
    abandoned = sum(1 for e in events if e["ev"] == "abandon")
    print(f"Frames sent {frames_n}, abandoned {abandoned} ({abandoned / max(1, frames_n):.0%})")


if __name__ == "__main__":
    main(sys.argv[1])
