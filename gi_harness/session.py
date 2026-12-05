"""A GI policy session in pure Python: what the Rust `policy_sdk` does, rewritten.

    from gi_harness.session import Session

    session = Session.connect(addr, token, cert_pem)     # spends the grant
    print(session.ready.streams, session.ready.devices)
    session.on_action = lambda action: ...                # edges, on the scheduler thread
    session.start()
    while session.alive:
        session.push_frame(rgb_bytes)                     # RGB8 at the video stream's size
    print(session.join())

How it works (see policy_proto / policy_sdk for the original):

1. QUIC to the policy server, pinning the exact certificate the grant carries,
   TLS name "policy-server", 1200-byte datagrams, datagrams enabled.
2. The first bidirectional stream is the control stream: send Handshake{token},
   read Ready{streams, devices, timings}, finish it.
3. Video: on the first stream's grid (origin = start, one tick a period), each
   tick sends the newest pushed frame as one uni stream: a 22-byte header (stream
   id, codec, seq = tick number, at = tick instant in ns since the epoch) then the
   frame (H.264 IDR via PyAV, or raw RGB24). Ticks lead the grid by an amount
   tuned from the server's slack reports (the SDK's QuantileLead).
4. Actions: each server datagram is one decision's step. Steps older than the
   newest are dropped. State i is due at anchor_at + delay + offset_ms; buttons
   are levels (diffed into press/release edges), mouse X/Y deltas are spread over
   the action period in 5 ms sub-moves, the wheel applied at once.
"""

import asyncio
import collections
import threading
import time
from dataclasses import dataclass
from typing import Callable, List, NamedTuple, Optional

from aioquic.asyncio import QuicConnectionProtocol
from aioquic.asyncio.client import connect as quic_connect
from aioquic.quic import events
from aioquic.quic.configuration import QuicConfiguration
from cryptography import x509
from cryptography.hazmat.primitives.serialization import Encoding

from . import proto
from .hid_names import USAGE_NAMES

MS = 1_000_000
MOUSE_LERP_NS = 5 * MS            # sub-move spacing (policy_sdk::input::MOUSE_LERP_INTERVAL)
SEND_FRAME_TIMEOUT_NS = 50 * MS   # a frame not handed to the wire by then is dropped
ACTIONS_LIVENESS_S = 30.0         # no step for this long: close with "timeout"
KEEP_ALIVE_S = 10.0


# ------------------------------------------------------------------ clock

class Clock:
    """The session's clock: nanoseconds since the Unix epoch, read off the
    monotonic counter so it never jumps. Every stamp on the wire is on it."""

    def __init__(self):
        self._epoch0 = time.time_ns()
        self._mono0 = time.perf_counter_ns()

    def now(self) -> int:
        return self._epoch0 + (time.perf_counter_ns() - self._mono0)

    def sleep_until(self, t: int):
        while True:
            left = t - self.now()
            if left <= 0:
                return
            time.sleep(min(left, 20 * MS) / 1e9)


# ------------------------------------------------------------------ actions

class Action(NamedTuple):
    """One edge of the policy's input.

    kind "button": key or mouse button `name` went down or up (`pressed`).
        Keys are KeyboardEvent.code names ("KeyW", "Space"); mouse buttons
        "MouseLeft", "MouseRight", ...
    kind "move": the mouse moved by `dx`, `dy` counts (already smoothed).
    kind "axis": another axis (`name` "Wheel", + up; "AcPan", + right) by `delta`.
    """
    kind: str
    device: str
    usage: int
    name: str
    pressed: bool
    dx: int
    dy: int
    delta: int


def _name(usage: int) -> str:
    return USAGE_NAMES.get(usage, f"{usage:#010x}")


