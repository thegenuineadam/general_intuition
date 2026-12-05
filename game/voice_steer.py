"""Voice steering: speak into the mic, GI gets your words as its order.

    .venv/bin/python game/voice_steer.py                 # live mic (started by play.sh)
    .venv/bin/python game/voice_steer.py --model base.en # slower, more accurate
    .venv/bin/python game/voice_steer.py --test "Jump"   # no mic: send one line and exit
    .venv/bin/python game/voice_steer.py --wav say.wav   # no mic: transcribe a file and send

Pipeline: microphone -> utterances -> local whisper (faster-whisper) -> one
UDP packet per utterance to the game (scripts/voice.gd, port 8790).

The game says when to listen, on UDP 8791: "ptt 1"/"ptt 0" while its
push-to-talk key (V) is held - the clip goes the instant V is let go, no
waiting for quiet - and "mic 1"/"mic 0" for hands-free mode (MIC button),
where an utterance ends after 0.25 s of quiet. With both off nothing is
transcribed, and only the newest clip is ever transcribed, so room chatter
can't build a backlog in front of your order. Keep orders short and GI-shaped: verb first, colours, no
negation ("Fly through the blue ring"). Capped at 120 characters.

Built for low latency: transcription runs on its own thread so the mic never
pauses, the model is warmed up before listening, Apple-GPU (MPS) is tried
first, and an utterance ends after only 0.25 s of quiet - so speak, stop, and
it is away (or hold V and let go). First run downloads the model (~75 MB); macOS will ask for
microphone permission for your terminal.
"""

import argparse
import queue
import socket
import sys
import threading
import time

MAX_CHARS = 120
RATE = 16000
BLOCK = RATE // 20  # 50 ms blocks: fine-grained end-of-speech detection
CONTROL_PORT = 8791


def send(sock, port, text):
    text = " ".join(text.split()).strip()[:MAX_CHARS]
    if len(text) < 2:
        return False
    sock.sendto(text.encode("utf-8"), ("127.0.0.1", port))
    print(f'-> "{text}" ({len(text)} chars)', flush=True)
    return True


