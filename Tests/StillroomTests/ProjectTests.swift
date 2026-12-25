import StillroomCore
import XCTest

/// Things that are easy to break when renaming the app or preparing a release.
final class ProjectTests: XCTestCase {
    private func plist() throws -> [String: Any] {
        let data = try Data(contentsOf: repository.appending(path: "App/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testNameIsTheSameEverywhere() throws {
        XCTAssertEqual(try plist()["CFBundleName"] as? String, AppIdentity.name)
        XCTAssertEqual(try plist()["CFBundleDisplayName"] as? String, AppIdentity.name)
    }

    func testTransportSecurityAllowsOnlyThisMac() throws {
        let security = try XCTUnwrap(plist()["NSAppTransportSecurity"] as? [String: Any])
        XCTAssertEqual(Set(security.keys), ["NSAllowsArbitraryLoads", "NSExceptionDomains"])
        XCTAssertEqual(security["NSAllowsArbitraryLoads"] as? Bool, false)
        XCTAssertEqual((security["NSExceptionDomains"] as? [String: Any])?.keys.map { $0 }, ["127.0.0.1"])
    }

    func testNoticesMatchThePinnedEngine() throws {
        let script = try String(contentsOf: repository.appending(path: "scripts/build-engine.sh"), encoding: .utf8)
        let commit = try XCTUnwrap(script.firstMatch(of: #/PINNED_COMMIT="([0-9a-f]{40})"/#)).1
        let notices = try String(contentsOf: repository.appending(path: "THIRD_PARTY_NOTICES.md"), encoding: .utf8)
        XCTAssertTrue(notices.contains(commit), "check the notices after changing the engine version")
    }
}