class Scheduler:
    """Realizes steps: each state at its due time, buttons as edges, mouse
    deltas spread in sub-moves. Runs its own thread."""

    def __init__(self, ready: proto.Ready, clock: Clock, emit: Callable[[Action], Optional[bool]]):
        self.ready, self.clock, self.emit = ready, clock, emit
        self.delay_ns = ready.delay_ms * MS
        self.action_ns = ready.action_every_ms * MS
        self.lock = threading.Condition()
        self.pending: collections.deque = collections.deque()   # (due, ControlState)
        self.moves: List[list] = []    # [due, device_index, usage, amount] sub-moves
        self.newest_anchor: Optional[int] = None
        self.held = [set() for _ in ready.devices]
        self.carry = [dict() for _ in ready.devices]   # fractional axis remainders
        self.stopped = False
        self.stats = collections.Counter()
        self.thread = threading.Thread(target=self._run, name="gi-scheduler", daemon=True)

    def start(self):
        self.thread.start()

    def add_step(self, msg: proto.ActionsMsg) -> bool:
        """Schedule a step; False when it is older than the newest seen."""
        with self.lock:
            if self.newest_anchor is not None and msg.anchor <= self.newest_anchor:
                self.stats["steps_superseded"] += 1
                return False
            self.newest_anchor = msg.anchor
            start = msg.anchor_at + self.delay_ns
            states = [(start + s.offset_ms * MS, s) for s in msg.states]
            if states:
                first_due = states[0][0]
                # A newer decision replaces what an older one still had queued from its start on.
                self.pending = collections.deque(p for p in self.pending if p[0] < first_due)
                self.pending.extend(states)
            self.stats["steps"] += 1
            self.lock.notify()
            return True

    def stop(self):
        with self.lock:
            self.stopped = True
            self.lock.notify()
        self.thread.join(timeout=2)
        # Release what is still held.
        for i, device in enumerate(self.ready.devices):
            for usage in sorted(self.held[i]):
                self._emit(Action("button", device.name, usage, _name(usage), False, 0, 0, 0))
            self.held[i].clear()

    def _emit(self, action: Action) -> Optional[bool]:
        try:
            return self.emit(action)
        except Exception as error:  # a host's callback must not kill the scheduler
            print(f"[gi] on_action raised: {error!r}")
            return None

    def _run(self):
        while True:
            with self.lock:
                if self.stopped:
                    return
                now = self.clock.now()
                due_states = []
                while self.pending and self.pending[0][0] <= now:
                    due_states.append(self.pending.popleft())
                next_due = self.pending[0][0] if self.pending else now + 20 * MS
            for due, state in due_states:
                late = now - due
                stale = late > self.action_ns
                if stale:
                    self.stats["states_stale"] += 1
                self._apply_state(due, state, move=not stale)
            self._apply_moves(now)
            with self.lock:
                if self.stopped:
                    return
                wake = min([next_due] + [m[0] for m in self.moves[:1]])
                timeout = max(0.0, (wake - self.clock.now()) / 1e9)
                if timeout > 0:
                    self.lock.wait(timeout=min(timeout, MOUSE_LERP_NS / 1e9))

    def _apply_state(self, due: int, state: proto.ControlState, move: bool):
        self.stats["states"] += 1
        for i, device_state in enumerate(state.devices):
            if i >= len(self.ready.devices):
                break
            device = self.ready.devices[i]
            want = set(device_state.buttons)
            held = self.held[i]
            for usage in sorted(held - want):
                held.discard(usage)
                self._emit(Action("button", device.name, usage, _name(usage), False, 0, 0, 0))
            for usage in sorted(want - held):
                if self._emit(Action("button", device.name, usage, _name(usage), True, 0, 0, 0)) is not False:
                    held.add(usage)
            if not move:
                continue
            for usage, amount in zip(device.axes, device_state.axes):
                if not amount:
                    continue
                if usage in (proto.MOUSE_X, proto.MOUSE_Y):
                    parts = max(1, self.action_ns // MOUSE_LERP_NS)
                    for k in range(parts):
                        self.moves.append([due + k * MOUSE_LERP_NS, i, usage, amount / parts])
                else:
                    self.moves.append([due, i, usage, amount])
        self.moves.sort(key=lambda m: m[0])

    def _apply_moves(self, now: int):
        if not self.moves or self.moves[0][0] > now:
            return
        totals = collections.defaultdict(float)
        while self.moves and self.moves[0][0] <= now:
            _, i, usage, amount = self.moves.pop(0)
            totals[(i, usage)] += amount
        per_device = collections.defaultdict(dict)
        for (i, usage), amount in totals.items():
            carried = self.carry[i].get(usage, 0.0) + amount
            whole = int(carried)            # toward zero; the rest carries over
            self.carry[i][usage] = carried - whole
            if whole:
                per_device[i][usage] = whole
        for i, axes in per_device.items():
            device = self.ready.devices[i]
            dx, dy = axes.pop(proto.MOUSE_X, 0), axes.pop(proto.MOUSE_Y, 0)
            if dx or dy:
                self._emit(Action("move", device.name, 0, "Move", False, dx, dy, 0))
            for usage, delta in axes.items():
                self._emit(Action("axis", device.name, usage, _name(usage), False, 0, 0, delta))


# ------------------------------------------------------------------ lead

class QuantileLead:
    """policy_sdk's default lead policy, for the video stream: keeps the share
    of decisions whose anchor frame arrived under `margin` before its tick at
    `miss_rate`, by moving how early the frames are captured."""

    def __init__(self, decision_ns: int, frame_ns: int):
        self.miss_rate, self.step = 0.01, MS // 2
        self.margin, self.surplus = 4 * MS, 10 * MS
        self.settling = 0
        self.lead: Optional[int] = None
        self.unseeded = decision_ns - frame_ns + self.margin

    def current(self) -> int:
        return self.unseeded if self.lead is None else self.lead

    def observe(self, slack: Optional[int], capture_lead: int) -> int:
        if self.lead is None:
            if slack is None:
                return self.unseeded
            self.lead = capture_lead + self.margin - slack
            self.settling = 2
            return self.lead
        missed = slack is None or slack < self.margin
        settling = self.settling > 0
        self.settling = max(0, self.settling - 1)
        if missed:
            self.lead += round(self.step * (1 - self.miss_rate))
        elif slack > self.margin + self.surplus and not settling:
            self.settling = 2
            self.lead -= (slack - self.margin) // 2
        else:
            self.lead -= round(self.step * self.miss_rate)
        # Unbounded in the SDK; bounded here so a server that never reports a
        # comfortable slack cannot run the captures arbitrarily early.
        self.lead = max(-1000 * MS, min(1000 * MS, self.lead))
        return self.lead


# ------------------------------------------------------------------ video

class _Encoder:
    """Frames as the codec the server prefers among those we can make."""

    def __init__(self, spec: proto.StreamSpec):
        self.spec = spec
        self.codec = None
        for codec in spec.codecs:
            if codec == proto.RGB24:
                self.codec = codec
                break
            if codec == proto.H264 and self._open_h264():
                self.codec = codec
                break
        if self.codec is None:
            raise ConnectionError(f"the video stream offers {[proto.CODEC_NAMES.get(c, c) for c in spec.codecs]}, "
                                  "none of which this client can produce (H.264 needs: pip install av)")

    def _open_h264(self) -> bool:
        try:
            import av
            import numpy  # noqa: F401  (PyAV's from_ndarray)
        except ImportError:
            return False
        self._av = av
        ctx = av.CodecContext.create("libx264", "w")
        ctx.width, ctx.height = self.spec.width, self.spec.height
        ctx.pix_fmt = "yuv420p"
        ctx.time_base = __import__("fractions").Fraction(1, self.spec.sample_rate)
        # Every frame an IDR with its parameter sets, decodable on its own (the
        # protocol's H264 codec); tuned for latency.
        ctx.options = {"preset": "ultrafast", "tune": "zerolatency", "crf": "18",
                       "x264-params": "keyint=1:min-keyint=1:scenecut=0:repeat-headers=1:annexb=1"}
        ctx.gop_size = 1
        ctx.max_b_frames = 0
        self._ctx = ctx
        self._pts = 0
        return True

    def encode(self, rgb: bytes) -> bytes:
        if self.codec == proto.RGB24:
            return rgb
        import numpy as np
        array = np.frombuffer(rgb, dtype=np.uint8).reshape(self.spec.height, self.spec.width, 3)
        frame = self._av.VideoFrame.from_ndarray(array, format="rgb24").reformat(format="yuv420p")
        frame.pts = self._pts
        self._pts += 1
        data = b"".join(bytes(p) for p in self._ctx.encode(frame))
        return data


# ------------------------------------------------------------------ QUIC

class _Protocol(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.control_buf = bytearray()
        self.ready_future: asyncio.Future = asyncio.get_event_loop().create_future()
        # A close after we stopped waiting sets an exception nobody reads: mark it read.
        self.ready_future.add_done_callback(lambda f: f.cancelled() or f.exception())
        self.closed_future: asyncio.Future = asyncio.get_event_loop().create_future()
        self.peer_cert_der: Optional[bytes] = None
        self.on_datagram: Optional[Callable[[bytes], None]] = None
        self.control_stream: Optional[int] = None

    def quic_event_received(self, event):
        if isinstance(event, events.HandshakeCompleted):
            certs = event.peer_certificates or []
            self.peer_cert_der = certs[0].public_bytes(Encoding.DER) if certs else None
        elif isinstance(event, events.StreamDataReceived) and event.stream_id == self.control_stream:
            self.control_buf += event.data
            if not self.ready_future.done() and len(self.control_buf) >= 4:
                length = int.from_bytes(self.control_buf[:4], "big")
                if length > proto.MAX_CONTROL_MESSAGE_SIZE:
                    self.ready_future.set_exception(proto.ProtoError(f"control message of {length} bytes"))
                elif len(self.control_buf) >= 4 + length:
                    try:
                        self.ready_future.set_result(proto.decode_control(bytes(self.control_buf[4:4 + length])))
                    except Exception as error:
                        self.ready_future.set_exception(error)
        elif isinstance(event, events.DatagramFrameReceived):
            if self.on_datagram:
                self.on_datagram(event.data)
        elif isinstance(event, events.ConnectionTerminated):
            reason = event.reason_phrase or f"error {event.error_code}"
            if not self.ready_future.done():
                self.ready_future.set_exception(ConnectionError(f"the server closed the connection: {reason}"))
            if not self.closed_future.done():
                self.closed_future.set_result(reason)


@dataclass
class Stats:
    frames_sent: int = 0
    frames_skipped_no_picture: int = 0
    frames_dropped_late: int = 0
    steps: int = 0
    last_video_slack_ms: Optional[float] = None
    lead_ms: float = 0.0
    codec: str = ""


class Session:
    """One connection to a policy server: a grant spent, a session run."""

    def __init__(self):
        self.clock = Clock()
        self.on_action: Callable[[Action], Optional[bool]] = lambda action: None
        self.on_release: Optional[Callable[[], None]] = None
        self.stats = Stats()
        self._frame_lock = threading.Lock()
        self._frame: Optional[bytes] = None
        self._end_reason: Optional[str] = None
        self._done = threading.Event()
        self._started = False
        self._closing_reason: Optional[str] = None

    # -------------------------------------------------------------- connect

    @classmethod
    def connect(cls, addr: str, token: str, cert_pem: str, timeout: float = 30.0) -> "Session":
        """Dial `addr` (host:port) with the grant, and complete the handshake.
        Blocks; raises ConnectionError when the server refuses or is unreachable."""
        self = cls()
        self._loop = asyncio.new_event_loop()
        self._thread = threading.Thread(target=self._loop.run_forever, name="gi-quic", daemon=True)
        self._thread.start()
        future = asyncio.run_coroutine_threadsafe(self._open(addr, token, cert_pem), self._loop)
        try:
            future.result(timeout=timeout)
        except Exception:
            self._stop_loop()
            raise
        return self

    async def _teardown(self):
        ctx = getattr(self, "_ctx", None)
        if ctx is not None and getattr(self, "_protocol", None) is not None:
            self._ctx = None
            try:
                await asyncio.wait_for(ctx.__aexit__(None, None, None), 3)
            except Exception:
                pass

    def _stop_loop(self):
        """Exit the QUIC context on its own loop, then stop the loop."""
        try:
            asyncio.run_coroutine_threadsafe(self._teardown(), self._loop).result(5)
        except Exception:
            pass
        self._loop.call_soon_threadsafe(self._loop.stop)
        self._thread.join(timeout=2)

    async def _open(self, addr: str, token: str, cert_pem: str):
        host, _, port = addr.rpartition(":")
        host = host.strip("[]")
        pinned = x509.load_pem_x509_certificate(cert_pem.encode()).public_bytes(Encoding.DER)
        config = QuicConfiguration(
            is_client=True,
            server_name=proto.TLS_SERVER_NAME,
            max_datagram_frame_size=65536,
            max_datagram_size=1200,
            idle_timeout=30.0,
            verify_mode=0,                 # ssl.CERT_NONE: pinned by hand below, exactly
            max_data=64 * 1024 * 1024,
            max_stream_data=16 * 1024 * 1024,
        )
        self._ctx = quic_connect(host, int(port), configuration=config, create_protocol=_Protocol,
                                 wait_connected=True)
        try:
            self._protocol: _Protocol = await self._ctx.__aenter__()
        except Exception as error:
            raise ConnectionError(f"could not reach the policy server at {addr}: {error!r}") from error
        p = self._protocol
        if p.peer_cert_der != pinned:
            p._quic.close(error_code=0, reason_phrase="")
            p.transmit()
            raise ConnectionError("the policy server's certificate is not the one the grant pins")
        p.control_stream = p._quic.get_next_available_stream_id(is_unidirectional=False)
        p._quic.send_stream_data(p.control_stream, proto.encode_handshake(token), end_stream=False)
        p.transmit()
        try:
            self.ready: proto.Ready = await asyncio.wait_for(p.ready_future, 30)
        except asyncio.TimeoutError:
            raise ConnectionError("no Ready from the policy server within 30 s")
        if isinstance(self.ready, tuple):
            raise ConnectionError("the server answered with a handshake: not a policy server")
        # The client ends the control stream once Ready is read.
        p._quic.send_stream_data(p.control_stream, b"", end_stream=True)
        p.transmit()
        video = [s for s in self.ready.streams if s.modality == "video"]
        if not self.ready.streams or self.ready.streams[0].modality != "video":
            raise ConnectionError("the model's first stream is not video: this client paces on video")
        self.video_id = 0
        self.video: proto.StreamSpec = video[0]

    # -------------------------------------------------------------- info

    @property
    def streams(self) -> List[proto.StreamSpec]:
        return self.ready.streams

    @property
    def devices(self) -> List[proto.DeviceSpec]:
        return self.ready.devices

    @property
    def alive(self) -> bool:
        return not self._done.is_set()

    # -------------------------------------------------------------- run

    def push_frame(self, rgb: bytes) -> bool:
        """Hand over the newest picture: tightly packed RGB8 at the video
        stream's size. The session sends the newest at each tick. Returns
        False once the session is over."""
        size = self.video.width * self.video.height * 3
        if len(rgb) != size:
            raise ValueError(f"frame is {len(rgb)} bytes, expected {size} "
                             f"({self.video.width}x{self.video.height} RGB8)")
        with self._frame_lock:
            self._frame = bytes(rgb)
        return self.alive

    def start(self):
        """Run: frames go out on the grid, steps come back as on_action edges."""
        if self._started:
            raise RuntimeError("already started")
        self._started = True
        self._encoder = _Encoder(self.video)
        self.stats.codec = proto.CODEC_NAMES[self._encoder.codec]
        self._scheduler = Scheduler(self.ready, self.clock, self._emit)
        self._lead = QuantileLead(self.ready.decision_every_ms * MS, self.video.period_ns)
        self._tick_leads: collections.OrderedDict = collections.OrderedDict()  # tick at -> lead
        self._last_step_at = time.monotonic()
        self._protocol.on_datagram = self._on_datagram
        self._scheduler.start()
        asyncio.run_coroutine_threadsafe(self._watch(), self._loop)
        threading.Thread(target=self._pace, name="gi-video", daemon=True).start()

    def _emit(self, action: Action):
        return self.on_action(action)

    def _on_datagram(self, data: bytes):
        """On the QUIC thread: one step."""
        try:
            msg = proto.decode_actions(data)
        except proto.ProtoError as error:
            self.close(proto.CLOSE_PROTOCOL_ERROR.decode(), why=f"a datagram that is not a step: {error}")
            return
        self._last_step_at = time.monotonic()
        if not self._scheduler.add_step(msg):
            return
        self.stats.steps += 1
        slack = msg.slack[self.video_id] if self.video_id < len(msg.slack) else None
        self.stats.last_video_slack_ms = None if slack is None else slack / MS
        capture_lead = self._tick_leads.get(msg.anchor_at)
        if capture_lead is not None or slack is not None:
            lead = self._lead.observe(slack, capture_lead if capture_lead is not None else self._lead.current())
            self.stats.lead_ms = lead / MS

    def _pace(self):
        """The video grid: tick k at origin + k*period - lead; send the newest frame."""
        period = self.video.period_ns
        origin = self.clock.now()
        k = 1
        while not self._done.is_set():
            lead = self._lead.current()
            target = origin + k * period - lead
            self.clock.sleep_until(target)
            now = self.clock.now()
            if now - target >= period:          # late: take the last elapsed tick, skip the rest
                k += (now - target) // period
                target = origin + k * period - lead
            at, seq = target, k - 1
            self._tick_leads[at] = lead
            while len(self._tick_leads) > 200:
                self._tick_leads.popitem(last=False)
            k += 1
            with self._frame_lock:
                frame = self._frame
            if frame is None:
                self.stats.frames_skipped_no_picture += 1
                continue
            try:
                payload = self._encoder.encode(frame)
            except Exception as error:
                self.close(proto.CLOSE_IO_ERROR.decode(), why=f"the encoder failed: {error!r}")
                return
            if self.clock.now() - at > SEND_FRAME_TIMEOUT_NS:
                self.stats.frames_dropped_late += 1
                continue
            data = proto.packet_header(self.video_id, self._encoder.codec, seq, at) + payload
            self._loop.call_soon_threadsafe(self._send_sample, data)
            self.stats.frames_sent += 1

    def _send_sample(self, data: bytes):
        """On the QUIC thread: one sample, one uni stream, then FIN."""
        q = self._protocol._quic
        try:
            sid = q.get_next_available_stream_id(is_unidirectional=True)
            q.send_stream_data(sid, data, end_stream=True)
            self._protocol.transmit()
        except Exception as error:
            self.stats.frames_dropped_late += 1
            if not self._done.is_set():
                print(f"[gi] frame not sent: {error!r}")

    async def _watch(self):
        """On the QUIC thread: liveness, keep-alive, and the end."""
        p = self._protocol
        while not p.closed_future.done():
            try:
                await asyncio.wait_for(asyncio.shield(p.closed_future), KEEP_ALIVE_S / 2)
            except asyncio.TimeoutError:
                pass
            if p.closed_future.done():
                break
            if time.monotonic() - self._last_step_at > ACTIONS_LIVENESS_S:
                self._close_now(proto.CLOSE_TIMEOUT.decode())
                break
            p._quic.send_ping(0)
            p.transmit()
        reason = self._closing_reason or await p.closed_future
        self._finish(reason)

    def _finish(self, reason: str):
        if self._done.is_set():
            return
        self._end_reason = reason
        self._done.set()
        if hasattr(self, "_scheduler"):
            threading.Thread(target=self._release, daemon=True).start()

    def _release(self):
        self._scheduler.stop()
        if self.on_release:
            try:
                self.on_release()
            except Exception as error:
                print(f"[gi] on_release raised: {error!r}")

    # -------------------------------------------------------------- end

    def _close_now(self, reason: str):
        """On the QUIC thread."""
        if self._closing_reason is None:
            self._closing_reason = f"closed locally ({reason})" if reason else "closed locally"
        try:
            self._protocol._quic.close(error_code=0, reason_phrase=reason)
            self._protocol.transmit()
        except Exception:
            pass
        if not self._started:
            self._finish(self._closing_reason)

    def close(self, reason: str = "closed", why: str = ""):
        """End the session from this side, with `reason` on the wire."""
        if why:
            print(f"[gi] closing: {why}")
        if self._done.is_set():
            return
        self._loop.call_soon_threadsafe(self._close_now, reason)
        if not self._started:
            self._done.wait(2)

    def join(self, timeout: Optional[float] = None) -> str:
        """Block until the session is over; how it ended."""
        self._done.wait(timeout)
        if hasattr(self, "_scheduler"):
            self._scheduler.thread.join(timeout=2)
        return self._end_reason or ""

    def shutdown(self):
        """Close if still open, and stop the QUIC thread."""
        if self.alive:
            self.close("closed")
            self.join(5)
        self._stop_loop()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.shutdown()
