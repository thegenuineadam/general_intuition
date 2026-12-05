# General Intuition API

Base URL: https://api.generalintuition.com
Auth: `Authorization: Bearer $GI_API_KEY` (keys start with `gi_sk_`). Never hardcode the key; read it from the environment.
Errors are JSON: `{"detail": ...}`.

## The loop
1. `GET /v1/models` and pick a model with `available: true` and `transport: "quic"`. Its `streams` say what it reads (video size and rate) and `params` what a session can set.
2. `POST /v1/sessions` with `{"model_id": "...", "region": "..."}`. Keep the returned `id` and its `policy_connection`: `addr` (ip:port), `token`, `cert_pem`.
3. Connect to `addr` over QUIC with the General Intuition policy SDK (Rust): build a `policy_sdk::Target` from the grant and call `Session::connect`. Bind a video source to each stream in `session.streams()` and an `ActionsSink` for the actions: key and mouse button presses and releases, mouse moves, and the wheel. The SDK paces, encodes and schedules; `session.closed()` resolves when the session is over.
4. `DELETE /v1/sessions/{id}` to end it early. It also ends on its own once the client disconnects.

## Rules that are easy to get wrong
- A token admits exactly one connection and expires quickly. There is no redial: create a new session for each connection.
- Create the session in the region closest to the client (`GET /v1/models` lists each model's regions). States that arrive past their instant are dropped as stale.
- The first video stream is the one the server paces on, so it must be fed.
- Steer the policy with `PATCH /v1/sessions/{id}/params` and `{"instructions": "open the door"}` (`null` clears it). It works once the client has connected (409 before). Short imperative sentences about the next few seconds work best; avoid negation.
- `POST /v1/sessions/{id}/reset` drops the policy's context and keeps the instruction.
- 402 means the organization is out of credits.

Full docs: https://console.generalintuition.com/docs (sign-in required, so you cannot fetch them). Prefer the gi-console MCP server's `search_api_docs` tool when it is connected.
