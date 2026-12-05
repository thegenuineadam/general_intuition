"""The General Intuition REST API: models, sessions, steering. Standard library only.

The key comes from GI_API_KEY in the environment, or the nearest .env file
(this folder or one above it, inside your home folder), as GI's own tools find it.
"""

import json
import os
import pathlib
import time
import urllib.error
import urllib.request

API = os.environ.get("GI_API_BASE", "https://api.generalintuition.com").rstrip("/")


def dotenv() -> dict:
    here, home = pathlib.Path.cwd().resolve(), pathlib.Path.home().resolve()
    for folder in [here] + [p for p in here.parents if p == home or home in p.parents]:
        env = folder / ".env"
        if env.is_file():
            settings = {}
            for line in env.read_text(encoding="utf-8-sig", errors="replace").splitlines():
                line = line.strip()
                if line.startswith("export "):
                    line = line[7:].strip()
                if "=" in line and not line.startswith("#"):
                    name, value = line.split("=", 1)
                    value = value.strip().strip("'\"")
                    if value:
                        settings[name.strip()] = value
            settings["_file"] = str(env)
            return settings
    return {}


def setting(name: str):
    return os.environ.get(name, "").strip() or dotenv().get(name)


class APIError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body}")
        self.status, self.body = status, body


class GIApi:
    def __init__(self, key: str = None, base: str = API):
        self.key = key or setting("GI_API_KEY")
        if not self.key:
            raise SystemExit("No GI API key: set GI_API_KEY, or put GI_API_KEY=<key> in a .env file.")
        self.base = base

    def call(self, method: str, path: str, body=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.base + path, method=method, data=data)
        request.add_header("Authorization", f"Bearer {self.key}")
        request.add_header("User-Agent", "gi-python-harness/1.0")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                text = response.read().decode()
                return json.loads(text) if text.strip() else None
        except urllib.error.HTTPError as error:
            raise APIError(error.code, error.read().decode(errors="replace")[:500]) from None

    def models(self):
        return self.call("GET", "/v1/models")

    def create_session(self, model_id: str, region: str = None, params: dict = None):
        body = {"model_id": model_id}
        if region:
            body["region"] = region
        if params:
            body["params"] = params
        return self.call("POST", "/v1/sessions", body)

    def end_session(self, session_id: str):
        try:
            self.call("DELETE", f"/v1/sessions/{session_id}")
        except APIError as error:
            if error.status not in (404, 409):   # already over
                raise

    def steer(self, session_id: str, text, retries: int = 20):
        """Set the instruction (None clears it). 409 until the client has
        connected: retried."""
        for _ in range(retries):
            try:
                return self.call("PATCH", f"/v1/sessions/{session_id}/params", {"instructions": text})
            except APIError as error:
                if error.status != 409:
                    raise
                time.sleep(0.25)
        raise APIError(409, "the session would not take the instruction")

    def reset(self, session_id: str):
        return self.call("POST", f"/v1/sessions/{session_id}/reset")
