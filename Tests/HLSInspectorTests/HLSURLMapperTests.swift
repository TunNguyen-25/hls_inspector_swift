import XCTest
@testable import HLSInspector

final class HLSURLMapperTests: XCTestCase {
    private let mapper = HLSURLMapper(port: 8080, session: 3)

    private func cdn(_ path: String, port: Int? = nil, query: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "cdn.example.com"
        components.port = port
        components.path = path
        components.percentEncodedQuery = query
        return components.url!
    }

    private func target(of url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        return components.percentEncodedPath + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    func testWrapPointsAtLoopbackAndKeepsPath() {
        let wrapped = mapper.wrap(cdn("/live/ch1/index.m3u8", query: "token=a%2Fb&x=1"))!
        XCTAssertEqual(wrapped.host, "127.0.0.1")
        XCTAssertEqual(wrapped.port, 8080)
        XCTAssertEqual(wrapped.path, "/3/https/cdn.example.com/live/ch1/index.m3u8")
        XCTAssertEqual(wrapped.query, "token=a%2Fb&x=1")
    }

    func testUnwrapRoundTrips() {
        for original in [cdn("/live/ch1/index.m3u8", query: "token=a%2Fb"), cdn("/a b/seg.ts", port: 8443), cdn("/")] {
            let unwrapped = HLSURLMapper.unwrap(target: target(of: mapper.wrap(original)!))
            XCTAssertEqual(unwrapped?.url, original)
            XCTAssertEqual(unwrapped?.session, 3)
        }
    }

    func testNonHTTPAndBadTargetsAreRejected() {
        XCTAssertNil(mapper.wrap(URL(string: "skd://key-id")!))
        XCTAssertNil(HLSURLMapper.unwrap(target: "/3/ftp/cdn.example.com/a.ts"))
        XCTAssertNil(HLSURLMapper.unwrap(target: "/https/cdn.example.com/a.ts"))
        XCTAssertNil(HLSURLMapper.unwrap(target: "/index.m3u8"))
    }

    func testPlaylistURIsAllGoThroughProxy() {
        let base = cdn("/live/ch1/index.m3u8")
        let playlist = """
        #EXTM3U\r
        #EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://key-id",KEYFORMAT="com.apple.streamingkeydelivery"\r
        #EXT-X-MAP:URI="init.mp4"\r
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="/audio/vi.m3u8"\r
        #EXTINF:6.0,\r
        seg_001.ts\r
        #EXTINF:6.0,\r
        \(cdn("/other/seg_002.ts", query: "t=1").absoluteString)\r
        """
        let lines = mapper.rewritePlaylist(playlist, base: base).components(separatedBy: "\n")

        XCTAssertEqual(lines[1], #"#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://key-id",KEYFORMAT="com.apple.streamingkeydelivery""# + "\r")
        XCTAssertEqual(lines[2], #"#EXT-X-MAP:URI=""# + mapper.wrap(cdn("/live/ch1/init.mp4"))!.absoluteString + "\"\r")
        XCTAssertTrue(lines[3].contains(mapper.wrap(cdn("/audio/vi.m3u8"))!.absoluteString))
        XCTAssertEqual(lines[5], mapper.wrap(cdn("/live/ch1/seg_001.ts"))!.absoluteString)
        XCTAssertEqual(lines[7], mapper.wrap(cdn("/other/seg_002.ts", query: "t=1"))!.absoluteString)
    }

    func testRequestHeadParsing() {
        let head = HTTPRequestHead(Data("GET /https/cdn.example.com/a.ts HTTP/1.1\r\nRange: bytes=0-1\r\nX-A: b:c\r\n\r\n".utf8))!
        XCTAssertEqual(head.method, "GET")
        XCTAssertEqual(head.target, "/https/cdn.example.com/a.ts")
        XCTAssertEqual(head.headers.map { "\($0.0)=\($0.1)" }, ["Range=bytes=0-1", "X-A=b:c"])
        XCTAssertNil(HTTPRequestHead(Data("GET /x HTTP/1.1\r\n".utf8)))
    }
}
