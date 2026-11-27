import Foundation
import os

/// Formats proxy traffic into readable blocks and writes them to the unified log
/// (subsystem "HLSInspector", category "proxy"): Xcode console and Console.app.
///
///     ┌─ #12 ✅ 200 GET · segment · hd-1763214343.ts
///     │ URL      http://cdn.example.com/channels/vstv261/hd/hd-1763214343.ts
///     │ Query    c=vstv261
///     │          q=hd
///     │ Size     6.1 MB · video/mp2t
///     │ Time     total 635ms · dns 2ms · connect 9ms · ttfb 41ms · download 580ms
///     │ Speed    87.6 Mbps (download) · 80.0 Mbps (total)
///     │ Conn     203.0.113.7:80 · http/1.1 · new
///     │ Response Age: 3
///     │          Server: nginx
///     └─
/// How much HLSInspector writes to the console. Dashboard and debug API record everything regardless.
public enum HLSLogLevel: Int, Comparable {
    /// Nothing.
    case none
    /// Failed requests (network error or HTTP status >= 400) and proxy errors.
    case error
    /// Plus every request and the dashboard URLs.
    case info
    /// Plus the raw body of every playlist.
    case debug

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

final class HLSLogger {
    private let logger = Logger(subsystem: "HLSInspector", category: "proxy")
    // ponytail: unsynchronized; meant to be set once at launch via `HLSInspector.start(logLevel:)`.
    var level: HLSLogLevel = .debug

    func info(_ message: String) { write([message], level: .info) }
    func error(_ message: String) { write([message], level: .error) }

    func requestStarted(_ record: HLSExchangeRecord) {
        let range = record.requestHeaders.first { $0.0.lowercased() == "range" }.map { " · \($0.1)" } ?? ""
        info("→ #\(record.id) \(record.method) · \(Self.kind(of: record.url, playlist: nil)) · \(Self.name(of: record.url))\(range)")
    }

    func exchangeFinished(_ record: HLSExchangeRecord) {
        let failed = record.error != nil || (record.response?.statusCode ?? 0) >= 400
        let level: HLSLogLevel = failed ? .error : .info
        if self.level >= level { write(Self.format(record), level: level) }
        if let playlist = record.playlist {
            write(["#\(record.id) playlist body ─ \(record.url.absoluteString)"] + playlist.components(separatedBy: .newlines), level: .debug)
        }
    }

    // ponytail: unified logging truncates long entries (~1 KB), so a block is split by lines into
    // several entries. Raise the limit if it turns out larger on the OS versions we debug on.
    private func write(_ lines: [String], level: HLSLogLevel) {
        guard self.level >= level else { return }
        let type: OSLogType = level == .error ? .error : level == .info ? .info : .debug
        var chunk = ""
        for line in lines {
            if !chunk.isEmpty, chunk.utf8.count + line.utf8.count > 900 {
                logger.log(level: type, "\(chunk, privacy: .public)")
                chunk = ""
            }
            chunk += chunk.isEmpty ? line : "\n" + line
        }
        if !chunk.isEmpty { logger.log(level: type, "\(chunk, privacy: .public)") }
    }

    // MARK: - Formatting

