"""GI's policy-server wire format, in Python.

A reimplementation of the `policy_proto` crate (gi-policy-server 9ea5f33):

- Control messages (the control stream) are a 4-byte big-endian length, then
  the message in bincode's *standard* config.
- Action steps (server datagrams) are a bincode `ActionsMsg`, the whole datagram.
- Samples (one client uni stream each) are a fixed 22-byte header, then the
  codec's raw bytes, then FIN.

bincode standard config: unsigned ints are varints (< 251 one byte; else a
marker 251/252/253 then u16/u32/u64 little-endian), signed ints are zigzagged
then varint'd, u8 is a raw byte, f32 is 4 bytes LE, bool one byte, strings and
Vecs a varint length then the items, Option a 0/1 byte, enums a varint
variant index then the fields.
"""

import struct
from dataclasses import dataclass, field
from typing import List, Optional

# ---------------------------------------------------------------- constants

TLS_SERVER_NAME = "policy-server"
MAX_CONTROL_MESSAGE_SIZE = 64 * 1024
PACKET_HEADER_LEN = 22

# Codec wire bytes (also their bincode variant indices).
RGB24, H264, PCM32, PCM16 = 0, 1, 2, 3
CODEC_NAMES = {RGB24: "rgb24", H264: "h264", PCM32: "pcm32", PCM16: "pcm16"}
VIDEO_CODECS = (RGB24, H264)

# HID usages the protocol names.
MOUSE_X, MOUSE_Y, WHEEL, AC_PAN = 0x00010030, 0x00010031, 0x00010038, 0x000C0238
KEYBOARD, MOUSE = 0x00010006, 0x00010002

# Close reasons (QUIC CONNECTION_CLOSE reason phrases).
CLOSE_PROTOCOL_ERROR = b"protocol_error"
CLOSE_TIMEOUT = b"timeout"
CLOSE_INTERNAL_ERROR = b"internal_error"
CLOSE_IO_ERROR = b"io_error"
CLOSE_BIND_FAILED = b"bind_failed"


class ProtoError(Exception):
    pass


# ---------------------------------------------------------------- bincode


class Writer:
    def __init__(self):
        self.buf = bytearray()

    def varint(self, n: int):
        if n < 0:
            raise ProtoError(f"negative unsigned {n}")
        if n < 251:
            self.buf.append(n)
        elif n < 1 << 16:
            self.buf.append(251)
            self.buf += struct.pack("<H", n)
        elif n < 1 << 32:
            self.buf.append(252)
            self.buf += struct.pack("<I", n)
        elif n < 1 << 64:
            self.buf.append(253)
            self.buf += struct.pack("<Q", n)
        else:
            raise ProtoError(f"{n} is past u64")

    def zigzag(self, n: int):
        self.varint((n << 1) if n >= 0 else ((-n << 1) - 1))

    def u8(self, n: int):
        self.buf.append(n & 0xFF)

    def f32(self, x: float):
        self.buf += struct.pack("<f", x)

    def string(self, s: str):
        data = s.encode("utf-8")
        self.varint(len(data))
        self.buf += data

    def bytes(self) -> bytes:
        return bytes(self.buf)


class Reader:
    def __init__(self, data: bytes):
        self.data, self.pos = memoryview(data), 0

    def _take(self, n: int) -> memoryview:
        if self.pos + n > len(self.data):
            raise ProtoError("message ends early")
        out = self.data[self.pos:self.pos + n]
        self.pos += n
        return out

    def varint(self) -> int:
        first = self._take(1)[0]
        if first < 251:
            return first
        if first == 251:
            return struct.unpack("<H", self._take(2))[0]
        if first == 252:
            return struct.unpack("<I", self._take(4))[0]
        if first == 253:
            return struct.unpack("<Q", self._take(8))[0]
        raise ProtoError(f"varint marker {first} is not supported")

    def zigzag(self) -> int:
        n = self.varint()
        return (n >> 1) ^ -(n & 1)

    def u8(self) -> int:
        return self._take(1)[0]

    def f32(self) -> float:
        return struct.unpack("<f", self._take(4))[0]

    def string(self) -> str:
        return bytes(self._take(self.varint())).decode("utf-8")

    def option(self) -> bool:
        tag = self.u8()
        if tag > 1:
            raise ProtoError(f"option tag {tag}")
        return tag == 1

    def end(self):
        if self.pos != len(self.data):
            raise ProtoError(f"{len(self.data) - self.pos} bytes past the message: "
                             "the server speaks another shape of the protocol")


# ---------------------------------------------------------------- messages


@dataclass
class StreamSpec:
    name: str
    modality: str               # "video" or "audio"
    width: int = 0              # video
    height: int = 0             # video
    channels: int = 0           # audio
    sample_rate: int = 0        # samples per second on the stream's grid
    codecs: List[int] = field(default_factory=list)

    @property
    def period_ns(self) -> int:
        return round(1e9 / self.sample_rate)


@dataclass
class DeviceSpec:
    name: str
    kind: int
    axes: List[int]


@dataclass
class Ready:
    model_id: str
    streams: List[StreamSpec]
    action_every_ms: int
    decision_every_ms: int
    delay_ms: int
    devices: List[DeviceSpec]


