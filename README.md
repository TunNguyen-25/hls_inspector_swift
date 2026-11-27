# HLSInspector

An in-app HTTP proxy on `127.0.0.1` for debugging AVPlayer HLS streams. The player loads playlists and segments through the proxy, which forwards them unchanged to the CDN and records every request and response. You can inspect the traffic in a web dashboard, through a debug API, or in Console.

Requires iOS 15+. Intended for **Debug** builds only.

## Installation

In Xcode, choose **File › Add Package Dependencies…** and enter this repository's URL.

Or add it to `Package.swift`:

```swift
dependencies: [
    .package(url: "<repo-url>", branch: "main"),
],
targets: [
    .target(name: "App", dependencies: ["HLSInspector"]),
]
```

## Usage

```swift
#if DEBUG
import HLSInspector
#endif

// AppDelegate.didFinishLaunching: starts the proxy and logs the dashboard URL
#if DEBUG
HLSInspector.start()
#endif

// Before creating the AVURLAsset
#if DEBUG
url = HLSInspector.shared.wrap(url)   // returns the original URL if the proxy isn't running or the URL isn't http(s)
#endif
let asset = AVURLAsset(url: url)
```

### Console logging

Pass a log level to `start` to control console output. The dashboard and debug API still record every request.

```swift
HLSInspector.start(logLevel: .none)   // .none | .error | .info | .debug (default)
```

| Level | Logs |
|---|---|
| `.none` | Nothing |
| `.error` | Failed requests (network error or HTTP ≥ 400) and proxy errors |
| `.info` | All of the above, plus every request and the dashboard URLs |
| `.debug` | All of the above, plus raw playlist bodies |

### Dashboard

```swift
HLSInspector.start(dashboard: .localhost)   // .off | .localhost | .lan (default)
```

| Mode | Dashboard & debug API |
|---|---|
| `.off` | Disabled, and nothing is kept in memory. Only the proxy and console logging run |
| `.localhost` | Available on `127.0.0.1` only. No Local Network permission prompt |
| `.lan` | Also available to other machines on the same Wi-Fi (port 8766, token required) |

Options can be combined: `HLSInspector.start(logLevel: .error, dashboard: .off)`.

Don't call `wrap` while AirPlaying, because the receiver can't reach the iPhone's `127.0.0.1`.

## Viewing the traffic

- **Dashboard**: `http://localhost:8765/__inspector/ui`. On the simulator, open it directly on your Mac. On a device, run `iproxy 8765 8765` first.
- **Over Wi-Fi**: `http://<iphone-ip>:8766/__inspector/ui?t=<token>`. The full link is printed in the log. Your app's `Info.plist` must include `NSLocalNetworkUsageDescription`.
- **Debug API** (JSON/text):
  ```sh
  curl -s localhost:8765/__inspector                  # list sessions
  curl -s localhost:8765/__inspector/sessions/<id>    # requests in one session
  curl -s localhost:8765/__inspector/records/<id>     # details of one request
  ```
- **Console**: subsystem `HLSInspector`, category `proxy`.
- **What the numbers mean** (Vietnamese): [docs/STATS_INFO.md](docs/STATS_INFO.md) traces every dashboard value back to the code that produces it.

If port 8765 is busy, the proxy uses a random port. Look for the `listening on 127.0.0.1:<port>` line in the log.

## Limitations

- In-memory only: up to 30 sessions, 3,000 requests per session.
- No DRM decryption: `skd://` keys still go through your app's `resourceLoader`.
- Doesn't work with AirPlay or Chromecast.

## Playground

`HLSInspectorPlayground/` is a sample iOS app with an AVPlayer and a field for entering an HLS URL. It plays Apple's bipbop sample stream by default.

```sh
open HLSInspectorPlayground/HLSInspectorPlayground.xcodeproj
```

Run it on a simulator, then open `http://localhost:8765/__inspector/ui` on your Mac.
