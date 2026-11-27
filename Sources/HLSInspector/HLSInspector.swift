import Foundation
import Network

/// Debug-only loopback HTTP proxy for AVPlayer HLS traffic. It forwards every
/// request to the CDN unchanged and logs each exchange via `HLSLogger`
/// (subsystem "HLSInspector"). It does nothing else.
///
/// A second listener on every interface (`lanPort`) serves only the dashboard and debug API,
/// behind a token (`HLSLAN`), so another machine on the same Wi-Fi can watch. It never proxies.
///
/// Where the dashboard and debug API (`/__inspector…`) are served.
public enum HLSDashboard {
    /// No dashboard, no debug API, nothing recorded in memory. Proxy and console log only.
    case off
    /// On `127.0.0.1` only: the simulator's Mac, or a device through `iproxy`.
    case localhost
    /// Also on every interface (port 8766, token required) for other machines on the same Wi-Fi.
    /// Needs `NSLocalNetworkUsageDescription`; iOS asks for Local Network permission.
    case lan
}

/// Usage: `AVURLAsset(url: HLSInspector.shared.wrap(url))`. Returns `url` unchanged
/// if the proxy can't start or the URL isn't http(s).
public final class HLSInspector {
    public static let shared = HLSInspector()

    private let queue = DispatchQueue(label: "HLSInspector")
    private let logger = HLSLogger()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil // ephemeral still has a 512 KB memory cache; the proxy must always hit the CDN
        return URLSession(configuration: configuration)
    }()
    private let lock = NSLock()
    // ponytail: grows with every segment of a live stream; wiped at a cap instead of evicting per session.
    private var segmentDurations: [String: TimeInterval] = [:] // under `lock`
    private var listener: NWListener?
    private var lanListener: NWListener?
    private var mapper: HLSURLMapper?
    private var nextID = 0 // touched only on `queue`
    private var nextSession = 0 // under `lock`
    // ponytail: unsynchronized; meant to be set once at launch via `start`.
    private var dashboard: HLSDashboard = .lan

    private init() {}

    /// Starts the proxy early so the dashboard and debug API are up before anything plays.
    /// Call once at launch, debug only. Prints the dashboard URL to the log.
    /// `logLevel` only affects the console; the dashboard and debug API always record everything.
    public static func start(logLevel: HLSLogLevel = .debug, dashboard: HLSDashboard = .lan) {
        shared.logger.level = logLevel
        shared.dashboard = dashboard
        HLSStore.shared.isRecording = dashboard != .off
        DispatchQueue.global().async { _ = shared.startIfNeeded() }
    }

    public func wrap(_ url: URL) -> URL {
        guard var mapper = startIfNeeded() else { return url }
        lock.lock()
        nextSession += 1
        mapper.session = nextSession
        lock.unlock()
        guard let wrapped = mapper.wrap(url) else { return url }
        HLSStore.shared.begin(session: mapper.session, url: url)
        logger.info("wrap #\(mapper.session) \(url.absoluteString)\n  -> \(wrapped.absoluteString)")
        return wrapped
    }

    // MARK: - Listener

    /// Fixed so agents/curl can find the debug API (`/__inspector`) without reading the log.
    /// Falls back to any free port if taken (e.g. a second simulator); the log says which.
    static let preferredPort: NWEndpoint.Port = 8765
    static let lanPort: NWEndpoint.Port = 8766

    func startIfNeeded() -> HLSURLMapper? {
        lock.lock()
        defer { lock.unlock() }
        if let mapper { return mapper }
        guard let listener = listen(on: Self.preferredPort, lan: false) ?? listen(on: .any, lan: false),
              let port = listener.port?.rawValue else { return nil }
        self.listener = listener
        mapper = HLSURLMapper(port: port)
        guard dashboard != .off else {
            logger.info("listening on 127.0.0.1:\(port) · dashboard off")
            return mapper
        }
        logger.info("listening on 127.0.0.1:\(port) · dashboard http://127.0.0.1:\(port)\(HLSStore.dashboardPath) · debug API http://127.0.0.1:\(port)\(HLSStore.apiPrefix)")

        // Optional: the proxy works without it. Fixed port only, so the LAN URL stays the same.
        if dashboard == .lan, let lan = listen(on: Self.lanPort, lan: true), let lanPort = lan.port?.rawValue {
            lanListener = lan
            HLSLAN.port = lanPort
            let urls = HLSLAN.dashboardURLs()
            logger.info("LAN dashboard (same Wi-Fi): " + (urls.isEmpty ? "no Wi-Fi/Ethernet address yet" : urls.joined(separator: " · ")))
        }
        return mapper
    }

    /// `lan: false` binds loopback only (proxy + API). `lan: true` binds every interface (API only, token).
    private func listen(on port: NWEndpoint.Port, lan: Bool) -> NWListener? {
        let parameters = NWParameters.tcp
        if lan {
            guard let listener = try? NWListener(using: parameters, on: port) else { return nil }
            return run(listener, port: port, lan: true)
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        return run(listener, port: port, lan: false)
    }

    private func run(_ listener: NWListener, port: NWEndpoint.Port, lan: Bool) -> NWListener? {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                ready.signal()
            case .failed(let error):
                self?.logger.error("listener on \(port) failed: \(error.localizedDescription)")
                ready.signal()
                // Not on `queue`: startIfNeeded may hold `lock` while it waits for the fallback listener,
                // whose state updates arrive on this same queue. `stop` runs once that lock is released.
                if let listener { DispatchQueue.global().async { self?.stop(listener) } }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection, lan: lan) }
        listener.start(queue: queue)

        // ponytail: blocks the caller up to 1s on first use only; make wrap async if that ever matters.
        guard ready.wait(timeout: .now() + 1) == .success, listener.state == .ready else {
            listener.cancel()
            return nil
        }
        return listener
    }

    /// Only if `listener` is still the live one; a failed first attempt must not tear down the fallback.
    private func stop(_ listener: NWListener) {
        lock.lock()
        defer { lock.unlock() }
        if lanListener === listener {
            lanListener = nil
            HLSLAN.port = nil
        }
        guard self.listener === listener else { return listener.cancel() }
        listener.cancel()
        self.listener = nil
        mapper = nil
    }

    // MARK: - Connection

    // ponytail: one request per connection (Connection: close); AVPlayer just reconnects.
    // Add keep-alive if connection setup shows up in timings.
    private func accept(_ connection: NWConnection, lan: Bool) {
        connection.start(queue: queue)
        receiveHead(connection, buffer: Data(), lan: lan)
    }

    private static let headTerminator = Data("\r\n\r\n".utf8)
    private static let maxHeadSize = 64 * 1024

    private func receiveHead(_ connection: NWConnection, buffer: Data, lan: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeadSize) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }

            if buffer.range(of: Self.headTerminator) != nil {
                guard let head = HTTPRequestHead(buffer) else { return self.reply(connection, status: 400) }
                if lan {
                    self.serveLAN(head, on: connection)
                } else if head.target.hasPrefix(HLSStore.apiPrefix) {
                    self.dashboard == .off ? self.reply(connection, status: 404) : self.serveAPI(head.method, head.target, on: connection)
                } else {
                    self.forward(head, on: connection)
                }
            } else if isComplete || error != nil || buffer.count > Self.maxHeadSize {
                connection.cancel()
            } else {
                self.receiveHead(connection, buffer: buffer, lan: lan)
            }
        }
    }

    // Hop-by-hop or handled by URLSession (it negotiates and decodes gzip itself).
    private static let droppedRequestHeaders: Set<String> = ["host", "connection", "keep-alive", "proxy-connection", "accept-encoding"]
    private static let droppedResponseHeaders: Set<String> = ["connection", "keep-alive", "transfer-encoding", "content-encoding", "content-length"]

    private func forward(_ head: HTTPRequestHead, on connection: NWConnection) {
        lock.lock()
        let port = self.mapper?.port
        lock.unlock()
        guard let port, let (sessionID, upstream) = HLSURLMapper.unwrap(target: head.target) else {
            logger.error("bad target \(head.target)")
            return reply(connection, status: 400)
        }

        let forwarded = head.headers.filter { !Self.droppedRequestHeaders.contains($0.0.lowercased()) }
        let range = forwarded.first { $0.0.lowercased() == "range" }?.1
        var request = URLRequest(url: upstream)
        request.httpMethod = head.method
        for (name, value) in forwarded { request.addValue(value, forHTTPHeaderField: name) }

        let mapper = HLSURLMapper(port: port, session: sessionID)
        nextID += 1
        var record = HLSExchangeRecord(id: nextID, method: head.method, url: upstream, requestHeaders: forwarded)
        record.session = sessionID
        let exchange = HLSExchange(record, logger: logger)
        logger.requestStarted(record)
        HLSStore.shared.upsert(record)

        let start = Date()
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return connection.cancel() }
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            // A response can come with an error (connection lost mid-body; data is then nil): still a failure.
            guard let http = response as? HTTPURLResponse, error == nil else {
                exchange.finish {
                    $0.response = response as? HTTPURLResponse
                    $0.error = error?.localizedDescription ?? "no response"
                    $0.elapsedMs = elapsedMs
                }
                return self.reply(connection, status: 502)
            }

            var headers: [(String, String)] = http.allHeaderFields.compactMap { key, value in
                guard let name = key as? String, !Self.droppedResponseHeaders.contains(name.lowercased()) else { return nil }
                return (name, "\(value)")
            }
            var body = data ?? Data()

            // 3xx goes back to the player (HLSExchange doesn't follow it) with Location pointed at the proxy.
            var redirect: URL?
            if let location = http.value(forHTTPHeaderField: "Location"),
               let target = URL(string: location, relativeTo: upstream)?.absoluteURL,
               let wrapped = mapper.wrap(target) {
                headers.removeAll { $0.0.lowercased() == "location" }
                headers.append(("Location", wrapped.absoluteString))
                redirect = target
            }

            var playlist: String?
            if body.starts(with: Data("#EXTM3U".utf8)), let text = String(data: body, encoding: .utf8) {
                playlist = text
                body = Data(mapper.rewritePlaylist(text, base: upstream).utf8)
            }
            let duration = self.segmentDuration(url: upstream, range: range, playlist: playlist)

            exchange.finish {
                $0.response = http
                $0.bodyBytes = data?.count ?? 0
                $0.elapsedMs = elapsedMs
                $0.redirect = redirect
                $0.playlist = playlist
                $0.segmentDuration = duration
            }

            // HEAD keeps the origin's length; otherwise the (possibly decoded/rewritten) body's.
            let length = head.method == "HEAD" ? http.value(forHTTPHeaderField: "Content-Length") ?? "0" : "\(body.count)"
            headers.append(("Content-Length", length))
            self.reply(connection, status: http.statusCode, headers: headers, body: head.method == "HEAD" ? Data() : body)
        }
        task.delegate = exchange // metrics + redirect passthrough
        task.resume()
    }

    /// Remembers the `#EXTINF` of every segment in `playlist`, then looks up the one for `url` + `range`.
    /// Playlists arrive before their segments, so a segment finds its duration here.
    private func segmentDuration(url: URL, range: String?, playlist: String?) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        if let playlist {
            if segmentDurations.count > 20_000 { segmentDurations.removeAll() }
            segmentDurations.merge(HLSLogger.segmentDurations(in: playlist, base: url)) { $1 }
            return nil
        }
        return segmentDurations[HLSLogger.segmentKey(url, range: range)] ?? segmentDurations[url.absoluteString]
    }

    /// LAN side: API/dashboard only, never the proxy (it would be an open proxy on the Wi-Fi).
    private func serveLAN(_ head: HTTPRequestHead, on connection: NWConnection) {
        let target = head.target
        guard target.hasPrefix(HLSStore.apiPrefix) else { return reply(connection, status: 404) }
        switch HLSLAN.authorize(target: target, headers: head.headers) {
        case .denied:
            let body = Data("HLSInspector: thiếu hoặc sai token. Mở đúng link LAN in trong log / dashboard localhost.\n".utf8)
            reply(connection, status: 401, headers: [("Content-Type", "text/plain; charset=utf-8"), ("Content-Length", "\(body.count)")], body: body)
        case .granted(let setCookie):
            serveAPI(head.method, target, on: connection, extraHeaders: setCookie.map { [("Set-Cookie", $0)] } ?? [])
        }
    }

    private func serveAPI(_ method: String, _ target: String, on connection: NWConnection, extraHeaders: [(String, String)] = []) {
        DispatchQueue.main.async { // HLSStore state lives on main
            let store = HLSStore.shared
            let (status, type, body) = method == "DELETE"
                ? store.delete(target)
                : HLSStore.api(target, sessions: store.sessions, now: Date())
            self.reply(connection, status: status,
                       headers: [("Content-Type", type), ("Content-Length", "\(body.count)"), ("Cache-Control", "no-store")] + extraHeaders,
                       body: body)
        }
    }

    private func reply(_ connection: NWConnection, status: Int, headers: [(String, String)] = [("Content-Length", "0")], body: Data = Data()) {
        var head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}

struct HTTPRequestHead {
    let method: String
    let target: String
    let headers: [(String, String)]

    /// Parses the request line and headers; `data` must contain the full head ("\r\n\r\n").
    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let text = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        method = String(requestLine[0])
        target = String(requestLine[1])
        headers = lines.compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                    String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }
    }
}
