import Foundation

public enum NetworkError: Error, Equatable, LocalizedError {
    case offlineLocked
    case blockedURL(host: String, reason: String)
    case httpStatus(Int)
    case badRange
    case responseTooLarge
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .offlineLocked: "Offline Lock is on. Unlock downloads in Models & Engine first."
        case .blockedURL(let host, let reason): "Blocked a request to \(host): \(reason)."
        case .httpStatus(let code): "The download server answered with HTTP \(code)."
        case .badRange: "The download server did not resume from the right place."
        case .responseTooLarge: "The download server sent more data than the file should contain."
        case .transport(let message): message
        }
    }
}

/// Decides which URLs may ever be contacted. Applied to the first URL and to every redirect.
public enum DownloadPolicy {
    /// Hugging Face serves large files from subdomains of both.
    public static let allowedHosts = ["huggingface.co", "hf.co"]

    /// Returns why a URL is refused, or nil if it is allowed.
    public static func violation(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https" else { return "only https is allowed" }
        guard url.user == nil, url.password == nil else { return "the address contains credentials" }
        guard url.port == nil || url.port == 443 else { return "only port 443 is allowed" }
        guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return "the address has no host" }
        guard allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            return "the host is not on the allowlist"
        }
        return nil
    }

    static func check(_ url: URL) throws {
        if let reason = violation(url) {
            throw NetworkError.blockedURL(host: url.host(percentEncoded: false) ?? "unknown host", reason: reason)
        }
    }
}

/// Receives a download as it arrives. Calls come one at a time, off the main thread.
protocol DownloadSink: AnyObject, Sendable {
    /// `resumed` is false when the server ignored the offset and is sending the whole file again.
    func begin(resumed: Bool) throws
    func receive(_ data: Data) throws
}

/// The only way out of the app. No other type may create an internet connection.
///
/// Starts locked. While locked, `stream` throws before a `URLSession` exists, and
/// locking cancels anything in progress.
public final class NetworkGate: @unchecked Sendable {
    static let lockKey = "offlineLocked"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let log: AuditLog
    private let protocolClasses: [AnyClass]
    private var locked: Bool
    private var transfers: [ObjectIdentifier: Transfer] = [:]
    private var sessionsCreated = 0
    private var observer: (@Sendable (Bool) -> Void)?

    public convenience init(defaults: UserDefaults = .standard, log: AuditLog) {
        self.init(defaults: defaults, log: log, protocolClasses: [])
    }

    /// `protocolClasses` lets tests answer requests without a network.
    init(defaults: UserDefaults, log: AuditLog, protocolClasses: [AnyClass]) {
        self.defaults = defaults
        self.log = log
        self.protocolClasses = protocolClasses
        // A missing or unreadable value means locked.
        locked = defaults.object(forKey: Self.lockKey) as? Bool ?? true
    }

    public var isLocked: Bool { lock.withLock { locked } }
    public var isTransferring: Bool { lock.withLock { !transfers.isEmpty } }
    var sessionCount: Int { lock.withLock { sessionsCreated } }

    /// Called with the new state whenever the lock changes, on the thread that changed it.
    public func observe(_ handler: @escaping @Sendable (Bool) -> Void) { lock.withLock { observer = handler } }

    /// Call only in response to a user action.
    public func unlock() { setLocked(false) }

    public func lockOffline() { setLocked(true) }

    private func setLocked(_ value: Bool) {
        lock.lock()
        let changed = locked != value
        locked = value
        defaults.set(value, forKey: Self.lockKey)
        let running: [Transfer] = value ? Array(transfers.values) : []
        let handler = observer
        lock.unlock()
        for transfer in running { transfer.stop(NetworkError.offlineLocked) }
        if changed { handler?(value) }
        if changed { log.add(.network, .info, value ? "OFFLINE LOCKED" : "Downloads enabled by the user") }
    }

