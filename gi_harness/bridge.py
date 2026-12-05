"""GI bridge: one policy session, served on a localhost socket for any program.

    python -m gi_harness.bridge --mock                     # offline: local mock server
    python -m gi_harness.bridge --seconds 120              # real GI (key, model, region from .env)
    python -m gi_harness.bridge --instruction "Move right"

Then connect a program to 127.0.0.1:7777 (gi_client.py does it for Python).
One client at a time; the session ends when that client leaves, after
--seconds, or on Ctrl-C.

Wire protocol
-------------
client -> bridge, binary messages:  type (1 byte) | length (uint32 big-endian) | payload
    b"F"  a frame: tightly packed RGB8 at the hello's width x height
    b"S"  steer: UTF-8 instruction (empty payload clears it)
    b"R"  reset the policy's context
    b"Q"  quit: end the session

bridge -> client, one JSON object per line:
    {"type": "hello", "video": {"width", "height", "fps"}, "streams": [...], "devices": [...], ...}
    {"type": "action", "kind": "button", "device": "keyboard", "name": "KeyW", "usage": ..., "pressed": true}
    {"type": "action", "kind": "move",   "device": "mouse", "dx": 3, "dy": -1}     (already smoothed)
    {"type": "action", "kind": "axis",   "device": "mouse", "name": "Wheel", "usage": ..., "delta": 1}
    {"type": "release_all"}   (the session ended: let go of everything)
    {"type": "error", "message": "..."}
    {"type": "end", "reason": "..."}
"""

import argparse
import json
import os
import pathlib
import queue
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

from .api import APIError, GIApi, dotenv, setting
from .session import Action, Session

MAX_PAYLOAD = 64 * 1024 * 1024


def log(text):
    print(f"[bridge] {text}", file=sys.stderr, flush=True)


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("client closed")
        buf += chunk
    return bytes(buf)


class Bridge:
    def __init__(self, session: Session, port: int, api: GIApi = None, session_id: str = None):
        self.session, self.port, self.api, self.session_id = session, port, api, session_id
        self.out: "queue.Queue" = queue.Queue()
        self.client = None
        self.client_lock = threading.Lock()
        v = session.video
        self.frame_size = v.width * v.height * 3
        self.hello = {
            "type": "hello",
            "model_id": session.ready.model_id,
            "video": {"width": v.width, "height": v.height, "fps": v.sample_rate},
            "streams": [{"name": s.name, "modality": s.modality, "width": s.width, "height": s.height,
                         "channels": s.channels, "sample_rate": s.sample_rate} for s in session.streams],
            "devices": [{"name": d.name, "kind": d.kind, "axes": d.axes} for d in session.devices],
            "decision_every_ms": session.ready.decision_every_ms,
            "action_every_ms": session.ready.action_every_ms,
            "delay_ms": session.ready.delay_ms,
            "session_id": session_id,
        }
        session.on_action = self.on_action
        session.on_release = lambda: self.out.put({"type": "release_all"})

    def on_action(self, a: Action):
        if self.client is None:
            return None
        msg = {"type": "action", "kind": a.kind, "device": a.device}
        if a.kind == "button":
            msg.update(name=a.name, usage=a.usage, pressed=a.pressed)
        elif a.kind == "move":
            msg.update(dx=a.dx, dy=a.dy)
        else:
            msg.update(name=a.name, usage=a.usage, delta=a.delta)
        self.out.put(msg)
        return None

    def writer(self):
        while True:
            msg = self.out.get()
            if msg is None:
                return
            with self.client_lock:
                sock = self.client
            if sock is not None:
                try:
                    sock.sendall((json.dumps(msg) + "\n").encode())
                except OSError:
                    pass

    def run(self, seconds: float = None, instruction: str = None):
        threading.Thread(target=self.writer, daemon=True).start()
        self.session.push_frame(bytes(self.frame_size))   # black until the client sends its own
        self.session.start()
        # Only take clients once the session runs: a client that attached
        # during start() stalled the session (seen with the Godot game).
        threading.Thread(target=self.serve, daemon=True).start()
        log(f"session running: model {self.session.ready.model_id}, video "
            f"{self.session.video.width}x{self.session.video.height} @ {self.session.video.sample_rate} Hz, "
            f"codec {self.session.stats.codec}")
        if instruction:
            self.steer(instruction)
        deadline = time.monotonic() + seconds if seconds else None
        last = time.monotonic()
        try:
            while self.session.alive:
                time.sleep(0.2)
                if deadline and time.monotonic() > deadline:
                    log(f"{seconds} s are up")
                    deadline = None
                    self.session.close("closed")
                if time.monotonic() - last >= 5:
                    s = self.session.stats
                    log(f"frames sent {s.frames_sent}, steps {s.steps}, video slack "
                        f"{s.last_video_slack_ms} ms, lead {s.lead_ms:.1f} ms, late drops {s.frames_dropped_late}")
                    last = time.monotonic()
        except KeyboardInterrupt:
            log("interrupted")
            self.session.close("closed")
        reason = self.session.join(10)
        log(f"session over: {reason}")
        self.out.put({"type": "end", "reason": reason})
        time.sleep(0.3)
        self.out.put(None)
        return reason

    def serve(self):
        server = socket.create_server(("127.0.0.1", self.port))
        log(f"listening on 127.0.0.1:{self.port}")
        while self.session.alive:
            sock, addr = server.accept()
            if self.client is not None:
                sock.sendall(b'{"type": "error", "message": "a client is already attached"}\n')
                sock.close()
                continue
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            sock.sendall((json.dumps(self.hello) + "\n").encode())
            with self.client_lock:
                self.client = sock
            log(f"client attached from {addr[0]}:{addr[1]}")
            try:
                self.read_client(sock)
            except (ConnectionError, OSError) as error:
                log(f"client left ({error})")
                self.session.close("closed")
            return

    def read_client(self, sock):
        while True:
            kind, length = struct.unpack(">cI", recv_exact(sock, 5))
            if length > MAX_PAYLOAD:
                raise ConnectionError(f"payload of {length} bytes is too large")
            payload = recv_exact(sock, length) if length else b""
            if kind == b"F":
                if len(payload) != self.frame_size:
                    self.out.put({"type": "error", "message": f"frame is {len(payload)} bytes, expected "
                                  f"{self.frame_size} (RGB8 at the hello's width x height)"})
                    continue
                if not self.session.push_frame(payload):
                    return
            elif kind == b"S":
                self.steer(payload.decode("utf-8") or None)
            elif kind == b"R":
                threading.Thread(target=self._api_call, args=("reset",), daemon=True).start()
            elif kind == b"Q":
                self.session.close("closed")
                return
            else:
                self.out.put({"type": "error", "message": f"unknown message type {kind!r}"})

    def steer(self, text):
        threading.Thread(target=self._api_call, args=("steer", text), daemon=True).start()

    def _api_call(self, what, *args):
        if not (self.api and self.session_id):
            self.out.put({"type": "error", "message": f"{what} needs a real session (not the mock)"})
            return
        try:
            if what == "steer":
                self.api.steer(self.session_id, *args)
                log(f"instruction: {args[0]!r}")
            else:
                self.api.reset(self.session_id)
                log("context reset")
        except APIError as error:
            self.out.put({"type": "error", "message": f"{what} failed: {error}"})


