"""Example: feed the bridge frames and print the input GI sends back.

    python examples/example_client.py            # a synthetic square GI moves (WASD/arrows, mouse)
    python examples/example_client.py --screen   # your primary screen, downscaled (needs: pip install pillow)

Nothing is typed into your computer: actions are printed (and, in the
synthetic mode, applied to the square). Wire them into your own game or input
layer where the comment says.
"""

import argparse
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from gi_harness.client import GIClient  # noqa: E402

MOVES = {"KeyW": (0, -1), "KeyS": (0, 1), "KeyA": (-1, 0), "KeyD": (1, 0),
         "ArrowUp": (0, -1), "ArrowDown": (0, 1), "ArrowLeft": (-1, 0), "ArrowRight": (1, 0)}


def square_frame(w, h, x, y, size=24):
    pixels = bytearray(b"\x10") * (w * h * 3)
    left, top = int(x) % w, int(y) % h
    row = b"\xff" * (min(size, w - left) * 3)
    for yy in range(top, min(top + size, h)):
        start = (yy * w + left) * 3
        pixels[start:start + len(row)] = row
    return bytes(pixels)


def screen_frame(w, h):
    from PIL import Image, ImageGrab
    # Capture at full size and scale down: never lower the game's own resolution.
    return ImageGrab.grab().convert("RGB").resize((w, h), Image.BILINEAR).tobytes()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=7777)
    parser.add_argument("--screen", action="store_true", help="send the primary screen")
    parser.add_argument("--fps", type=float, default=30)
    parser.add_argument("--steer", help="an instruction to send once connected (real sessions only)")
    args = parser.parse_args()

    with GIClient(port=args.port) as gi:
        print(f"connected to {gi.hello['model_id']}: {gi.width}x{gi.height}, "
              f"devices {[d['name'] for d in gi.hello['devices']]}")
        if args.steer:
            gi.steer(args.steer)
        x, y, held, frames, moved = gi.width / 2, gi.height / 2, set(), 0, [0, 0]
        while gi.alive:
            for a in gi.poll_actions():
                # --- your input layer goes here -------------------------------
                if a["type"] == "release_all":
                    held.clear()
                elif a["kind"] == "button":
                    (held.add if a["pressed"] else held.discard)(a["name"])
                    print(f"{a['name']:>12} {'down' if a['pressed'] else 'up'}")
                elif a["kind"] == "move":               # already smoothed: apply as is
                    x, y = x + a["dx"], y + a["dy"]
                    moved[0] += a["dx"]
                    moved[1] += a["dy"]
                elif a["kind"] == "axis":
                    print(f"{a['name']:>12} {a['delta']:+d}")
            for key in held:
                if key in MOVES:
                    x += 4 * MOVES[key][0]
                    y += 4 * MOVES[key][1]
            gi.send_frame(screen_frame(gi.width, gi.height) if args.screen
                          else square_frame(gi.width, gi.height, x, y))
            frames += 1
            if frames % int(args.fps) == 0:
                print(f"-- {frames} frames sent, holding {sorted(held)}, mouse moved {moved}, "
                      f"square at ({x:.0f}, {y:.0f})")
                moved = [0, 0]
            time.sleep(1 / args.fps)
        print("session over:", gi.end_reason)


if __name__ == "__main__":
    main()
