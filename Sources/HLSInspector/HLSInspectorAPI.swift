import Foundation

/// Debug API + dashboard on the proxy port, for the browser, curl and coding agents (see README):
///   GET    /__inspector/ui[/<file>]           dashboard (Dashboard/*.html|css|js + i18n.js, polls the routes below)
///   GET    /__inspector                       sessions (JSON)
///   GET    /__inspector/info                  LAN dashboard links, token included (JSON)
///   GET    /__inspector/sessions/<id>         one session + its requests, newest first (JSON)
///   GET    /__inspector/sessions/<id>/log     every request of the session (text)
///   GET    /__inspector/records/<id>          one request's full log, same block as the console (text)
///   GET    /__inspector/records/<id>/curl     cURL command (text)
///   GET    /__inspector/records/<id>/playlist original playlist body (text)
///   DELETE /__inspector                       clear all sessions
///   DELETE /__inspector/sessions/<id>         remove one session
extension HLSStore {
    static let apiPrefix = "/__inspector"
    static let dashboardPath = apiPrefix + "/ui"

    static func api(_ target: String, sessions: [Session], now: Date) -> (status: Int, type: String, body: Data) {
        let (path, parts) = route(target)
        let id = parts.count > 1 ? Int(parts[1]) : nil
        let sub = parts.count > 2 ? parts[2] : nil

        switch (parts.first, id, sub) {
        case (nil, _, _):
            return json(sessions.map { summary($0, now: now) })
        case ("info", _, _):
            return json(["lan": HLSLAN.dashboardURLs()])
        case ("ui", _, _):
            if let file = dashboardFile(parts.count > 1 ? parts[1] : "dashboard.html") { return file }
        case ("sessions", let id?, let sub):
            guard let session = sessions.first(where: { $0.id == id }) else { break }
            switch sub {
            case nil:
                var body = summary(session, now: now)
                body["records"] = session.records.reversed().map(summary)
                return json(body)
            case "log":
                return text(session.fullLog)
            default:
                break
            }
        case ("records", let id?, let sub):
            guard let record = sessions.lazy.compactMap({ $0.records.last { $0.id == id } }).first else { break }
            switch sub {
            case nil: return text(record.fullLog)
            case "curl": return text(record.curl)
            case "playlist": if let playlist = record.playlist { return text(playlist) }
            default: break
            }
        default:
            break
        }
        return notFound(path)
    }

    /// Main thread only (same as every other `HLSStore` mutation).
    func delete(_ target: String) -> (status: Int, type: String, body: Data) {
        let (path, parts) = Self.route(target)
        switch (parts.first, parts.count == 2 ? Int(parts[1]) : nil) {
        case (nil, _):
            clear()
        case ("sessions", let id?):
            remove(session: id)
        default:
            return Self.notFound(path)
        }
        return (204, "text/plain; charset=utf-8", Data())
    }

    private static func route(_ target: String) -> (path: String, parts: [String]) {
        let path = target.split(separator: "?").first.map(String.init) ?? target
        return (path, path.dropFirst(apiPrefix.count).split(separator: "/").map(String.init))
    }

    /// Only these names, so the route can't be used to read anything else from the bundle.
    private static let dashboardFiles = [
        "dashboard.html": "text/html; charset=utf-8",
        "dashboard.css": "text/css; charset=utf-8",
        "dashboard.js": "text/javascript; charset=utf-8",
        "i18n.js": "text/javascript; charset=utf-8",
    ]

    /// Read on each request (tiny, debug only). Lives in `Dashboard/` inside the SPM resource bundle.
    static func dashboardFile(_ name: String) -> (Int, String, Data)? {
        guard let type = dashboardFiles[name],
              let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Dashboard"),
              let data = try? Data(contentsOf: url) else { return nil }
        return (200, type, data)
    }

    private static let dateFormatter = ISO8601DateFormatter()

    private static func summary(_ session: Session, now: Date) -> [String: Any] {
        [
            "id": session.id,
            "url": session.url.absoluteString,
            "name": HLSLogger.name(of: session.url),
            "startedAt": dateFormatter.string(from: session.startedAt),
            "lastActivity": dateFormatter.string(from: session.lastActivity),
            "active": session.isActive(at: now),
            "requests": session.records.count,
            "failed": session.failedCount,
            "targetDuration": session.targetDuration,
        ]
    }

    private static func summary(_ record: HLSExchangeRecord) -> [String: Any] {
        var row: [String: Any] = [
            "id": record.id,
            "method": record.method,
            "url": record.url.absoluteString,
            "name": HLSLogger.name(of: record.url),
            "kind": HLSLogger.kind(of: record.url, playlist: record.playlist),
            "startedAt": dateFormatter.string(from: record.startedAt),
            "finished": record.isFinished,
            "bytes": record.bodyBytes,
            "ms": record.elapsedMs,
            "hasPlaylist": record.playlist != nil,
        ]
        row["status"] = record.response?.statusCode
        row["error"] = record.error
        row["wireBytes"] = record.wireBytes
        row["duration"] = record.segmentDuration
        return row
    }

    private static func json(_ object: Any) -> (Int, String, Data) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return (200, "application/json", data)
    }

    private static func text(_ string: String) -> (Int, String, Data) {
        (200, "text/plain; charset=utf-8", Data(string.utf8))
    }

    private static func notFound(_ path: String) -> (Int, String, Data) {
        (404, "text/plain; charset=utf-8", Data("not found: \(path)\n".utf8))
    }
}