def start_mock(port: int):
    """The mock server in a child process; its address and certificate."""
    folder = tempfile.mkdtemp(prefix="gi-mock-")
    cert = pathlib.Path(folder) / "mock_cert.pem"
    child = subprocess.Popen([sys.executable, "-m", "gi_harness.mock_server", "--port", str(port),
                              "--cert-out", str(cert)],
                             cwd=str(pathlib.Path(__file__).resolve().parents[1]),
                             env=dict(os.environ, PYTHONUNBUFFERED="1"))
    for _ in range(100):
        if cert.is_file() and cert.stat().st_size > 0:
            time.sleep(0.1)
            return child, f"127.0.0.1:{port}", "mock-token", cert.read_text()
        if child.poll() is not None:
            raise SystemExit("The mock server did not start (is the port taken? try --mock-port)")
        time.sleep(0.1)
    child.kill()
    raise SystemExit("The mock server did not start in time")


def main():
    parser = argparse.ArgumentParser(description="Serve one GI policy session on a localhost socket.")
    parser.add_argument("--mock", action="store_true", help="use the local mock server (no key, no network)")
    parser.add_argument("--mock-port", type=int, default=4433)
    parser.add_argument("--port", type=int, default=int(os.environ.get("GI_BRIDGE_PORT", 7777)))
    parser.add_argument("--model", help="model id (default: GI_MODEL_ID from .env)")
    parser.add_argument("--region", help="region (default: GI_REGION from .env)")
    parser.add_argument("--seconds", type=float, help="end the session after this long")
    parser.add_argument("--instruction", help="steer once connected")
    parser.add_argument("--actions", help="JSON action map for the game: [{\"action\": ..., \"keys\": [...]}]")
    args = parser.parse_args()

    if args.mock:
        child, addr, token, cert = start_mock(args.mock_port)
        try:
            session = Session.connect(addr, token, cert)
            Bridge(session, args.port).run(args.seconds)
            session.shutdown()
        finally:
            child.terminate()
        return

    api = GIApi()
    env_file = dotenv().get("_file")
    log(f"API key from {'GI_API_KEY in the environment' if os.environ.get('GI_API_KEY') else env_file}")
    model = args.model or setting("GI_MODEL_ID")
    if not model:
        raise SystemExit("Name a model: --model, or GI_MODEL_ID in .env (the SDK this is ported from speaks 'london').")
    params = None
    if args.actions:
        params = {"game": json.loads(pathlib.Path(args.actions).read_text(encoding="utf-8-sig"))}
    try:
        created = api.create_session(model, args.region or setting("GI_REGION"), params)
    except APIError as error:
        raise SystemExit(f"No session created: {error}")
    sid, grant = created["id"], created["policy_connection"]
    log(f"session {sid}: model {model}, region {created.get('region')}")
    try:
        session = Session.connect(grant["addr"], grant["token"], grant["cert_pem"])
        Bridge(session, args.port, api, sid).run(args.seconds, args.instruction)
        session.shutdown()
    finally:
        try:
            api.end_session(sid)
            log(f"session {sid} ended")
        except Exception as error:
            log(f"could not end session {sid}: {error}")


if __name__ == "__main__":
    main()
