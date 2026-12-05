"""Have GI play a browser game: open it in a visible Edge window, send GI the
game's picture, and apply GI's keys, clicks and pointer moves to that page.

    python examples/play_browser.py https://poki.com/en/g/perfect-landing-plane-pilot \
        --seconds 120 --instruction "Fly the plane down and land it on the runway"

Input goes to the page only (through the browser's DevTools protocol), never to
your own mouse or keyboard, so the window can sit behind others. GI's mouse
moves drive a virtual pointer inside the game, drawn as a red dot so GI can see
where it is aiming. Games that lock the pointer (first-person look) are not
supported, as with GI's own gi-remote.

Ctrl-C ends the session.
"""

import argparse
import asyncio
import base64
import io
import json
import pathlib
import sys
import threading
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from PIL import Image  # noqa: E402
from playwright.async_api import async_playwright  # noqa: E402

from gi_harness.api import APIError, GIApi, setting  # noqa: E402
from gi_harness.session import Action, Session  # noqa: E402

# The selectors that find the game's frame on a page (Poki puts it in #game-element).
GAME_SELECTORS = ["#game-element", "iframe#game-element", "iframe[src*='games']", "canvas", "iframe"]
MOUSE_BUTTONS = {"MouseLeft": "left", "MouseRight": "right", "MouseMiddle": "middle"}

POINTER_JS = """
(() => {
  let dot = document.getElementById('__gi_pointer');
  if (!dot) {
    dot = document.createElement('div');
    dot.id = '__gi_pointer';
    dot.style.cssText = 'position:fixed;width:12px;height:12px;margin:-6px 0 0 -6px;border-radius:50%;' +
      'background:#ff2d2d;border:2px solid white;z-index:2147483647;pointer-events:none;';
    document.body.appendChild(dot);
  }
  return true;
})()
"""


# GI's key names, as action maps use them (gi-remote's), to the protocol's (KeyboardEvent.code).
def gi_key_to_code(name: str):
    special = {"Space": "Space", "Tab": "Tab", "Return": "Enter", "Up": "ArrowUp", "Down": "ArrowDown",
               "Left": "ArrowLeft", "Right": "ArrowRight", "LShiftKey": "ShiftLeft", "LControlKey": "ControlLeft",
               "LMenu": "AltLeft", "LButton": "MouseLeft", "RButton": "MouseRight", "MButton": "MouseMiddle",
               "WheelUp": "Wheel", "WheelDown": "Wheel"}
    if name in special:
        return special[name]
    if len(name) == 1 and name.isalpha():
        return f"Key{name.upper()}"
    if len(name) == 2 and name[0] == "D" and name[1].isdigit():
        return f"Digit{name[1]}"
    if name.startswith("F") and name[1:].isdigit():
        return name
    return name          # already a code name


# A panel under the game showing GI's held keys. Outside the captured area, so
# GI never sees it.
HUD_JS = """
([x, y, keys, held]) => {
  let hud = document.getElementById('__gi_hud');
  if (!hud) {
    hud = document.createElement('div');
    hud.id = '__gi_hud';
    hud.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;display:flex;gap:6px;' +
      'align-items:center;font:600 14px system-ui,sans-serif;color:#ddd;background:rgba(20,20,20,.85);' +
      'padding:6px 10px;border-radius:8px;';
    document.body.appendChild(hud);
  }
  hud.style.left = x + 'px';
  hud.style.top = y + 'px';
  const label = k => k.replace(/^Key/, '').replace(/^Arrow/, '').replace(/^Digit/, '').replace(/^Mouse/, 'Mouse ');
  hud.innerHTML = '<span style="margin-right:4px">GI pressing:</span>' + keys.map(k => {
    const on = held.includes(k);
    return `<span style="min-width:26px;text-align:center;padding:4px 8px;border-radius:5px;` +
      `background:${on ? '#2f9e44' : '#3a3a3a'};color:${on ? '#fff' : '#999'};` +
      `box-shadow:${on ? '0 0 8px #2f9e44' : 'none'}">${label(k)}</span>`;
  }).join('');
}
"""

