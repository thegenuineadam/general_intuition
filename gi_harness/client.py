"""Client for the bridge (gi_harness.bridge): send frames, read the policy's input.
Standard library only, so it can be copied into any Python project on its own.

    from gi_harness.client import GIClient

    with GIClient() as gi:                      # connects to 127.0.0.1:7777
        w, h = gi.width, gi.height              # the size every frame must be
        gi.steer("Walk to the red ball")        # optional, real sessions only
        while gi.alive:
            gi.send_frame(rgb_bytes)            # tightly packed RGB8, w x h
            for action in gi.poll_actions():    # dicts, see bridge.py
                ...

Mouse moves arrive already spread over each action period in 5 ms sub-moves
(as GI's SDK does it): apply each as it comes, no extra smoothing.
"""

import json
import queue
import socket
import struct
import threading
import time


class GIClient:
    def __init__(self, host="127.0.0.1", port=7777, timeout=30.0):
        deadline = time.monotonic() + timeout
        while True:  # the bridge may still be connecting to the policy server
            try:
                self.sock = socket.create_connection((host, port), timeout=2)
                break
            except OSError:
                if time.monotonic() > deadline:
                    raise
                time.sleep(0.25)
        self.sock.settimeout(None)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self._file = self.sock.makefile("rb")
        self.hello = json.loads(self._file.readline())
        if self.hello.get("type") != "hello":
            raise ConnectionError(self.hello.get("message", f"unexpected first message: {self.hello}"))
        self.width = self.hello["video"]["width"]
        self.height = self.hello["video"]["height"]
        self.frame_size = self.width * self.height * 3
        self.actions: "queue.Queue[dict]" = queue.Queue()
        self.end_reason = None
        self._send_lock = threading.Lock()
        threading.Thread(target=self._reader, daemon=True).start()

    @property
    def alive(self):
        return self.end_reason is None

    def _reader(self):
        try:
            for line in self._file:
                msg = json.loads(line)
                if msg["type"] == "end":
                    self.end_reason = msg.get("reason", "")
                elif msg["type"] == "error":
                    print(f"[gi] {msg['message']}")
                else:
                    self.actions.put(msg)
        except (OSError, ValueError):
            pass
        if self.end_reason is None:
            self.end_reason = "bridge disconnected"

    def _send(self, kind: bytes, payload: bytes = b"") -> bool:
        """False once the bridge is gone (the session is over)."""
        if self.end_reason is not None:
            return False
        try:
            with self._send_lock:
                self.sock.sendall(struct.pack(">cI", kind, len(payload)) + payload)
            return True
        except OSError:
            if self.end_reason is None:
                self.end_reason = "bridge disconnected"
            return False

    def send_frame(self, rgb: bytes) -> bool:
        """One picture, tightly packed RGB8 (not BGR) at width x height.
        Scale it down yourself before sending; it is never resized for you.
        Returns False once the session is over."""
        if len(rgb) != self.frame_size:
            raise ValueError(f"frame is {len(rgb)} bytes, expected {self.frame_size} "
                             f"({self.width}x{self.height} RGB8)")
        return self._send(b"F", bytes(rgb))

    def steer(self, text):
        """Set the instruction (None clears it). Real sessions only."""
        self._send(b"S", (text or "").encode("utf-8"))

    def reset(self):
        """Make the policy forget what it has seen; the instruction is kept."""
        self._send(b"R")

    def poll_actions(self):
        """Every action that has arrived since the last call, oldest first."""
        out = []
        while True:
            try:
                out.append(self.actions.get_nowait())
            except queue.Empty:
                return out

    def close(self):
        try:
            self._send(b"Q")
        except OSError:
            pass
        self.sock.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()
