"""Session checks against the Python mock server, and the scheduler on its own.

    python -m unittest discover tests
"""

import os
import pathlib
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from gi_harness import proto  # noqa: E402
from gi_harness.mock_server import make_cert  # noqa: E402
from gi_harness.session import MS, Clock, Scheduler, Session, _Encoder  # noqa: E402
from cryptography.hazmat.primitives import serialization  # noqa: E402

PORT = 4499


class WithMock(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.mkdtemp()
        cert = pathlib.Path(cls.folder) / "cert.pem"
        cls.mock = subprocess.Popen([sys.executable, "-m", "gi_harness.mock_server", "--port", str(PORT),
                                     "--cert-out", str(cert)], cwd=str(ROOT),
                                    stdout=subprocess.DEVNULL, env=dict(os.environ, PYTHONUNBUFFERED="1"))
        for _ in range(100):
            if cert.is_file() and cert.stat().st_size:
                break
            time.sleep(0.1)
        time.sleep(0.2)
        cls.cert = cert.read_text()

    @classmethod
    def tearDownClass(cls):
        cls.mock.terminate()

    def test_a_wrong_certificate_is_refused(self):
        other, _ = make_cert()
        pem = other.public_bytes(serialization.Encoding.PEM).decode()
        with self.assertRaisesRegex(ConnectionError, "certificate"):
            Session.connect(f"127.0.0.1:{PORT}", "t", pem, timeout=10)

    def test_a_session_runs_and_ends(self):
        session = Session.connect(f"127.0.0.1:{PORT}", "t", self.cert)
        self.assertEqual(session.ready.model_id, "mock")
        self.assertEqual([d.name for d in session.devices], ["keyboard", "mouse"])
        got = []
        session.on_action = got.append
        v = session.video
        session.push_frame(bytes(v.width * v.height * 3))
        session.start()
        deadline = time.monotonic() + 8
        while session.stats.steps <= 10 and time.monotonic() < deadline:
            time.sleep(0.1)
        session.close("test_done")
        reason = session.join(5)
        session.shutdown()
        self.assertIn("test_done", reason)
        self.assertGreater(session.stats.frames_sent, 10)
        self.assertGreater(session.stats.steps, 10)
        kinds = {a.kind for a in got}
        self.assertIn("button", kinds)
        self.assertIn("move", kinds)
        # Every press is released by the end.
        held = set()
        for a in got:
            if a.kind == "button":
                (held.add if a.pressed else held.discard)((a.device, a.usage))
        self.assertEqual(held, set())


class EncoderChoice(unittest.TestCase):
    def test_server_preference_order(self):
        spec = proto.StreamSpec("video", "video", width=64, height=36, sample_rate=10, codecs=[proto.RGB24, proto.H264])
        self.assertEqual(_Encoder(spec).codec, proto.RGB24)
        spec.codecs = [proto.H264, proto.RGB24]
        enc = _Encoder(spec)
        self.assertEqual(enc.codec, proto.H264)
        data = enc.encode(bytes(64 * 36 * 3))
        self.assertTrue(data.startswith(b"\x00\x00\x00\x01") or data.startswith(b"\x00\x00\x01"), data[:8])
        spec.codecs = [proto.PCM16]
        with self.assertRaises(ConnectionError):
            _Encoder(spec)


class SchedulerOrder(unittest.TestCase):
    def test_older_steps_are_dropped_and_moves_sum(self):
        ready = proto.Ready("m", [], 50, 100, 100, [proto.DeviceSpec("mouse", proto.MOUSE, [proto.MOUSE_X, proto.MOUSE_Y])])
        clock, out = Clock(), []
        s = Scheduler(ready, clock, out.append)
        s.start()
        now = clock.now()
        step = lambda anchor, dx: proto.ActionsMsg(  # noqa: E731
            [proto.ControlState(0, [proto.DeviceState([], [dx, 0.0])])], anchor, now - 100 * MS + 10 * MS, [0])
        self.assertTrue(s.add_step(step(5, 10.0)))
        self.assertFalse(s.add_step(step(4, 99.0)))   # older: dropped
        self.assertFalse(s.add_step(step(5, 99.0)))   # same: dropped
        time.sleep(0.2)
        s.stop()
        moves = [a for a in out if a.kind == "move"]
        self.assertGreater(len(moves), 1)               # spread, not one jump
        self.assertEqual(sum(a.dx for a in moves), 10)


if __name__ == "__main__":
    unittest.main()