def load_model(name):
    import numpy as np
    from faster_whisper import WhisperModel
    model = None
    for device, kind in (("mps", "float16"), ("cpu", "int8")):
        try:
            print(f"loading {name} on {device}...", flush=True)
            model = WhisperModel(name, device=device, compute_type=kind)
            list(model.transcribe(np.zeros(RATE // 2, np.float32), language="en",
                                  beam_size=1, without_timestamps=True)[0])  # warm up
            break
        except Exception as e:
            print(f"  {device} failed ({e}); trying next", flush=True)
            model = None
    if model is None:
        raise SystemExit("no whisper backend worked")
    print("ready", flush=True)
    return model


def transcribe(model, audio):
    segments, _ = model.transcribe(audio, language="en", beam_size=1,
                                   without_timestamps=True,
                                   condition_on_previous_text=False)
    return " ".join(s.text.strip() for s in segments).strip().strip(".")


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--model", default="tiny.en", help="faster-whisper model (tiny.en/base.en/small.en)")
    p.add_argument("--test", help="send this text over UDP and exit (no mic, no model)")
    p.add_argument("--wav", help="transcribe this 16 kHz mono wav and send it (no mic)")
    p.add_argument("--energy", type=float, default=0.012, help="speech threshold (rms)")
    p.add_argument("--silence", type=float, default=0.25, help="seconds of quiet that end an utterance")
    p.add_argument("--max-s", type=float, default=6.0, help="longest utterance")
    p.add_argument("--hands-free", action="store_true",
                   help="start with the mic on (the game normally switches it)")
    args = p.parse_args()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    if args.test:
        return 0 if send(sock, args.port, args.test) else 1

    import numpy as np

    if args.wav:
        import wave
        with wave.open(args.wav, "rb") as f:
            assert f.getframerate() == RATE and f.getnchannels() == 1, "need 16 kHz mono wav"
            audio = np.frombuffer(f.readframes(f.getnframes()), np.int16).astype(np.float32) / 32768.0
        text = transcribe(load_model(args.model), audio)
        print(f'heard: "{text}"')
        return 0 if send(sock, args.port, text) else 1

    import sounddevice as sd

    # What the game wants: hands-free mic on/off, and push-to-talk held or not.
    # Listen for it before the model loads, so the first messages aren't lost.
    state = {"mic": args.hands_free, "ptt": False}
    lock = threading.Lock()
    ptt_clip: list = []
    utterances: "queue.Queue" = queue.Queue()

    def control():
        ctl = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        ctl.bind(("127.0.0.1", CONTROL_PORT))
        while True:
            msg = ctl.recv(64).decode("utf-8", "replace").split()
            if len(msg) != 2 or msg[0] not in ("mic", "ptt"):
                continue
            on = msg[1] == "1"
            with lock:
                if msg[0] == "mic":
                    if state["mic"] != on:
                        print(f"mic {'on' if on else 'off'}", flush=True)
                    state["mic"] = on
                elif on and not state["ptt"]:
                    state["ptt"] = True
                    ptt_clip.clear()
                elif not on and state["ptt"]:
                    state["ptt"] = False      # V let go: send the clip now
                    if ptt_clip and len(ptt_clip) * BLOCK / RATE >= 0.3:
                        utterances.put((np.concatenate(ptt_clip), time.monotonic()))
                    ptt_clip.clear()

    threading.Thread(target=control, daemon=True).start()
    model = load_model(args.model)

    def worker():  # transcription off the audio thread: the mic never pauses
        last_sent, last_at = "", 0.0
        while True:
            audio, spoken_at = utterances.get()
            skipped = 0
            while True:                   # only the newest clip matters
                try:
                    audio, spoken_at = utterances.get_nowait()
                    skipped += 1
                except queue.Empty:
                    break
            if skipped:
                print(f"(skipped {skipped} older clip(s))", flush=True)
            text = transcribe(model, audio)
            now = time.monotonic()
            if text and not (text == last_sent and now - last_at < 3):
                print(f'heard: "{text}"  ({now - spoken_at:.2f} s after you stopped)', flush=True)
                send(sock, args.port, text)
                last_sent, last_at = text, now

    threading.Thread(target=worker, daemon=True).start()
    voiced, quiet_blocks = [], 0

    def on_audio(block, frames, t, status):
        nonlocal voiced, quiet_blocks
        mono = block[:, 0]
        with lock:
            if state["ptt"]:              # push-to-talk: keep everything, no gate
                ptt_clip.append(mono.copy())
                voiced, quiet_blocks = [], 0
                return
            if not state["mic"]:          # nobody listening: transcribe nothing
                voiced, quiet_blocks = [], 0
                return
        level = float(np.sqrt(np.mean(mono ** 2)))
        if level >= args.energy:
            voiced.append(mono.copy())
            quiet_blocks = 0
        elif voiced:
            voiced.append(mono.copy())
            quiet_blocks += 1
        over = len(voiced) * BLOCK / RATE >= args.max_s
        if voiced and (quiet_blocks * BLOCK / RATE >= args.silence or over):
            audio = np.concatenate(voiced)
            voiced, quiet_blocks = [], 0
            if len(audio) / RATE >= 0.3:  # shorter than any order
                utterances.put((audio, time.monotonic()))

    print(f"listening (hold V in the game, or MIC on: threshold {args.energy}, "
          f"{args.silence} s pause sends). Ctrl-C stops.", flush=True)
    with sd.InputStream(samplerate=RATE, channels=1, dtype="float32",
                        blocksize=BLOCK, callback=on_audio):
        try:
            while True:
                time.sleep(0.5)
        except KeyboardInterrupt:
            print("\nbye")
    return 0


if __name__ == "__main__":
    sys.exit(main())
