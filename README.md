# HLSInspector

Proxy HTTP chạy trên `127.0.0.1` ngay trong app, dùng để debug luồng HLS của AVPlayer. Player tải playlist và segment qua proxy, proxy chuyển tiếp nguyên vẹn sang CDN và ghi lại từng request/response. Bạn xem lại bằng dashboard web, debug API hoặc Console.

Hỗ trợ iOS 15+. Chỉ nên dùng ở bản **Debug**.

## Cài đặt

Xcode: **File › Add Package Dependencies…**, nhập URL của repo này.

Hoặc trong `Package.swift`:

```swift
dependencies: [
    .package(url: "<url-repo>", branch: "main"),
],
targets: [
    .target(name: "App", dependencies: ["HLSInspector"]),
]
```

## Sử dụng

```swift
#if DEBUG
import HLSInspector
#endif

// AppDelegate.didFinishLaunching: bật proxy, log in ra URL dashboard
#if DEBUG
HLSInspector.start()
#endif

// Trước khi tạo AVURLAsset
#if DEBUG
url = HLSInspector.shared.wrap(url)   // trả về url gốc nếu proxy không chạy hoặc url không phải http(s)
#endif
let asset = AVURLAsset(url: url)
```

Không `wrap` khi đang AirPlay, vì máy nhận không truy cập được `127.0.0.1` của iPhone.

## Xem log

- **Dashboard**: `http://localhost:8765/__inspector/ui`. Simulator thì mở thẳng trên Mac. Máy thật thì chạy `iproxy 8765 8765` trước.
- **Qua Wi-Fi**: `http://<ip-iphone>:8766/__inspector/ui?t=<token>`. Link đầy đủ có trong log. Cần thêm key `NSLocalNetworkUsageDescription` vào `Info.plist` của app.
- **Debug API** (JSON/text):
  ```sh
  curl -s localhost:8765/__inspector                  # danh sách session
  curl -s localhost:8765/__inspector/sessions/<id>    # request của một session
  curl -s localhost:8765/__inspector/records/<id>     # chi tiết một request
  ```
- **Console**: subsystem `HLSInspector`, category `proxy`.

Nếu port 8765 bận, proxy sẽ lấy port ngẫu nhiên. Xem port trong dòng log `listening on 127.0.0.1:<port>`.

## Giới hạn

- Chỉ lưu trong bộ nhớ: tối đa 30 session, mỗi session 3000 request.
- Không giải mã DRM: khoá `skd://` vẫn đi qua `resourceLoader` của app.
- Không dùng được với AirPlay hay Chromecast.

## Phát triển

```sh
swift build
swift test
```
