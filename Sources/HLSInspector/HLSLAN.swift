import Foundation

/// Access to the dashboard from other machines on the same Wi-Fi (the LAN listener in `HLSInspector`).
///
/// The logs hold CDN URLs and tokens, so every LAN request needs the token: `?t=<token>` on the first
/// page load, which also sets a cookie so the page's css/js/API calls carry it. The token is kept in
/// UserDefaults, so the LAN link stays the same across launches (until the app is deleted).
enum HLSLAN {
    static let tokenKey = "HLSInspectorLANToken"
    static let cookieName = "hlsi_token"

    static let token: String = {
        if let saved = UserDefaults.standard.string(forKey: tokenKey), !saved.isEmpty { return saved }
        let new = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(new, forKey: tokenKey)
        return new
    }()

    private static let lock = NSLock()
    private static var _port: UInt16?
    /// Set once the LAN listener is ready; nil if it couldn't start.
    static var port: UInt16? {
        get { lock.lock(); defer { lock.unlock() }; return _port }
        set { lock.lock(); _port = newValue; lock.unlock() }
    }

    /// One link per Wi-Fi/Ethernet IPv4 address, token included. Empty if the listener isn't up
    /// or the device has no such address (cellular only).
    static func dashboardURLs() -> [String] {
        guard let port else { return [] }
        return localIPv4Addresses().compactMap { ip in
            var components = URLComponents()
            components.scheme = "http"
            components.host = ip
            components.port = Int(port)
            components.path = HLSStore.dashboardPath
            components.queryItems = [URLQueryItem(name: "t", value: token)]
            return components.string
        }
    }

    enum Access: Equatable {
        case denied
        /// `setCookie` is sent when the token came in the query, so later requests can drop it.
        case granted(setCookie: String?)
    }

    static func authorize(target: String, headers: [(String, String)], token: String = token) -> Access {
        if let query = URLComponents(string: target)?.queryItems?.first(where: { $0.name == "t" })?.value, query == token {
            return .granted(setCookie: "\(cookieName)=\(token); Path=\(HLSStore.apiPrefix); HttpOnly; SameSite=Strict; Max-Age=31536000")
        }
        let cookies = headers.filter { $0.0.lowercased() == "cookie" }
            .flatMap { $0.1.split(separator: ";") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return cookies.contains("\(cookieName)=\(token)") ? .granted(setCookie: nil) : .denied
    }

    /// en* interfaces only: Wi-Fi/Ethernet. Skips VPN (utun), cellular (pdp_ip), loopback and link-local.
    static func localIPv4Addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var result: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  String(cString: entry.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254."), !result.contains(ip) { result.append(ip) } // link-local: unreachable for others
        }
        return result
    }
}
