"""Wire-format checks: hand-worked bincode vectors and round trips.

    python -m unittest discover tests
"""

import struct
import sys
import pathlib
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from gi_harness import proto  # noqa: E402


class Bincode(unittest.TestCase):
    def test_varint_boundaries(self):
        cases = {0: b"\x00", 250: b"\xfa", 251: b"\xfb\xfb\x00", 65535: b"\xfb\xff\xff",
                 65536: b"\xfc\x00\x00\x01\x00", 2**32: b"\xfd" + struct.pack("<Q", 2**32)}
        for n, want in cases.items():
            w = proto.Writer()
            w.varint(n)
            self.assertEqual(w.bytes(), want, n)
            self.assertEqual(proto.Reader(want).varint(), n)

    def test_zigzag(self):
        for n, want in {0: 0, -1: 1, 1: 2, -2: 3, 2: 4}.items():
            w = proto.Writer()
            w.zigzag(n)
            self.assertEqual(proto.Reader(w.bytes()).varint(), want)
            self.assertEqual(proto.Reader(w.bytes()).zigzag(), n)
        stamp = 1_700_000_000_123_456_700
        w = proto.Writer()
        w.zigzag(stamp)
        self.assertEqual(proto.Reader(w.bytes()).zigzag(), stamp)

    def test_handshake_vector(self):
        # ControlMessage::Handshake is variant 0, then the token as varint length + bytes.
        self.assertEqual(proto.encode_handshake("abc"), b"\x00\x00\x00\x05" + b"\x00\x03abc")

    def test_ready_round_trip(self):
        from gi_harness.mock_server import ready
        r = ready()
        framed = proto.encode_ready(r)
        self.assertEqual(int.from_bytes(framed[:4], "big"), len(framed) - 4)
        self.assertEqual(proto.decode_control(framed[4:]), r)

    def test_ready_vector(self):
        # The Rust test's fixture: model "fixture-0", one 4x2 video at 10 Hz in rgb24,
        # timings 50/100/100, a keyboard and a mouse with its four axes.
        r = proto.Ready("fixture-0", [proto.StreamSpec("video", "video", width=4, height=2, sample_rate=10,
                                                       codecs=[proto.RGB24])], 50, 100, 100,
                        [proto.DeviceSpec("keyboard", proto.KEYBOARD, []),
                         proto.DeviceSpec("mouse", proto.MOUSE,
                                          [proto.MOUSE_X, proto.MOUSE_Y, proto.WHEEL, proto.AC_PAN])])
        body = proto.encode_ready(r)[4:]
        want = (b"\x01" + b"\x09fixture-0" + b"\x01" + b"\x05video" + b"\x00\x04\x02" + b"\x0a" + b"\x01\x00"
                + b"\x32\x64\x64" + b"\x02"
                + b"\x08keyboard" + b"\xfc" + struct.pack("<I", 0x00010006) + b"\x00"
                + b"\x05mouse" + b"\xfc" + struct.pack("<I", 0x00010002) + b"\x04"
                + b"\xfc" + struct.pack("<I", 0x00010030) + b"\xfc" + struct.pack("<I", 0x00010031)
                + b"\xfc" + struct.pack("<I", 0x00010038) + b"\xfc" + struct.pack("<I", 0x000C0238))
        self.assertEqual(body, want)

    def test_actions_round_trip_and_trailing_bytes(self):
        msg = proto.ActionsMsg(
            [proto.ControlState(0, [proto.DeviceState([0x0007001A], []),
                                    proto.DeviceState([], [1.5, -2.0, 0.0, 0.0])]),
             proto.ControlState(50, [proto.DeviceState([], []), proto.DeviceState([0x00090001], [0.0] * 4)])],
            anchor=1234, anchor_at=1_700_000_000_000_000_000, slack=[-3_000_000, None])
        data = proto.encode_actions(msg)
        self.assertEqual(proto.decode_actions(data), msg)
        with self.assertRaises(proto.ProtoError):
            proto.decode_actions(data + b"\x00")
        self.assertLessEqual(len(data), 1162)

    def test_packet_header_layout(self):
        h = proto.packet_header(3, proto.H264, 0x0102030405060708, -5)
        self.assertEqual(len(h), proto.PACKET_HEADER_LEN)
        self.assertEqual(h[0:2], bytes([3, proto.H264]))
        self.assertEqual(h[2:6], bytes([0, 0, 0, 1]))
        self.assertEqual(h[6:14], bytes([1, 2, 3, 4, 5, 6, 7, 8]))
        self.assertEqual(h[14:22], struct.pack(">q", -5))
        self.assertEqual(proto.parse_packet_header(h), (3, proto.H264, 0x0102030405060708, -5))


if __name__ == "__main__":
    unittest.main()
