import XCTest
@testable import StillroomCore

private final class MemorySink: DownloadSink, @unchecked Sendable {
    var data = Data()
    var resumed: Bool?
    func begin(resumed: Bool) { self.resumed = resumed }
    func receive(_ data: Data) { self.data += data }
}

final class NetworkGateTests: CoreTestCase {
    private let file = URL(string: "https://huggingface.co/a/b/resolve/main/m.gguf")!

    private func fetch(_ gate: NetworkGate, _ url: URL? = nil, from offset: Int64 = 0, max: Int64 = 1000) async throws -> MemorySink {
        let sink = MemorySink()
        try await gate.stream(url ?? file, from: offset, maxBytes: max, into: sink)
        return sink
    }

    // MARK: Offline Lock

    func testStartsLockedAndBlocksBeforeASessionExists() async {
        StubProtocol.respond { _ in .data(Data("x".utf8)) }
        let gate = makeGate()
        XCTAssertTrue(gate.isLocked)
        await assertThrows(NetworkError.offlineLocked) { _ = try await self.fetch(gate) }
        XCTAssertEqual(gate.sessionCount, 0)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        XCTAssertEqual(log.entries.last?.level, .blocked)
    }

    func testLockIsRememberedAndDamagedSettingMeansLocked() {
        makeGate().unlock()
        XCTAssertFalse(makeGate().isLocked)
        makeGate().lockOffline()
        XCTAssertTrue(makeGate().isLocked)
        defaults.set("nonsense", forKey: NetworkGate.lockKey)
        XCTAssertTrue(makeGate().isLocked)
    }

    func testLockingStopsARunningDownload() async throws {
        StubProtocol.respond { _ in .stall(Data("partial".utf8)) }
        let gate = makeGate()
        gate.unlock()
        let download = Task { _ = try await self.fetch(gate) }
        try await eventually("transfer started") { !StubProtocol.requests.isEmpty }
        gate.lockOffline()
        await assertThrows(NetworkError.offlineLocked) { try await download.value }
        XCTAssertFalse(gate.isTransferring)
    }

    // MARK: Allowlist

    func testAllowedAndRefusedAddresses() {
        for allowed in ["https://huggingface.co/x", "https://hf.co/x", "https://cdn-lfs-us-1.hf.co/x", "https://cas-bridge.xethub.hf.co/x",
                        "https://us.aws.cdn.hf.co/x", "https://HuggingFace.CO/x", "https://huggingface.co:443/x"] {
            XCTAssertNil(DownloadPolicy.violation(URL(string: allowed)!), allowed)
        }
        for refused in ["http://huggingface.co/x", "https://example.com/x", "https://huggingface.co.evil.com/x", "https://evilhuggingface.co/x",
                        "https://evilhf.co/x", "https://hf.co.evil.com/x", "https://huggingface.co@evil.com/x", "https://user:pw@huggingface.co/x",
                        "https://huggingface.co:8443/x", "ftp://huggingface.co/x", "file:///etc/passwd", "https://127.0.0.1/x",
                        "https://evil.com/huggingface.co", "https://evil.com#.hf.co", "https://evil.com?.hf.co"] {
            XCTAssertNotNil(DownloadPolicy.violation(URL(string: refused)!), refused)
        }
    }

    func testRefusedFirstAddressIsNeverContacted() async {
        StubProtocol.respond { _ in .data(Data()) }
        let gate = makeGate()
        gate.unlock()
        do {
            _ = try await fetch(gate, URL(string: "https://example.com/m.gguf"))
            XCTFail("expected a refusal")
        } catch {}
        XCTAssertEqual(gate.sessionCount, 0)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testFollowsRedirectsWithinTheAllowlist() async throws {
        StubProtocol.respond { $0.url!.host() == "huggingface.co" ? .redirect("https://us.aws.cdn.hf.co/blob?token=SECRET") : .data(Data("model".utf8)) }
        let gate = makeGate()
        gate.unlock()
        let sink = try await fetch(gate)
        XCTAssertEqual(sink.data, Data("model".utf8))
        XCTAssertEqual(StubProtocol.requests.map { $0.url!.host() }, ["huggingface.co", "us.aws.cdn.hf.co"])
        XCTAssertFalse(log.entries.contains { $0.message.contains("SECRET") }, "signed addresses must not be logged")
    }

    func testRefusedRedirectsAreNeverContacted() async {
        for target in ["http://huggingface.co/x", "https://example.com/x", "https://hf.co.evil.com/x", "https://1.1.1.1/x"] {
            for hops in [0, 1] {
                StubProtocol.respond { request in
                    hops == 1 && request.url!.host() == "huggingface.co" ? .redirect("https://cdn-lfs.hf.co/x") : .redirect(target)
                }
                let gate = makeGate()
                gate.unlock()
                do {
                    _ = try await fetch(gate)
                    XCTFail("followed \(target)")
                } catch {
                    guard case .blockedURL? = error as? NetworkError else { return XCTFail("\(target): \(error)") }
                }
                XCTAssertEqual(StubProtocol.requests.count, hops + 1, target)
                XCTAssertEqual(log.entries.last?.level, .blocked)
            }
        }
    }

    // MARK: Transfers

    func testResumeSendsTheRangeOnEveryHop() async throws {
        StubProtocol.respond {
            $0.url!.host() == "huggingface.co" ? .redirect("https://cdn.hf.co/x")
                : .data(Data("rest".utf8), status: 206, headers: ["Content-Range": "bytes 4-7/8"])
        }
        let gate = makeGate()
        gate.unlock()
        let sink = try await fetch(gate, from: 4)
        XCTAssertEqual(sink.resumed, true)
        XCTAssertEqual(StubProtocol.requests.map { $0.value(forHTTPHeaderField: "Range") }, ["bytes=4-", "bytes=4-"])
    }

    func testBadAnswersFail() async {
        let gate = makeGate()
        gate.unlock()
        StubProtocol.respond { _ in .data(Data("missing".utf8), status: 404) }
        await assertThrows(NetworkError.httpStatus(404)) { _ = try await self.fetch(gate) }
        StubProtocol.respond { _ in .data(Data(count: 11)) }
        await assertThrows(NetworkError.responseTooLarge) { _ = try await self.fetch(gate, max: 10) }
        StubProtocol.respond { _ in .data(Data("x".utf8), status: 206, headers: ["Content-Range": "bytes 0-0/8"]) }
        await assertThrows(NetworkError.badRange) { _ = try await self.fetch(gate, from: 4) }
    }

    func testSessionKeepsNothing() {
        let configuration = makeGate().makeConfiguration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
    }

    // MARK: Rules for the whole code base

    /// Fails if any other file starts using the network, or if a package or web view is added.
    func testOnlyTheGateAndTheLoopbackClientCanUseTheNetwork() throws {
        let allowed = ["NetworkGate.swift", "SDServerClient.swift"]
        let forbidden = ["URLSession", "NWConnection", "NWListener", "CFStream", "CFHTTP", "import Network", "WKWebView", "import WebKit", "AsyncImage"]
        let files = FileManager.default.enumerator(at: repository.appending(path: "Sources"), includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5)
        for file in files where !allowed.contains(file.lastPathComponent) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in forbidden { XCTAssertFalse(source.contains(word), "\(file.lastPathComponent) uses \(word)") }
        }
        let package = try String(contentsOf: repository.appending(path: "Package.swift"), encoding: .utf8)
        XCTAssertFalse(package.contains(".package("), "third-party packages are not allowed")
    }
}
