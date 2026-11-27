import XCTest
@testable import HLSInspector

final class HLSLoggerTests: XCTestCase {
    private func cdn(_ path: String, query: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "cdn.example.com"
        components.path = path
        components.percentEncodedQuery = query
        return components.url!
    }

    func testMasterSummaryListsVariants() {
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="vi",URI="a/vi.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",FRAME-RATE=25
        hd/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=854x480
        sd/index.m3u8
        """
        XCTAssertEqual(HLSLogger.playlistSummary(master), [
            "master · 2 variants · 1 renditions (audio 1)",
            "5000 kbps · 1920x1080 · 25 fps · avc1.640028,mp4a.40.2",
            "1200 kbps · 854x480",
        ])
    }

    func testMediaSummaryCountsSegments() {
        let media = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:1763214340
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
        #EXTINF:6.000,
        hd-1763214340.ts
        #EXTINF:5.5,
        hd-1763214341.ts
        """
        XCTAssertEqual(HLSLogger.playlistSummary(media), [
            "live · 2 segments · 11.5s · target 6s · seq 1763214340",
            "key AES-128",
            "first hd-1763214340.ts",
            "last  hd-1763214341.ts",
        ])
    }

    func testBlockSplitsQueryAndHeadersOntoAlignedLines() {
        let url = cdn("/ch/hd/hd-1.ts", query: "c=vstv261&q=hd")
        var record = HLSExchangeRecord(id: 7, method: "GET", url: url, requestHeaders: [("Range", "bytes=0-")])
        record.response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "video/mp2t"])
        record.bodyBytes = 1_000_000
        record.elapsedMs = 100

        let lines = HLSLogger.format(record)
        XCTAssertEqual(lines.first, "┌─ #7 ✅ 200 GET · segment · hd-1.ts")
        XCTAssertEqual(lines.last, "└─")
        XCTAssertTrue(lines.contains("│ URL      \(cdn("/ch/hd/hd-1.ts").absoluteString)"))
        XCTAssertTrue(lines.contains("│ Query    c=vstv261"))
        XCTAssertTrue(lines.contains("│          q=hd"))
        XCTAssertTrue(lines.contains("│ Request  Range: bytes=0-"))
        XCTAssertTrue(lines.contains("│ Time     total 100ms"))
        XCTAssertTrue(lines.contains("│ Speed    80.0 Mbps (total)"))
    }

    func testFailedExchangeShowsError() {
        var record = HLSExchangeRecord(id: 1, method: "GET", url: cdn("/a.m3u8"), requestHeaders: [])
        record.error = "timed out"
        let lines = HLSLogger.format(record)
        XCTAssertEqual(lines.first, "┌─ #1 ❌ ERR GET · playlist · a.m3u8")
        XCTAssertTrue(lines.contains("│ Error    timed out"))
    }

    func testResponseCutOffMidBodyIsAFailure() {
        let url = cdn("/a.ts")
        var record = HLSExchangeRecord(id: 2, method: "GET", url: url, requestHeaders: [])
        record.response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])
        record.error = "The network connection was lost."
        let lines = HLSLogger.format(record)
        XCTAssertEqual(lines.first, "┌─ #2 ❌ 200 GET · segment · a.ts")
        XCTAssertTrue(lines.contains("│ Error    The network connection was lost."))
        let session = HLSStore.Session(id: 1, url: url, startedAt: Date(), lastActivity: Date(), records: [record])
        XCTAssertEqual(session.failedCount, 1)
    }

    func testSegmentDurationsFollowByteRanges() {
        let base = cdn("/v6/prog_index.m3u8")
        let media = """
        #EXTM3U
        #EXT-X-MAP:URI="main.mp4",BYTERANGE="719@0"
        #EXTINF:6.0,
        #EXT-X-BYTERANGE:1000@719
        main.mp4
        #EXTINF:5.5,
        #EXT-X-BYTERANGE:500
        main.mp4
        #EXTINF:4,
        /other/seg.ts
        """
        let durations = HLSLogger.segmentDurations(in: media, base: base)
        let segment = cdn("/v6/main.mp4")
        XCTAssertEqual(durations[HLSLogger.segmentKey(segment, range: "bytes=719-1718")], 6.0)
        XCTAssertEqual(durations[HLSLogger.segmentKey(segment, range: "bytes=1719-2218")], 5.5) // continues the previous range
        XCTAssertEqual(durations[HLSLogger.segmentKey(segment, range: "bytes=0-1718")], 6.0) // AVPlayer: init + first segment in one request
        XCTAssertEqual(durations[HLSLogger.segmentKey(cdn("/other/seg.ts"), range: nil)], 4)
        XCTAssertEqual(HLSLogger.segmentKey(segment, range: "bytes=0-"), segment.absoluteString) // open range: bare URL

        var record = HLSExchangeRecord(id: 3, method: "GET", url: segment, requestHeaders: [])
        record.response = HTTPURLResponse(url: segment, statusCode: 206, httpVersion: nil, headerFields: [:])
        record.bodyBytes = 750_000
        record.elapsedMs = 600
        record.segmentDuration = 6
        XCTAssertTrue(HLSLogger.format(record).contains("│ Segment  6.0s · load 0.10× · media 1.0 Mbps"))
    }

    func testActiveWindowFollowsTargetDuration() {
        XCTAssertEqual(HLSStore.targetDuration(in: "#EXTM3U\r\n#EXT-X-TARGETDURATION:6\r\n#EXTINF:6,\r\na.ts"), 6)
        XCTAssertNil(HLSStore.targetDuration(in: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhd.m3u8"))

        let now = Date()
        var session = HLSStore.Session(id: 1, url: cdn("/a.m3u8"), startedAt: now, lastActivity: now.addingTimeInterval(-15))
        XCTAssertFalse(session.isActive(at: now))
        session.targetDuration = 6 // live playlist reloads ~every 6s -> 18s window
        XCTAssertTrue(session.isActive(at: now))
    }
}
