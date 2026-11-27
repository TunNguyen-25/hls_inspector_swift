import Foundation

/// Everything known about one proxied request, logged once as a block.
struct HLSExchangeRecord {
    let id: Int
    let method: String
    let url: URL
    let requestHeaders: [(String, String)]
    var response: HTTPURLResponse?
    var bodyBytes = 0
    var elapsedMs = 0
    var error: String?
    var redirect: URL?
    var playlist: String?
    var metrics: URLSessionTaskTransactionMetrics?
    /// `#EXTINF` of this segment, from a media playlist seen earlier (matched by URL + byte range).
    var segmentDuration: TimeInterval?
    var session = 0
    var startedAt = Date()

    var isFinished: Bool { response != nil || error != nil }
    /// Body bytes as received on the network (before gzip decoding, incl. framing). Nil without metrics.
    var wireBytes: Int? { metrics.map { Int($0.countOfResponseBodyBytesReceived) } }
}

/// Per-task URLSession delegate: joins the completion result with the task metrics
/// (they arrive in either order) and logs once both are in. Also hands 3xx back to the
/// player instead of following it, so relative URIs resolve against the new location.
final class HLSExchange: NSObject, URLSessionTaskDelegate {
    private let logger: HLSLogger
    private let lock = NSLock()
    private var record: HLSExchangeRecord
    private var hasResult = false
    private var hasMetrics = false

    init(_ record: HLSExchangeRecord, logger: HLSLogger) {
        self.record = record
        self.logger = logger
    }

    func finish(_ mutate: (inout HLSExchangeRecord) -> Void) {
        update(mutate, isResult: true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        update({ $0.metrics = metrics.transactionMetrics.last }, isResult: false)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func update(_ mutate: (inout HLSExchangeRecord) -> Void, isResult: Bool) {
        lock.lock()
        mutate(&record)
        if isResult { hasResult = true } else { hasMetrics = true }
        let done = hasResult && hasMetrics ? record : nil
        lock.unlock()
        if let done {
            logger.exchangeFinished(done)
            HLSStore.shared.upsert(done)
        }
    }
}
