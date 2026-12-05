"""Serve the car game and record its score.

    python examples/car_game/serve.py [--port 5180]

The page posts its state to /score every half second, tagged with ?run=<name>
from its address; each line goes to logs/score_<name>.jsonl. Any client can
drive the game and be scored the same way.
"""
import argparse
import json
import re
import time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOGS = HERE.parent.parent / "logs"


class Handler(SimpleHTTPRequestHandler):
    def do_POST(self):
        if not self.path.startswith("/score"):
            self.send_error(404)
            return
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        try:
            state = json.loads(body)
            run = re.sub(r"[^A-Za-z0-9_-]", "", str(state.get("run") or "default"))[:40] or "default"
            state["received"] = time.time()
            LOGS.mkdir(exist_ok=True)
            with open(LOGS / f"score_{run}.jsonl", "a", encoding="utf-8") as f:
                f.write(json.dumps(state) + "\n")
        except ValueError:
            self.send_error(400)
            return
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=5180)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), partial(Handler, directory=str(HERE)))
    print(f"car game on http://127.0.0.1:{args.port}/  (scores in {LOGS})", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
