import CryptoKit
import Foundation
import XCTest
@testable import StillroomCore

let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let bundledResources = repository.appending(path: "App/Resources")

func bundledCatalog() throws -> ModelCatalog { try ModelCatalog(contentsOf: bundledResources.appending(path: "models.json")) }

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// Answers requests inside the test process. Nothing reaches a network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    enum Answer {
        case data(Data, status: Int = 200, headers: [String: String] = [:])
        case redirect(String)
        /// Sends some bytes and then goes silent.
        case stall(Data, headers: [String: String] = [:])
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (URLRequest) -> Answer = { _ in .data(Data(), status: 404) }
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static func respond(_ handler: @escaping (URLRequest) -> Answer) { lock.withLock { self.handler = handler; seen = [] } }
    static var requests: [URLRequest] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let answer = Self.lock.withLock { Self.seen.append(request); return Self.handler }(request)
        func reply(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        switch answer {
        case .data(let data, let status, let headers):
            client?.urlProtocol(self, didReceive: reply(status, headers), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = reply(302, ["Location": target])
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .stall(let data, let headers):
            client?.urlProtocol(self, didReceive: reply(200, headers), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
        }
    }
}

/// Gives each test its own folder and settings, and removes both afterwards.
class CoreTestCase: XCTestCase {
    var folder: URL!
    var defaults: UserDefaults!
    let log = AuditLog()
    private var suite = ""

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "stillroom-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "stillroom-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: folder)
    }

    func makeGate() -> NetworkGate { NetworkGate(defaults: defaults, log: log, protocolClasses: [StubProtocol.self]) }

    func assertThrows<E: Error & Equatable>(_ expected: E, file: StaticString = #filePath, line: UInt = #line,
                                            _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, "got \(error)", file: file, line: line)
        }
    }

    @MainActor
    func eventually(_ what: String, within seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
                    _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out: \(what)", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