    static func format(_ record: HLSExchangeRecord) -> [String] {
        let status = record.response?.statusCode
        let pending = status == nil && record.error == nil
        let icon = record.error != nil ? "❌" : status.map { $0 < 300 ? "✅" : $0 < 400 ? "↪️" : "❌" } ?? "⏳"
        let kind = kind(of: record.url, playlist: record.playlist)
        var rows: [(String, [String])] = []

        var origin = URLComponents(url: record.url, resolvingAgainstBaseURL: false)
        let query = origin?.queryItems?.map { "\($0.name)=\($0.value ?? "")" } ?? []
        origin?.query = nil
        rows.append(("URL", [origin?.string ?? record.url.absoluteString]))
        rows.append(("Query", query))
        rows.append(("Request", record.requestHeaders.map { "\($0.0): \($0.1)" }.sorted()))

        if let error = record.error { rows.append(("Error", [error])) }
        if let redirect = record.redirect { rows.append(("Redirect", [redirect.absoluteString])) }

        if let response = record.response {
            let type = response.value(forHTTPHeaderField: "Content-Type") ?? "-"
            // Only when compressed: otherwise wire and body differ by protocol framing alone.
            let wire = response.value(forHTTPHeaderField: "Content-Encoding") != nil
                ? record.wireBytes.map { " · \(bytes($0)) on wire" } ?? "" : ""
            rows.append(("Size", ["\(bytes(record.bodyBytes)) · \(type)\(wire)"]))
        }
        rows.append(("Time", [timing(record)]))
        rows.append(("Speed", speed(record).map { [$0] } ?? []))
        if let duration = record.segmentDuration, duration > 0, record.response != nil {
            rows.append(("Segment", [String(format: "%.1fs · load %.2f× · media %.1f Mbps", duration,
                                            Double(record.elapsedMs) / 1000 / duration,
                                            Double(record.bodyBytes) * 8 / duration / 1_000_000)]))
        }
        rows.append(("Conn", connection(record.metrics).map { [$0] } ?? []))
        if let playlist = record.playlist { rows.append(("Playlist", playlistSummary(playlist))) }
        if let response = record.response {
            let headers = response.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted()
            rows.append(("Response", headers))
        }

        var lines = ["┌─ #\(record.id) \(icon) \(status.map(String.init) ?? (pending ? "…" : "ERR")) \(record.method) · \(kind) · \(name(of: record.url))"]
        for (label, values) in rows {
            for (index, value) in values.enumerated() {
                let column = (index == 0 ? label : "").padding(toLength: 9, withPad: " ", startingAt: 0)
                lines.append("│ \(column)\(value)")
            }
        }
        lines.append("└─")
        return lines
    }

    static func name(of url: URL) -> String {
        url.lastPathComponent.isEmpty ? url.host ?? url.absoluteString : url.lastPathComponent
    }

    static func kind(of url: URL, playlist: String?) -> String {
        if let playlist { return playlist.contains("#EXT-X-STREAM-INF") ? "master" : "media playlist" }
        switch url.pathExtension.lowercased() {
        case "m3u8": return "playlist"
        case "ts", "m4s", "mp4", "m4v", "m4a", "aac", "mp3", "cmfv", "cmfa", "vtt", "webvtt": return "segment"
        case "key": return "key"
        default: return "file"
        }
    }

    private static func ms(_ start: Date?, _ end: Date?) -> Int? {
        guard let start, let end else { return nil }
        return Int(end.timeIntervalSince(start) * 1000)
    }

    private static func timing(_ record: HLSExchangeRecord) -> String {
        let metrics = record.metrics
        let parts: [(String, Int?)] = [
            ("total", record.elapsedMs),
            ("dns", ms(metrics?.domainLookupStartDate, metrics?.domainLookupEndDate)),
            ("connect", ms(metrics?.connectStartDate, metrics?.connectEndDate)),
            ("tls", ms(metrics?.secureConnectionStartDate, metrics?.secureConnectionEndDate)),
            ("ttfb", ms(metrics?.requestStartDate, metrics?.responseStartDate)),
            ("download", ms(metrics?.responseStartDate, metrics?.responseEndDate)),
        ]
        return parts.compactMap { name, value in value.map { "\(name) \($0)ms" } }.joined(separator: " · ")
    }

