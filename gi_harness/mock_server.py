"""A stand-in policy server: no key, no network, no model.

A Python port of the SDK's examples/mock-server. It speaks the protocol,
declares what the real `london` model reads (512x288 video at 20 Hz, H.264
or RGB24, plus stereo audio) and a keyboard and a mouse, checks every frame
the way the real server says it does, and answers each decision with a fixed
script: W, D, S, A held a second each, the mouse drifting in a circle, a left
click and a wheel notch every few seconds.

    python -m gi_harness.mock_server [--port 4433] [--cert-out mock_cert.pem]
"""

import argparse
import asyncio
import datetime
import math
import time

from aioquic.asyncio import QuicConnectionProtocol, serve
from aioquic.quic import events
from aioquic.quic.configuration import QuicConfiguration
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

from . import proto

DECISION_MS, ACTION_MS = 100, 50
W, H = 512, 288
KEY = lambda i: (0x07 << 16) | i  # noqa: E731
BUTTON_1 = (0x09 << 16) | 1


def ready() -> proto.Ready:
    return proto.Ready(
        model_id="mock",
        streams=[
            proto.StreamSpec("video", "video", width=W, height=H, sample_rate=20, codecs=[proto.H264, proto.RGB24]),
            proto.StreamSpec("audio", "audio", channels=2, sample_rate=32000, codecs=[proto.PCM16, proto.PCM32]),
        ],
        action_every_ms=ACTION_MS, decision_every_ms=DECISION_MS, delay_ms=DECISION_MS,
        devices=[
            proto.DeviceSpec("keyboard", proto.KEYBOARD, []),
            proto.DeviceSpec("mouse", proto.MOUSE, [proto.MOUSE_X, proto.MOUSE_Y, proto.WHEEL, proto.AC_PAN]),
        ],
    )


def script(t: float):
    keys = [0x1A, 0x07, 0x16, 0x04]  # W, D, S, A
    every = lambda period: (t % period) < ACTION_MS / 1000  # noqa: E731
    mouse = proto.DeviceState([], [math.cos(t * 1.5) * 4.0, math.sin(t * 1.5) * 4.0, 0.0, 0.0])
    if every(5.0) and t >= 1.0:
        mouse.buttons.append(BUTTON_1)
    if every(7.0) and t >= 1.0:
        mouse.axes[2] = 1.0
    return [proto.DeviceState([KEY(keys[int(t) % 4])], []), mouse]


def make_cert():
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "rcgen self signed cert")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1)).not_valid_after(now + datetime.timedelta(days=7))
            .add_extension(x509.SubjectAlternativeName([x509.DNSName(proto.TLS_SERVER_NAME)]), critical=False)
            .sign(key, hashes.SHA256()))
    return cert, key


