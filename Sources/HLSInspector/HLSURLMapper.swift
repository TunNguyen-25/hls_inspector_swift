import Foundation

/// Maps CDN URLs to loopback proxy URLs and back, keeping the original path so
/// relative playlist URIs still land on the proxy (and keep the session id the UI groups by):
///   <scheme>://<host>[:port]/<path>?<query>  <->  http://127.0.0.1:<proxyPort>/<session>/<scheme>/<host>[:port]/<path>?<query>
struct HLSURLMapper {
    let port: UInt16
    var session = 0

    func wrap(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let host = components.host, !host.isEmpty else { return nil }
        let authority = components.port.map { "\(host):\($0)" } ?? host
        components.percentEncodedPath = "/\(session)/\(scheme)/\(authority)" + components.percentEncodedPath
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.user = nil
        components.password = nil
        return components.url
    }

    /// `target` is the HTTP request-target the player sent, e.g. "/3/https/cdn.x.vn/live/a.m3u8?t=1".
    static func unwrap(target: String) -> (session: Int, url: URL)? {
        guard var components = URLComponents(string: target), components.percentEncodedPath.hasPrefix("/") else { return nil }
        let parts = components.percentEncodedPath.dropFirst()
            .split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 3, let session = Int(parts[0]), parts[1] == "http" || parts[1] == "https",
              let origin = URLComponents(string: "\(parts[1])://\(parts[2])"), let host = origin.host, !host.isEmpty
        else { return nil }
        components.scheme = String(parts[1])
        components.host = host
        components.port = origin.port
        components.percentEncodedPath = parts.count == 4 ? "/" + parts[3] : "/"
        return components.url.map { (session, $0) }
    }

    /// Points every URI in an m3u8 at the proxy: URI lines and `URI="..."` attributes,
    /// whether absolute, relative or root-relative. Non-HTTP URIs (skd://, data:) stay as they are.
    func rewritePlaylist(_ text: String, base: URL) -> String {
        text.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return line }
            if trimmed.hasPrefix("#") { return rewriteURIAttributes(line, base: base) }
            return proxied(trimmed, base: base) ?? line
        }.joined(separator: "\n")
    }

    private static let uriAttribute = try? NSRegularExpression(pattern: #"URI="([^"]*)""#)

    private func rewriteURIAttributes(_ line: String, base: URL) -> String {
        guard let regex = Self.uriAttribute else { return line }
        var result = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: result.length))
        for match in matches.reversed() { // back to front so earlier ranges stay valid
            let range = match.range(at: 1)
            guard let replacement = proxied(result.substring(with: range), base: base) else { continue }
            result = result.replacingCharacters(in: range, with: replacement) as NSString
        }
        return result as String
    }

    private func proxied(_ uri: String, base: URL) -> String? {
        guard let absolute = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
        return wrap(absolute)?.absoluteString
    }
}