@dataclass
class DeviceState:
    buttons: List[int]
    axes: List[float]


@dataclass
class ControlState:
    offset_ms: int
    devices: List[DeviceState]


@dataclass
class ActionsMsg:
    states: List[ControlState]
    anchor: int
    anchor_at: int
    slack: List[Optional[int]]


# ControlMessage variant indices.
_HANDSHAKE, _READY = 0, 1
# Modality variant indices.
_VIDEO, _AUDIO = 0, 1


def encode_handshake(token: str) -> bytes:
    """The framed Handshake: the connection's first and only client message."""
    w = Writer()
    w.varint(_HANDSHAKE)
    w.string(token)
    payload = w.bytes()
    return struct.pack(">I", len(payload)) + payload


def encode_ready(ready: Ready) -> bytes:
    """The framed Ready (the mock server's half)."""
    w = Writer()
    w.varint(_READY)
    w.string(ready.model_id)
    w.varint(len(ready.streams))
    for s in ready.streams:
        w.string(s.name)
        if s.modality == "video":
            w.varint(_VIDEO)
            w.varint(s.width)
            w.varint(s.height)
        else:
            w.varint(_AUDIO)
            w.varint(s.channels)
        w.varint(s.sample_rate)
        w.varint(len(s.codecs))
        for c in s.codecs:
            w.varint(c)
    w.varint(ready.action_every_ms)
    w.varint(ready.decision_every_ms)
    w.varint(ready.delay_ms)
    w.varint(len(ready.devices))
    for d in ready.devices:
        w.string(d.name)
        w.varint(d.kind)
        w.varint(len(d.axes))
        for a in d.axes:
            w.varint(a)
    payload = w.bytes()
    return struct.pack(">I", len(payload)) + payload


def decode_control(payload: bytes):
    """A control message's payload (after the length word): a Ready, or
    ("handshake", token)."""
    r = Reader(payload)
    variant = r.varint()
    if variant == _HANDSHAKE:
        token = r.string()
        r.end()
        return ("handshake", token)
    if variant != _READY:
        raise ProtoError(f"unknown control message variant {variant}")
    model_id = r.string()
    streams = []
    for _ in range(r.varint()):
        name = r.string()
        modality = r.varint()
        if modality == _VIDEO:
            spec = StreamSpec(name, "video", width=r.varint(), height=r.varint())
        elif modality == _AUDIO:
            spec = StreamSpec(name, "audio", channels=r.varint())
        else:
            raise ProtoError(f"unknown modality variant {modality}")
        spec.sample_rate = r.varint()
        spec.codecs = [r.varint() for _ in range(r.varint())]
        streams.append(spec)
    action_every_ms, decision_every_ms, delay_ms = r.varint(), r.varint(), r.varint()
    devices = []
    for _ in range(r.varint()):
        name, kind = r.string(), r.varint()
        devices.append(DeviceSpec(name, kind, [r.varint() for _ in range(r.varint())]))
    r.end()
    return Ready(model_id, streams, action_every_ms, decision_every_ms, delay_ms, devices)


def encode_actions(msg: ActionsMsg) -> bytes:
    """An actions datagram (the mock server's half)."""
    w = Writer()
    w.varint(len(msg.states))
    for state in msg.states:
        w.varint(state.offset_ms)
        w.varint(len(state.devices))
        for d in state.devices:
            w.varint(len(d.buttons))
            for b in d.buttons:
                w.varint(b)
            w.varint(len(d.axes))
            for a in d.axes:
                w.f32(a)
    w.varint(msg.anchor)
    w.zigzag(msg.anchor_at)
    w.varint(len(msg.slack))
    for s in msg.slack:
        if s is None:
            w.u8(0)
        else:
            w.u8(1)
            w.zigzag(s)
    return w.bytes()


def decode_actions(datagram: bytes) -> ActionsMsg:
    r = Reader(datagram)
    states = []
    for _ in range(r.varint()):
        offset_ms = r.varint()
        devices = []
        for _ in range(r.varint()):
            buttons = [r.varint() for _ in range(r.varint())]
            axes = [r.f32() for _ in range(r.varint())]
            devices.append(DeviceState(buttons, axes))
        states.append(ControlState(offset_ms, devices))
    anchor = r.varint()
    anchor_at = r.zigzag()
    slack = [r.zigzag() if r.option() else None for _ in range(r.varint())]
    r.end()
    return ActionsMsg(states, anchor, anchor_at, slack)


# ---------------------------------------------------------------- samples


def packet_header(stream: int, codec: int, seq: int, at_ns: int) -> bytes:
    """A whole sample's header: stream id, codec, fragment 0 of 1, seq, stamp."""
    return struct.pack(">BBHHQq", stream, codec, 0, 1, seq, at_ns)


def parse_packet_header(h: bytes):
    stream, codec, frag_index, frag_count, seq, at = struct.unpack(">BBHHQq", h)
    if codec not in CODEC_NAMES:
        raise ProtoError(f"unknown codec byte {codec:#04x}")
    if frag_count != 1 or frag_index != 0:
        raise ProtoError(f"fragment {frag_index} of {frag_count}")
    return stream, codec, seq, at
