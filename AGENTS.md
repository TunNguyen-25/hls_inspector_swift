# HLSInspector — agent notes

Debug-only loopback proxy for AVPlayer HLS: player traffic goes through `127.0.0.1:8765`, every request/response is recorded. Usage: [README.md](README.md).

The user views it in a browser: `localhost:8765/__inspector/ui` (simulator, or a device via `iproxy`), or from any machine on the same Wi-Fi via the LAN link `http://<device-ip>:8766/__inspector/ui?t=<token>` (`curl -s localhost:8765/__inspector/info` prints it).

## Debugging playback for the user

The app must be a Debug build and must already have played something. Read in this order:

1. `curl -s localhost:8765/__inspector`: sessions (one per `wrap`), `active`, `failed`.
2. `curl -s localhost:8765/__inspector/sessions/<id>`: that session's requests, newest first. Filter with `jq` on `error` / `status >= 400` / `ms`.
3. `curl -s localhost:8765/__inspector/records/<id>`: one request's full block (headers, timing, speed, conn, playlist body).

- Connection refused: the app isn't running, or port 8765 was taken. Find the port in the log:
  `xcrun simctl spawn booted log show --last 10m --info --predicate 'subsystem == "HLSInspector"' | grep listening`
- Real device: ask the user to run `iproxy 8765 8765` first, or for the LAN link from the log (`grep "LAN dashboard"`), then call the same routes on `:8766` with `?t=<token>`. Don't paste the token into external services or commits.
- Live console: `xcrun simctl spawn booted log stream --info --debug --predicate 'subsystem == "HLSInspector"'` (entries are cut at about 1 KB; prefer the API).
- `active` is a guess: no request for max(10s, 3 × target duration) means "stopped".

## Changing the module

- Debug only: every app-side call stays inside `#if DEBUG`.
- The proxy forwards unchanged. Only playlist URIs and `Location` are rewritten, so the player stays on the proxy and keeps the session id (`/<session>/<scheme>/<host>/…`).
- `HLSStore` is main-thread state. The proxy queue writes through `upsert`/`begin`; the API reads on main.
- The log block format (`HLSLogger.format`) is shared by the console, dashboard and API. Tests assert on it.
- The LAN listener (port 8766, every interface, `HLSLAN`) serves only `/__inspector…` behind the token (query `t` or cookie `hlsi_token`). Never let it proxy, never drop or weaken the token check, never add LAN routes that skip `HLSLAN.authorize`. The loopback listener needs no token.
- No native UI in the app. The dashboard is static files in `Sources/HLSInspector/Dashboard/` (SPM resources via `Bundle.module`, served at `/__inspector/ui[/<file>]`, names whitelisted in `HLSInspectorAPI.swift`). It only reads the API routes; add data to the API first, then show it there.
- Verify: `swift build && swift test`.
