# General Intuition harness (Python and Rust)

Send frames to a GI policy and get its keyboard and mouse input back. The Python bridge is the default; an optional Rust bridge uses GI's official `policy_sdk`. Both speak the same localhost protocol to the Godot game, so you can choose either runtime to play the same game.

```
your program  --frames (RGB8)-->  bridge  --QUIC: H.264 frames-->  GI policy server
              <--input (JSON)--           <--datagrams: steps--
```

| Path | What it is |
| --- | --- |
| `gi_harness/proto.py` | The wire format: bincode control messages, 22-byte sample headers, action datagrams |
| `gi_harness/session.py` | The session: QUIC with a pinned certificate, handshake, frame pacing on the model's grid with adaptive lead, H.264 encoding, step scheduling with 5 ms mouse sub-moves |
| `gi_harness/api.py` | The REST API: models, create and end sessions, steer, reset |
| `gi_harness/bridge.py` | Runs one session and serves it on `127.0.0.1:7777` for any language |
| `gi_harness/client.py` | Python client for the bridge (standard library only) |
| `gi_harness/mock_server.py` | An offline stand-in policy server that speaks the same protocol |
| `examples/example_client.py` | Sends a synthetic square, or your screen, and prints GI's input |
| `tests/` | Wire-format vectors, end-to-end session against the mock, scheduler |
| `PROMPTS.md` | GI's guide to wording and timing instructions |
| `rust_bridge/` | Rust bridge using the official QUIC SDK; it drives the same Godot game |

## Setup

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
cp .env.example .env
```

Put your key in `.env` in this folder: `GI_API_KEY=...`, `GI_MODEL_ID=london`. Leave `GI_REGION` blank to use the API default, or set a region accepted by your account. `.env` is git-ignored. Never commit it.

## Choose the game runtime

`game/play.sh` starts the same Godot game with either bridge. Python remains the default. The Rust setup downloads the SDK source into ignored `gi-sdk/` and builds the Rust bridge:

```sh
./game/play.sh                         # Python bridge
./game/play.sh --mock                  # offline Python mock
./scripts/setup_rust_sdk.sh            # one-time Rust SDK setup/build
GI_BACKEND=rust ./game/play.sh         # Rust bridge
GI_BACKEND=rust ./game/play.sh --duel 2
```

The Rust bridge connects through the official QUIC SDK and forwards the same Godot frames and actions as the Python bridge. The offline mock is currently supported by Python only.

Rust action events go to the game without being logged by default, which avoids synchronous console I/O on every mouse sub-move. Set `GI_LOG_ACTIONS=1` when you need verbose action logs.

## Run

You need two terminals.

```sh
# terminal 1: the bridge
.venv/bin/python -m gi_harness.bridge --mock --seconds 60    # offline, no key
.venv/bin/python -m gi_harness.bridge --seconds 120          # real GI
.venv/bin/python -m gi_harness.bridge --instruction "Move right" --actions my_keys.json

# terminal 2: your program
.venv/bin/python examples/example_client.py
.venv/bin/python examples/example_client.py --screen         # pip install pillow
```

The bridge creates the session through the API, connects, ends the session when your client disconnects or `--seconds` is up, and calls `DELETE /v1/sessions/{id}` on the way out.

Without the bridge, use the session directly from Python:

```python
from gi_harness.api import GIApi
from gi_harness.session import Session

api = GIApi()
created = api.create_session("london")  # omit region to use the API default
grant = created["policy_connection"]
with Session.connect(grant["addr"], grant["token"], grant["cert_pem"]) as s:
    s.on_action = print                    # Action(kind, device, usage, name, pressed, dx, dy, delta)
    s.push_frame(first_frame)              # RGB8, s.video.width x s.video.height
    s.start()
    while s.alive:
        s.push_frame(render())             # whenever you draw; the newest goes out at each tick
api.end_session(created["id"])
```

## Bridge protocol (any language)

Open a TCP connection to `127.0.0.1:7777`. Each direction uses a different format.

**From you to the bridge:** binary messages, each `type (1 byte) | length (uint32, big-endian) | payload`.

| Type | Payload |
| --- | --- |
| `F` | One frame: tightly packed RGB8 at the hello's `width` × `height` |
| `S` | Instruction, UTF-8 (empty clears it) |
| `R` | Reset the policy's context |
| `Q` | End the session |

**From the bridge to you:** one JSON object per line.
- The first line is always a `hello`, with the video size, the devices and the model's timings.
- After that come `action` lines:
  - `button` has `name` (`KeyW`, `Space`, `MouseLeft`, …) and `pressed`.
  - `move` has `dx` and `dy`. These are already smoothed, so apply each as it arrives.
  - `axis` has `name` (`Wheel`, `AcPan`) and `delta`.
- You may also get `release_all` (let go of everything), `error`, and finally `end`.

## How it maps to GI's protocol

These are the details the rewrite had to get right, all taken from the SDK source:

- **Connection.** QUIC to the grant's `addr`, with the TLS name `policy-server`, 1200-byte packets and datagrams enabled. The server's certificate must be byte-for-byte the one in the grant. Any other certificate is refused, which the tests check.
- **Handshake.** On the first bidirectional stream, the client sends a framed bincode `Handshake{token}`. The server answers with `Ready{model_id, streams, action_every_ms, decision_every_ms, delay_ms, devices}`, and the client then finishes that stream.
- **Frames.**
  - Each frame goes on its own unidirectional stream, as a 22-byte header (stream id, codec, fragment 0 of 1, seq, at) followed by the frame data.
  - `seq` is the frame's tick number on the video grid, and `at` is the tick's time in ns since the epoch, measured on a monotonic clock.
  - The codec is the first one the server offers that we can produce. For H.264, every frame is a standalone IDR picture with its parameter sets (PyAV's libx264, ultrafast and zerolatency settings).
- **Lead.** Ticks fire earlier than the grid by a lead taken from each step's video slack. This is a port of the SDK's `QuantileLead`: 1% miss rate, 4 ms margin.
- **Steps.**
  - Each step arrives as one bincode `ActionsMsg` datagram. A step older than the newest one seen is dropped.
  - State `i` is due at `anchor_at + delay + offset_ms`. Buttons are levels, which the scheduler turns into press and release edges.
  - Mouse X/Y deltas are spread over the action period in 5 ms sub-moves, with fractions carried over. The wheel is applied at once.
  - A state more than one action period late has its movement skipped.
- **Liveness.** A ping goes out every 5 s. If no step arrives for 30 s, the client closes with `timeout`. Everything still held is released when the session ends.

## Status

- **Tested:**
  - 11 tests pass, covering hand-worked bincode vectors, round trips and the packet layout.
  - A full session runs against the mock: H.264 frames decoded and checked by the mock, steps realized as input, certificate pinning, raw-RGB codec choice, old steps dropped, and every key released at the end.
  - End to end, bridge plus example client against the mock: about 20 fps accepted, 0 frames refused, about 10 steps a second, and a clean close.
- **Not yet tested against the real GI server.** The mock is my port of GI's mock, so it shares my reading of the protocol. The first real run is the real test. If the server closes with `protocol_error`, the bridge prints the reason.
- **Not ported:** audio input (the server pads silence when it's missing), the SDK's 50 ms abandon-a-stale-stream reset, the reliable-transport variant, and its detailed stats.
- **Version lock.** The protocol has no version number, so a GI server update that changes a message's shape will break this client. Re-port it from the new SDK if that happens.
- **Terms.** Don't use it on competitive games: GI's terms strike accounts for it.