ARROW_ORDER = ["KeyW", "KeyA", "KeyS", "KeyD", "ArrowUp", "ArrowLeft", "ArrowDown", "ArrowRight"]


def log(text):
    print(f"[play] {text}", flush=True)


class Player:
    def __init__(self, page, cdp, box, width, height, mouse_scale):
        self.page, self.cdp, self.box = page, cdp, box
        self.width, self.height, self.scale = width, height, mouse_scale
        self.x = box["x"] + box["width"] / 2
        self.y = box["y"] + box["height"] / 2
        self.actions = asyncio.Queue()
        self.counts = {"keys": 0, "clicks": 0, "moves": 0}
        self.bound = None        # protocol key names the action map binds, or None for all
        self.held = set()        # what GI holds in the game right now, for the panel
        self.log = None          # the session's verbose log, when --log is given
        self.show_pointer = False  # draw GI's virtual pointer as a red dot (--show-pointer)
        self.seen = []           # keys the panel shows: the bound ones, else every one GI has used

    async def find_box(self):
        for selector in GAME_SELECTORS:
            el = await self.page.query_selector(selector)
            if el:
                box = await el.bounding_box()
                if box and box["width"] > 200 and box["height"] > 150:
                    return box
        vp = self.page.viewport_size
        return {"x": 0, "y": 0, "width": vp["width"], "height": vp["height"]}

    async def start_screencast(self):
        """Frames pushed by the browser as it paints: unlike a screenshot per
        frame, this never makes the window re-render or resize (no flicker)."""
        self.latest = None
        self.latest_id = 0                     # counts screencast frames, so each is decoded once
        self.latest_at = None                  # when the browser captured it, ns since the epoch

        async def ack(session_id):
            try:
                await self.cdp.send("Page.screencastFrameAck", {"sessionId": session_id})
            except Exception:
                pass                           # the window closed: nothing to ack

        def on_frame(params):
            self.latest = params["data"]
            self.latest_id += 1
            stamp = params.get("metadata", {}).get("timestamp")
            self.latest_at = int(stamp * 1e9) if stamp else time.time_ns()
            asyncio.ensure_future(ack(params["sessionId"]))

        # JPEG, scaled by the browser so the game comes out ~1.25x the model's
        # size: a few KB to move and ~1 ms to decode (libjpeg-turbo, in Pillow),
        # where a full-size PNG took ~15 ms.
        vp = self.page.viewport_size
        scale = min(1.0, 1.25 * self.width / self.box["width"])
        await self.cdp.send("Page.startScreencast", {
            "format": "jpeg", "quality": 90, "everyNthFrame": 1,
            "maxWidth": round(vp["width"] * scale), "maxHeight": round(vp["height"] * scale)})
        self.cdp.on("Page.screencastFrame", on_frame)
        # The page keeps focus while you use other windows: no blur, so a game
        # that clears its held keys on blur keeps what GI holds.
        await self.cdp.send("Emulation.setFocusEmulationEnabled", {"enabled": True})
        for _ in range(100):
            if self.latest:
                return
            await asyncio.sleep(0.05)
        raise RuntimeError("the browser sent no screencast frame")

    async def new_frame(self):
        """(RGB8, captured_at) for a screencast frame not seen yet, else None.
        Decoding and scaling run on a worker thread: Pillow's C code drops the
        GIL, so GI's key presses on the event loop never wait behind a frame."""
        if self.latest_id == getattr(self, "_converted_id", None):
            return None
        self._converted_id, data, at = self.latest_id, self.latest, self.latest_at
        return await asyncio.to_thread(self._convert, data), at

    async def frame(self) -> bytes:
        return self._convert(self.latest)

    def _convert(self, data: str) -> bytes:
        """The game's picture: a screencast frame cropped to the game,
        letterboxed to the model's aspect, scaled down to its size, as RGB8."""
        page = Image.open(io.BytesIO(base64.b64decode(data))).convert("RGB")
        k = page.width / self.page.viewport_size["width"]       # device pixels per CSS pixel
        b = self.box
        img = page.crop((round(b["x"] * k), round(b["y"] * k),
                         round((b["x"] + b["width"]) * k), round((b["y"] + b["height"]) * k)))
        target = self.width / self.height
        w, h = img.size
        if abs(w / h - target) > 0.01:            # keep the layout: pad, never stretch
            cw, ch = (w, round(w / target)) if w / h > target else (round(h * target), h)
            canvas = Image.new("RGB", (cw, ch))
            canvas.paste(img, ((cw - w) // 2, (ch - h) // 2))
            img = canvas
        return img.resize((self.width, self.height), Image.BILINEAR).tobytes()

    def allowed(self, a: Action) -> bool:
        """With an action map, only its keys reach the game; pointer moves only
        when it binds a mouse button."""
        if self.bound is None:
            return True
        if a.kind == "move":
            return any(code.startswith("Mouse") for code in self.bound)
        if a.kind == "axis":
            return "Wheel" in self.bound
        return a.name in self.bound

    async def apply(self, a: Action):
        if not self.allowed(a):
            if a.kind == "button" and a.pressed:
                self.counts["refused"] = self.counts.get("refused", 0) + 1
            return
        self.track(a)
        await self._send(a)
        if self.log and a.kind == "button":      # logged once the page has it
            self.log("browser_key", name=a.name, pressed=a.pressed)

    async def _send(self, a: Action):
        if a.kind == "move":
            b = self.box
            self.x = min(max(self.x + a.dx * self.scale, b["x"] + 1), b["x"] + b["width"] - 2)
            self.y = min(max(self.y + a.dy * self.scale, b["y"] + 1), b["y"] + b["height"] - 2)
            await self.page.mouse.move(self.x, self.y)
            self.counts["moves"] += 1
        elif a.kind == "button" and a.name in MOUSE_BUTTONS:
            button = MOUSE_BUTTONS[a.name]
            await (self.page.mouse.down if a.pressed else self.page.mouse.up)(button=button)
            if a.pressed:
                self.counts["clicks"] += 1
                log(f"click {button} at ({self.x:.0f}, {self.y:.0f})")
        elif a.kind == "button":
            try:
                await (self.page.keyboard.down if a.pressed else self.page.keyboard.up)(a.name)
                if a.pressed:
                    self.counts["keys"] += 1
                    log(f"key {a.name}")
            except Exception:
                log(f"key {a.name} has no browser equivalent: skipped")
        elif a.kind == "axis" and a.name == "Wheel":
            await self.page.mouse.wheel(0, -100 * a.delta)

    async def input_loop(self):
        """Apply GI's actions as they come (moves already arrive as 5 ms sub-moves).
        Between them, held keys auto-repeat every 100 ms as a real keyboard's do,
        so a game that drops its held keys (many clear them on blur) gets them back."""
        while True:
            try:
                a = await asyncio.wait_for(self.actions.get(), timeout=0.1)
            except asyncio.TimeoutError:
                await self.repeat_held()
                continue
            if a is None:
                return
            try:
                await self.apply(a)
            except Exception as error:
                log(f"could not apply {a.kind} {a.name}: {error}")
            if time.monotonic() - getattr(self, "_repeated", 0) >= 0.1:
                await self.repeat_held()

    async def repeat_held(self):
        self._repeated = time.monotonic()
        for name in list(self.held):
            if name in MOUSE_BUTTONS:
                continue
            try:
                await self.page.keyboard.down(name)    # already down: Playwright sends a repeat keydown
            except Exception:
                pass

    def track(self, a: Action):
        """Keep the held set for the panel, from what reached the game."""
        if a.kind != "button":
            return
        (self.held.add if a.pressed else self.held.discard)(a.name)
        if a.name not in self.seen:
            self.seen.append(a.name)

    async def draw_hud(self):
        keys = sorted(self.seen, key=lambda k: (ARROW_ORDER.index(k) if k in ARROW_ORDER else 99, k))
        state = (tuple(keys), tuple(sorted(self.held)))
        if state == getattr(self, "_hud_drawn", None):
            return
        self._hud_drawn = state
        b = self.box
        await self.page.evaluate(HUD_JS, [b["x"], b["y"] + b["height"] + 8, keys, sorted(self.held)])

    async def draw_pointer(self):
        """Move the red dot to the virtual pointer, only when it has moved.
        Off unless --show-pointer: GI sees it in the frames, and can take it for
        part of the game (a red dot beside a red car)."""
        if not self.show_pointer:
            return
        where = (round(self.x), round(self.y))
        if where == getattr(self, "_drawn", None):
            return
        self._drawn = where
        await self.page.evaluate(POINTER_JS)
        await self.page.evaluate(f"(() => {{ const d = document.getElementById('__gi_pointer');"
                                 f" d.style.left = '{where[0]}px'; d.style.top = '{where[1]}px'; }})()")


async def run(args):
    api = GIApi()
    model = args.model or setting("GI_MODEL_ID") or "london"
    region = args.region or setting("GI_REGION")

    async with async_playwright() as pw:
        browser = await pw.chromium.launch(channel="msedge", headless=False,
                                           args=["--autoplay-policy=no-user-gesture-required"])
        page = await browser.new_page(viewport={"width": args.width, "height": args.height})
        log(f"opening {args.url}")
        await page.goto(args.url, wait_until="domcontentloaded")
        # A fresh browser profile gets the site's cookie dialog over the game: take
        # the privacy-preserving choice so GI sees the game, not the dialog.
        for label in ["Reject all optional Cookies", "Reject all", "Reject"]:
            try:
                await page.get_by_role("button", name=label).first.click(timeout=4000)
                log(f"dismissed the cookie dialog ({label!r})")
                break
            except Exception:
                continue
        log(f"waiting {args.wait:.0f} s for the game to load (click through any menu in the window if you like)")
        await asyncio.sleep(args.wait)
        cdp = await page.context.new_cdp_session(page)

        player = Player(page, cdp, {"x": 0, "y": 0, "width": 1, "height": 1}, 0, 0, args.mouse_scale)
        player.show_pointer = args.show_pointer
        player.box = await player.find_box()
        log(f"game area: {player.box['width']:.0f}x{player.box['height']:.0f} at "
            f"({player.box['x']:.0f}, {player.box['y']:.0f})")
        # Focus the game, so keys reach it.
        await page.mouse.click(player.box["x"] + player.box["width"] / 2, player.box["y"] + player.box["height"] / 2)

        params = None
        if args.actions:
            action_map = json.loads(pathlib.Path(args.actions).read_text(encoding="utf-8-sig"))
            params = {"game": action_map}
            player.bound = {gi_key_to_code(k) for entry in action_map for k in entry["keys"]}
            player.seen = [k for k in player.bound if k != "Wheel"]
            log(f"action map: {[(e['action'], e['keys']) for e in action_map]}; only "
                f"{sorted(player.bound)} reach the game")
        try:
            created = api.create_session(model, region, params)
        except APIError as error:
            raise SystemExit(f"No session created: {error}")
        sid, grant = created["id"], created["policy_connection"]
        log(f"session {sid}: model {model}, region {created.get('region')}")
        loop = asyncio.get_running_loop()
        try:
            session = Session.connect(grant["addr"], grant["token"], grant["cert_pem"])
            v = session.video
            player.width, player.height = v.width, v.height
            player.x = player.box["x"] + player.box["width"] / 2
            player.y = player.box["y"] + player.box["height"] / 2
            session.on_action = lambda a: loop.call_soon_threadsafe(player.actions.put_nowait, a)
            if args.log:
                session.verbose_log = args.log
            await player.draw_pointer()
            await player.draw_hud()
            await player.start_screencast()
            session.push_frame(await player.frame())
            session.start()
            player.log = session._log
            if args.log:
                log(f"verbose log: {args.log}")
                if args.instruction:
                    session._log("instruction", text=args.instruction)
            log(f"GI is playing: {v.width}x{v.height} @ {v.sample_rate} Hz, codec {session.stats.codec}")
            if args.instruction:
                threading.Thread(target=api.steer, args=(sid, args.instruction), daemon=True).start()
                log(f"instruction: {args.instruction!r}")
            inputs = asyncio.create_task(player.input_loop())

            deadline = time.monotonic() + args.seconds
            last_report, period = time.monotonic(), 1 / v.sample_rate
            last_game_log = 0.0
            while session.alive and time.monotonic() < deadline:
                started = time.monotonic()
                try:
                    await player.draw_pointer()
                    await player.draw_hud()
                    fresh = await player.new_frame()
                    if fresh:
                        session.push_frame(*fresh)
                    if player.log and time.monotonic() - last_game_log >= 0.5:
                        last_game_log = time.monotonic()
                        game = await page.evaluate("window.gameState ? JSON.stringify(window.gameState) : null")
                        if game:
                            player.log("game", **json.loads(game))
                except Exception as error:
                    if "closed" in str(error).lower():
                        log("the browser window was closed: ending the session")
                        break
                    raise
                if time.monotonic() - last_report >= 5:
                    try:   # a game that publishes window.gameState (as examples/car_game does)
                        game = await page.evaluate("window.gameState ? JSON.stringify(window.gameState) : null")
                        if game:
                            log(f"game: {game}")
                    except Exception:
                        pass
                    s = session.stats
                    log(f"frames {s.frames_sent} (abandoned {s.frames_abandoned}), steps {s.steps}, "
                        f"slack {s.last_video_slack_ms} ms, lead {s.lead_ms:.0f} ms, stale {session._scheduler.stats['states_stale']}/"
                        f"{session._scheduler.stats['states']}, "
                        f"keys {player.counts['keys']}, clicks {player.counts['clicks']}, "
                        f"pointer moves {player.counts['moves']}, refused {player.counts.get('refused', 0)}")
                    log(f"net: {session.net_stats()}")
                    last_report = time.monotonic()
                await asyncio.sleep(max(0.0, period / 4 - (time.monotonic() - started)))
            session.close("closed")
            log(f"session over: {session.join(10)}")
            await player.actions.put(None)
            await asyncio.wait_for(inputs, 5)
            session.shutdown()
        finally:
            try:
                api.end_session(sid)
                log(f"session {sid} ended")
            except Exception as error:
                log(f"could not end session {sid}: {error}")
        if args.keep_open:
            log("the browser stays open; Ctrl-C to close it")
            await asyncio.Future()
        await browser.close()


def main():
    parser = argparse.ArgumentParser(description="Have GI play a browser game in a visible window.")
    parser.add_argument("url")
    parser.add_argument("--seconds", type=float, default=90)
    parser.add_argument("--instruction")
    parser.add_argument("--wait", type=float, default=12, help="seconds to let the page and game load first")
    parser.add_argument("--width", type=int, default=1280)
    parser.add_argument("--height", type=int, default=800)
    parser.add_argument("--mouse-scale", type=float, default=1.0, help="page pixels per GI mouse count")
    parser.add_argument("--model")
    parser.add_argument("--region")
    parser.add_argument("--keep-open", action="store_true")
    parser.add_argument("--show-pointer", action="store_true",
                        help="draw GI's virtual pointer as a red dot (GI sees it too)")
    parser.add_argument("--log",help="write a verbose JSON-lines log here: every step, state, key and frame")
    parser.add_argument("--actions", help="the game's action map, JSON: [{\"action\": ..., \"keys\": [\"W\", ...]}]; "
                        "sent to GI, and only these keys reach the game")
    parser.add_argument("--qp", type=int, help="H.264 quantiser (default 26, as GI's SDK); higher = smaller frames "
                        "for a slow upload")
    args = parser.parse_args()
    if args.qp:
        import os
        os.environ["GI_H264_QP"] = str(args.qp)
    try:
        asyncio.run(run(args))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
