import Foundation

/// In-memory history behind the dashboard/API: one session per `HLSInspector.wrap` call,
/// holding every exchange the player made for it. State changes on main only.
// ponytail: memory only, capped below; persist to disk if logs must survive a relaunch.
final class HLSStore {
    static let shared = HLSStore()
    static let maxSessions = 30
    static let maxRecordsPerSession = 3000
    /// No request for max(this, 3 × #EXT-X-TARGETDURATION) and none in flight -> treated as stopped.
    /// While playing, AVPlayer reloads a live playlist about every target duration and fetches the
    /// next segment as each one plays out, so a longer gap means paused/stopped.
    // ponytail: heuristic (the proxy can't see the player); a paused VOD with a full buffer reads as stopped.
    // Have the player report play/pause if that matters.
    static let activeWindow: TimeInterval = 10

    struct Session: Identifiable {
        let id: Int
        let url: URL
        let startedAt: Date
        var lastActivity: Date
        var records: [HLSExchangeRecord] = [] // oldest first
        var targetDuration: TimeInterval = 0 // largest seen in this session's media playlists

        func isActive(at now: Date) -> Bool {
            now.timeIntervalSince(lastActivity) < max(HLSStore.activeWindow, targetDuration * 3)
                || records.contains { !$0.isFinished }
        }
        var failedCount: Int { records.filter { $0.error != nil || ($0.response?.statusCode ?? 0) >= 400 }.count }
    }

    private(set) var sessions: [Session] = [] // newest first
    /// False when the dashboard is off: nothing reads the history, so don't keep it.
    var isRecording = true

    func begin(session id: Int, url: URL) {
        guard isRecording else { return }
        DispatchQueue.main.async {
            self.sessions.insert(Session(id: id, url: url, startedAt: Date(), lastActivity: Date()), at: 0)
            if self.sessions.count > Self.maxSessions { self.sessions.removeLast() }
        }
    }

    /// Adds the record, or replaces the in-flight one with the same id.
    func upsert(_ record: HLSExchangeRecord) {
        guard isRecording else { return }
        DispatchQueue.main.async {
            guard let index = self.sessions.firstIndex(where: { $0.id == record.session }) else { return }
            var session = self.sessions[index]
            if let existing = session.records.lastIndex(where: { $0.id == record.id }) {
                session.records[existing] = record
            } else {
                session.records.append(record)
                if session.records.count > Self.maxRecordsPerSession { session.records.removeFirst() }
            }
            session.lastActivity = Date()
            if let target = record.playlist.flatMap(Self.targetDuration) {
                session.targetDuration = max(session.targetDuration, target)
            }
            self.sessions[index] = session
        }
    }

    static func targetDuration(in playlist: String) -> TimeInterval? {
        playlist.components(separatedBy: .newlines)
            .first { $0.hasPrefix("#EXT-X-TARGETDURATION:") }
            .flatMap { TimeInterval($0.dropFirst("#EXT-X-TARGETDURATION:".count).trimmingCharacters(in: .whitespaces)) }
    }

    func remove(session id: Int) { sessions.removeAll { $0.id == id } }
    func clear() { sessions.removeAll() }
}

// MARK: - Share text

extension HLSExchangeRecord {
    /// Same block as the console, plus the raw playlist body.
    var fullLog: String {
        var lines = HLSLogger.format(self)
        if let playlist { lines += ["", "Playlist body:", playlist] }
        return lines.joined(separator: "\n")
    }

    var curl: String {
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let method = method == "GET" ? "" : " -X \(method)"
        let headers = requestHeaders.map { " \\\n  -H \(quote("\($0.0): \($0.1)"))" }.joined()
        return "curl -v\(method) \(quote(url.absoluteString))\(headers)"
    }
}

extension HLSStore.Session {
    var fullLog: String {
        (["Session #\(id) · \(url.absoluteString)", "Started \(startedAt)", ""] + records.map(\.fullLog))
            .joined(separator: "\n\n")
    }
}