    private static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    /// Network throughput: wire bytes when known (a gzipped playlist would otherwise read many times too fast).
    private static func speed(_ record: HLSExchangeRecord) -> String? {
        let bytes = record.wireBytes ?? record.bodyBytes
        guard bytes > 0 else { return nil }
        func mbps(_ ms: Int?) -> String? {
            guard let ms, ms > 0 else { return nil }
            return String(format: "%.1f Mbps", Double(bytes) * 8 / Double(ms) / 1000)
        }
        let download = mbps(ms(record.metrics?.responseStartDate, record.metrics?.responseEndDate)).map { "\($0) (download)" }
        let total = mbps(record.elapsedMs).map { "\($0) (total)" }
        let parts = [download, total].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func connection(_ metrics: URLSessionTaskTransactionMetrics?) -> String? {
        guard let metrics else { return nil }
        let address = metrics.remoteAddress.map { "\($0):\(metrics.remotePort.map(String.init) ?? "?")" } ?? "?"
        return "\(address) · \(metrics.networkProtocolName ?? "?") · \(metrics.isReusedConnection ? "reused" : "new")"
    }

    // MARK: - Playlist summary

    static func playlistSummary(_ text: String) -> [String] {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ tag: String) -> String? {
            lines.first { $0.hasPrefix(tag + ":") }.map { String($0.dropFirst(tag.count + 1)) }
        }

        let variants = lines.filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        if !variants.isEmpty {
            let renditions = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") }.map { attributes($0)["TYPE"] ?? "?" }
            var summary = ["master · \(variants.count) variants · \(renditions.count) renditions \(renditionCounts(renditions))"]
            summary += variants.map { line in
                let attrs = attributes(line)
                let kbps = attrs["BANDWIDTH"].flatMap(Int.init).map { "\($0 / 1000) kbps" } ?? "? kbps"
                return [kbps, attrs["RESOLUTION"], attrs["FRAME-RATE"].map { "\($0) fps" }, attrs["CODECS"]]
                    .compactMap { $0 }.joined(separator: " · ")
            }
            return summary
        }

        let durations = lines.filter { $0.hasPrefix("#EXTINF:") }
            .compactMap { Double($0.dropFirst("#EXTINF:".count).split(separator: ",").first ?? "") }
        let type = lines.contains("#EXT-X-ENDLIST") ? "VOD" : value("#EXT-X-PLAYLIST-TYPE") ?? "live"
        var summary = [[
            "\(type) · \(durations.count) segments · \(String(format: "%.1f", durations.reduce(0, +)))s",
            value("#EXT-X-TARGETDURATION").map { "target \($0)s" },
            value("#EXT-X-MEDIA-SEQUENCE").map { "seq \($0)" },
        ].compactMap { $0 }.joined(separator: " · ")]
        if let key = value("#EXT-X-KEY") { summary.append("key \(attributes(key)["METHOD"] ?? "?")") }
        if let first = lines.first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) { summary.append("first \(first)") }
        if let last = lines.last(where: { !$0.isEmpty && !$0.hasPrefix("#") }) { summary.append("last  \(last)") }
        return summary
    }

    // MARK: - Segment durations

    /// `#EXTINF` per segment of a media playlist, keyed like `segmentKey` (URI resolved against `base`,
    /// plus the `#EXT-X-BYTERANGE` sub-range when there is one).
    static func segmentDurations(in playlist: String, base: URL) -> [String: TimeInterval] {
        var result: [String: TimeInterval] = [:]
        var duration: TimeInterval?
        var byteRange: (length: Int, offset: Int?)?
        var nextOffset: [String: Int] = [:] // a range without "@offset" continues the previous one
        for raw in playlist.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF:") {
                duration = TimeInterval(line.dropFirst("#EXTINF:".count).split(separator: ",").first ?? "")
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let parts = line.dropFirst("#EXT-X-BYTERANGE:".count).split(separator: "@")
                byteRange = Int(parts.first ?? "").map { ($0, parts.count > 1 ? Int(parts[1]) : nil) }
            } else if !line.isEmpty, !line.hasPrefix("#") {
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
                var key = url.absoluteString
                if let (length, offset) = byteRange {
                    let start = offset ?? nextOffset[key] ?? 0
                    nextOffset[key] = start + length
                    key = segmentKey(url, range: "bytes=\(start)-\(start + length - 1)")
                }
                if let duration { result[key] = duration }
                duration = nil
                byteRange = nil
            }
        }
        return result
    }

    /// `url#b` (last byte) for a closed `Range: bytes=a-b`, else the bare URL. Keyed on the end only because
    /// AVPlayer fetches the `EXT-X-MAP` init segment and the first segment in one request (`bytes=0-<end of seg 1>`).
    static func segmentKey(_ url: URL, range: String?) -> String {
        guard let range, range.hasPrefix("bytes="), !range.contains(","),
              let end = range.split(separator: "-", omittingEmptySubsequences: false).last, !end.isEmpty
        else { return url.absoluteString }
        return url.absoluteString + "#" + end
    }

    private static func renditionCounts(_ types: [String]) -> String {
        guard !types.isEmpty else { return "" }
        let counts = Dictionary(grouping: types, by: { $0 }).map { "\($0.key.lowercased()) \($0.value.count)" }.sorted()
        return "(" + counts.joined(separator: ", ") + ")"
    }

    private static let attributePattern = try? NSRegularExpression(pattern: #"([A-Z0-9-]+)=("[^"]*"|[^,]*)"#)

    /// `#TAG:A=1,B="x,y"` -> ["A": "1", "B": "x,y"]
    static func attributes(_ line: String) -> [String: String] {
        guard let regex = attributePattern else { return [:] }
        let text = line as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: line, range: NSRange(location: 0, length: text.length)) {
            let value = text.substring(with: match.range(at: 2))
            result[text.substring(with: match.range(at: 1))] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return result
    }
}