    /// Streams an allowlisted file into `sink`, starting at byte `offset`.
    func stream(_ url: URL, from offset: Int64, maxBytes: Int64, into sink: DownloadSink) async throws {
        let host = url.host(percentEncoded: false) ?? "unknown host"
        if isLocked {
            log.add(.network, .blocked, "\(host): offline lock is on")
            throw NetworkError.offlineLocked
        }
        try checkAndLog(url)

        let transfer = Transfer(gate: self, offset: offset, maxBytes: maxBytes, sink: sink)
        let id = ObjectIdentifier(transfer)
        defer { lock.withLock { transfers[id] = nil } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let started = lock.withLock { () -> Bool in
                    // The lock may have been switched on since the check above.
                    guard !locked else { return false }
                    transfers[id] = transfer
                    sessionsCreated += 1
                    return true
                }
                guard started else {
                    continuation.resume(throwing: NetworkError.offlineLocked)
                    return
                }
                transfer.start(url, configuration: makeConfiguration(), continuation: continuation)
            }
        } onCancel: {
            transfer.stop(CancellationError())
        }
    }

    func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
        return configuration
    }

    /// Hosts only: Hugging Face puts signed tokens in its redirect addresses.
    fileprivate func checkAndLog(_ url: URL, redirect: Bool = false) throws {
        let host = url.host(percentEncoded: false) ?? "unknown host"
        let what = redirect ? "redirect to \(host)" : host
        if isLocked { throw NetworkError.offlineLocked }
        do {
            try DownloadPolicy.check(url)
            log.add(.network, .allowed, what)
        } catch {
            log.add(.network, .blocked, "\(what): \(DownloadPolicy.violation(url) ?? "refused")")
            throw error
        }
    }

    fileprivate func logStatus(_ url: URL?, _ status: Int) {
        log.add(.network, .info, "\(url?.host(percentEncoded: false) ?? "unknown host"): HTTP \(status)")
    }
}

/// One download. Owns its session, so nothing stays open afterwards.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let gate: NetworkGate
    private let offset: Int64
    private let maxBytes: Int64
    private let sink: DownloadSink
    private var received: Int64 = 0
    private var failure: Error?
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<Void, Error>?

    init(gate: NetworkGate, offset: Int64, maxBytes: Int64, sink: DownloadSink) {
        self.gate = gate
        self.offset = offset
        self.maxBytes = maxBytes
        self.sink = sink
    }

    func start(_ url: URL, configuration: URLSessionConfiguration, continuation: CheckedContinuation<Void, Error>) {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let early = lock.withLock { () -> Error? in
            if let failure { return failure }
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            let task = session.dataTask(with: request(url))
            self.task = task
            task.resume()
            session.finishTasksAndInvalidate()
            return nil
        }
        if let early { continuation.resume(throwing: early) }
    }

    func stop(_ error: Error) {
        let task = lock.withLock { () -> URLSessionTask? in
            if failure == nil { failure = error }
            return self.task
        }
        task?.cancel()
    }

    /// Built from scratch for every hop, so no header is ever carried to another host by accident.
    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(AppIdentity.name, forHTTPHeaderField: "User-Agent")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        do {
            guard let url = newRequest.url else { throw NetworkError.transport("The redirect has no address.") }
            try gate.checkAndLog(url, redirect: true)
            completionHandler(request(url))
        } catch {
            stop(error)
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let isTLS = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(isTLS ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse, let url = http.url else {
                throw NetworkError.transport("The download server sent an invalid answer.")
            }
            try DownloadPolicy.check(url)
            gate.logStatus(url, http.statusCode)
            switch http.statusCode {
            case 200:
                try sink.begin(resumed: false)
            case 206 where offset > 0:
                guard http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(offset)-") == true else {
                    throw NetworkError.badRange
                }
                received = offset
                try sink.begin(resumed: true)
            default:
                throw NetworkError.httpStatus(http.statusCode)
            }
            completionHandler(.allow)
        } catch {
            stop(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard lock.withLock({ failure == nil }) else { return }
        do {
            received += Int64(data.count)
            guard received <= maxBytes else { throw NetworkError.responseTooLarge }
            try sink.receive(data)
        } catch {
            stop(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = self.failure ?? error.map { NetworkError.transport($0.localizedDescription) }
        lock.unlock()
        if let failure { continuation?.resume(throwing: failure) } else { continuation?.resume() }
    }
}