class MockProtocol(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.control = bytearray()
        self.handshaken = False
        self.uni = {}                    # stream id -> bytearray
        self.newest = None               # (seq, at)
        self.frames = self.bad = self.steps = 0
        self.errors = []
        self.started = time.monotonic()
        self.task = None
        self._decoder = None

    def quic_event_received(self, event):
        if isinstance(event, events.StreamDataReceived):
            if event.stream_id % 4 == 0:      # client bidi: control
                self.control += event.data
                if not self.handshaken and len(self.control) >= 4:
                    n = int.from_bytes(self.control[:4], "big")
                    if len(self.control) >= 4 + n:
                        msg = proto.decode_control(bytes(self.control[4:4 + n]))
                        if not (isinstance(msg, tuple) and msg[0] == "handshake"):
                            return self.fail("first message is not a handshake")
                        self.handshaken = True
                        print(f"[mock] handshake, token {msg[1][:12]!r}...")
                        self._quic.send_stream_data(event.stream_id, proto.encode_ready(ready()), end_stream=True)
                        self.transmit()
                        self.task = asyncio.ensure_future(self.decide())
            elif event.stream_id % 4 == 2:    # client uni: one sample
                buf = self.uni.setdefault(event.stream_id, bytearray())
                buf += event.data
                if event.end_stream:
                    self.sample(bytes(self.uni.pop(event.stream_id)))
        elif isinstance(event, events.StreamReset):
            self.uni.pop(event.stream_id, None)      # an abandoned frame: dropped
        elif isinstance(event, events.ConnectionTerminated):
            print(f"[mock] session over: the client closed: {event.reason_phrase!r}; "
                  f"{self.frames} frames ok, {self.bad} refused")
            if self.task:
                self.task.cancel()

    def fail(self, why):
        print(f"[mock] protocol error: {why}")
        self.errors.append(why)
        self._quic.close(error_code=0, reason_phrase=proto.CLOSE_PROTOCOL_ERROR.decode())
        self.transmit()

    def sample(self, data: bytes):
        if not self.handshaken:
            return self.fail("a sample before the handshake")
        try:
            stream, codec, seq, at = proto.parse_packet_header(data[:proto.PACKET_HEADER_LEN])
        except proto.ProtoError as error:
            return self.fail(f"header: {error}")
        payload = data[proto.PACKET_HEADER_LEN:]
        spec = ready().streams[stream] if stream < 2 else None
        if spec is None:
            return self.fail(f"unknown stream {stream}")
        if codec not in spec.codecs:
            return self.fail(f"stream {stream} not offered in {proto.CODEC_NAMES[codec]}")
        if stream == 0:
            if codec == proto.RGB24 and len(payload) != W * H * 3:
                return self.fail(f"rgb24 frame of {len(payload)} bytes")
            if codec == proto.H264:
                got = self.decode_h264(payload)
                if got != (W, H):
                    return self.fail(f"h264 frame decodes to {got}, expected {(W, H)}")
            self.frames += 1
            if self.newest is None or seq > self.newest[0]:
                self.newest = (seq, at)

    def decode_h264(self, payload: bytes):
        """Like the server: each frame decodable on its own, so a fresh decoder per frame."""
        import av
        try:
            decoder = av.CodecContext.create("h264", "r")
            frames = decoder.decode(av.Packet(payload)) + decoder.decode(None)
            return (frames[0].width, frames[0].height) if frames else None
        except Exception as error:
            return f"undecodable: {error}"

    async def decide(self):
        last_report = time.monotonic()
        while True:
            await asyncio.sleep(DECISION_MS / 1000)
            if self.newest is None:
                continue
            anchor, anchor_at = self.newest
            t = time.monotonic() - self.started
            states = [proto.ControlState(i * ACTION_MS, script(t + i * ACTION_MS / 1000))
                      for i in range(DECISION_MS // ACTION_MS)]
            # The Rust mock reports a slack of 0, which a lead controller reads as a
            # miss forever; report a comfortable 6 ms so the lead settles instead.
            msg = proto.ActionsMsg(states, anchor, anchor_at, [6_000_000, None])
            self._quic.send_datagram_frame(proto.encode_actions(msg))
            self.transmit()
            self.steps += 1
            if time.monotonic() - last_report >= 2:
                print(f"[mock] last 2 s: {self.frames} frames in, {self.steps} steps out (anchor {anchor})")
                self.frames = self.steps = 0
                last_report = time.monotonic()


async def main_async(port: int, cert_out: str):
    cert, key = make_cert()
    config = QuicConfiguration(is_client=False, max_datagram_frame_size=65536, max_datagram_size=1200,
                               max_data=64 * 1024 * 1024, max_stream_data=16 * 1024 * 1024)
    config.certificate, config.private_key = cert, key
    await serve("127.0.0.1", port, configuration=config, create_protocol=MockProtocol)
    with open(cert_out, "wb") as f:
        f.write(cert.public_bytes(serialization.Encoding.PEM))
    print(f"[mock] listening on 127.0.0.1:{port}, certificate in {cert_out}")
    await asyncio.Future()


def main():
    parser = argparse.ArgumentParser(description="GI mock policy server")
    parser.add_argument("--port", type=int, default=4433)
    parser.add_argument("--cert-out", default="mock_cert.pem")
    args = parser.parse_args()
    try:
        asyncio.run(main_async(args.port, args.cert_out))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
