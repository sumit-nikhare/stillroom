import XCTest
@testable import StillroomCore

@MainActor
final class ModelDownloadManagerTests: CoreTestCase {
    private var gate: NetworkGate!
    private var vault: StorageVault!
    private var licenses: LicenseStore!
    private var catalog: ModelCatalog!
    private let modelData = Data("GGUF".utf8) + Data((0..<5000).map { UInt8(truncatingIfNeeded: $0) })
    private let vaeData = Data([2, 0, 0, 0, 0, 0, 0, 0]) + Data("{}weights".utf8)

    private func prepare(modelHash: String? = nil, modelBytes: Int64? = nil) throws -> ModelDownloadManager {
        func component(_ slot: String, _ folder: String, _ name: String, _ bytes: Int64, _ hash: String) -> [String: Any] {
            ["slot": slot, "label": slot, "directory": folder, "filename": name, "bytes": bytes, "sha256": hash, "license": "x",
             "url": "https://huggingface.co/a/b/resolve/main/\(name)"]
        }
        let vae = component("vae", "vae", "v.safetensors", Int64(vaeData.count), sha256(vaeData))
        let main = component("diffusion_model", "diffusion_models", "m.gguf", modelBytes ?? Int64(modelData.count), modelHash ?? sha256(modelData))
        func model(_ id: String, _ parts: [[String: Any]], needsLicense: Bool) -> [String: Any] {
            ["id": id, "name": id, "summary": id, "recipe": id, "isDefault": id == "one", "maxReferenceImages": 1, "supportsTransparency": false,
             "license": ["id": id, "name": "License \(id)", "url": "https://huggingface.co/l", "commercialUse": false, "requiresAcceptance": needsLicense, "acceptanceText": "I accept"],
             "parameters": ["steps": 8, "cfgScale": 1.0, "sampler": "euler", "lockedByDefault": true],
             "components": parts, "totalBytes": parts.reduce(Int64(0)) { $0 + ($1["bytes"] as! Int64) }]
        }
        let json: [String: Any] = ["schemaVersion": 1, "sizeMultiple": 32, "dimensionPresets": [], "engineArguments": [],
                                   "lowMemory": ["maxPhysicalMemoryBytes": 1, "warnAboveDimension": 1280, "engineArguments": []],
                                   "models": [model("one", [main, vae], needsLicense: true), model("two", [vae], needsLicense: false)]]
        let file = folder.appending(path: "models.json")
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        catalog = try ModelCatalog(contentsOf: file)
        vault = try StorageVault(root: folder.appending(path: "vault"))
        gate = makeGate()
        licenses = LicenseStore(defaults: defaults)
        return manager()
    }

    private func manager() -> ModelDownloadManager {
        ModelDownloadManager(catalog: catalog, vault: vault, gate: gate, licenses: licenses, log: log, defaults: defaults)
    }

    private var one: ModelCatalog.Model { catalog.models[0] }
    private func state(_ manager: ModelDownloadManager, _ index: Int = 0) -> ModelDownloadManager.State? { manager.states[one.components[index].id] }

    private func serveFiles() {
        StubProtocol.respond { [modelData, vaeData] request in
            let data = request.url!.lastPathComponent == "m.gguf" ? modelData : vaeData
            guard let range = request.value(forHTTPHeaderField: "Range"), let start = Int(range.dropFirst(6).dropLast()) else { return .data(data) }
            return .data(data.dropFirst(start), status: 206, headers: ["Content-Range": "bytes \(start)-\(data.count - 1)/\(data.count)"])
        }
    }

    // MARK: Download

    func testDownloadsVerifiesInstallsAndRelocks() async throws {
        let manager = try prepare()
        serveFiles()
        licenses.accept(one.license)
        gate.unlock()
        try await manager.download(one)
        XCTAssertEqual(state(manager), .installed(verified: true))
        XCTAssertEqual(try Data(contentsOf: vault.url(for: one.components[0])), modelData)
        XCTAssertTrue(manager.isReady(one))
        XCTAssertTrue(gate.isLocked, "auto-relock is on by default")
        // The verified mark survives a restart, but not a change to the file.
        XCTAssertEqual(state(self.manager()), .installed(verified: true))
        try modelData.reversed().withUnsafeBytes { try Data($0).write(to: vault.url(for: one.components[0])) }
        XCTAssertEqual(state(self.manager()), .installed(verified: false))
    }

    func testCreatingTheManagerUsesNoNetwork() throws {
        StubProtocol.respond { _ in .data(Data()) }
        _ = try prepare()
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        XCTAssertEqual(gate.sessionCount, 0)
    }

    func testNeedsLicenseAndUnlock() async throws {
        let manager = try prepare()
        serveFiles()
        gate.unlock()
        await assertThrows(ModelError.licenseNotAccepted("License one")) { try await manager.download(self.one) }
        licenses.accept(one.license)
        gate.lockOffline()
        await assertThrows(NetworkError.offlineLocked) { try await manager.download(self.one) }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        XCTAssertTrue(gate.isLocked, "a refused download must not unlock")
    }

    func testRelockCanBeTurnedOff() async throws {
        let manager = try prepare()
        serveFiles()
        manager.autoRelock = false
        gate.unlock()
        try await manager.download(catalog.models[1])
        XCTAssertFalse(gate.isLocked)
    }

    func testWrongChecksumInstallsNothing() async throws {
        let manager = try prepare(modelHash: String(repeating: "0", count: 64))
        serveFiles()
        licenses.accept(one.license)
        gate.unlock()
        await assertThrows(ModelError.checksumMismatch("m.gguf")) { try await manager.download(self.one) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.url(for: one.components[0]).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.partialURL(for: one.components[0]).path))
        guard case .failed = state(manager) else { return XCTFail("\(String(describing: state(manager)))") }
        XCTAssertEqual(state(manager, 1), .notInstalled)
        XCTAssertTrue(gate.isLocked)
    }

    func testPauseKeepsDataAndResumeContinues() async throws {
        let manager = try prepare()
        licenses.accept(one.license)
        gate.unlock()
        StubProtocol.respond { [modelData] _ in .stall(modelData.prefix(1000)) }
        let first = Task { try await manager.download(self.one) }
        let part = vault.partialURL(for: one.components[0])
        try await eventually("first bytes") { (try? Data(contentsOf: part).count) == 1000 }
        manager.pause()
        do { try await first.value; XCTFail("expected a cancellation") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(state(manager), .paused(received: 1000))
        XCTAssertEqual(state(self.manager()), .paused(received: 1000), "a pause survives a restart")

        serveFiles()
        gate.unlock()
        try await manager.download(one)
        XCTAssertEqual(StubProtocol.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=1000-")
        XCTAssertEqual(state(manager), .installed(verified: true))
    }

    func testCancelDeletesUnfinishedFiles() async throws {
        let manager = try prepare()
        licenses.accept(one.license)
        gate.unlock()
        StubProtocol.respond { [modelData] _ in .stall(modelData.prefix(1000)) }
        let download = Task { try await manager.download(self.one) }
        let part = vault.partialURL(for: one.components[0])
        try await eventually("first bytes") { (try? Data(contentsOf: part).count) == 1000 }
        try await manager.cancel(one)
        _ = try? await download.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertEqual(state(manager), .notInstalled)
        XCTAssertNil(manager.activeModelID)
    }

    func testChecksFreeSpaceBeforeAnyRequest() async throws {
        let manager = try prepare(modelBytes: 1 << 50)
        serveFiles()
        licenses.accept(one.license)
        gate.unlock()
        do {
            try await manager.download(one)
            XCTFail("expected a space error")
        } catch {
            guard case .notEnoughSpace(let needed, _)? = error as? ModelError else { return XCTFail("\(error)") }
            XCTAssertEqual(needed, one.totalBytes + (2 << 30))
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    // MARK: Import

    func testImportWorksWhileLocked() async throws {
        let manager = try prepare()
        StubProtocol.respond { _ in .data(Data()) }
        licenses.accept(one.license)
        let file = folder.appending(path: "M.GGUF")
        try modelData.write(to: file)
        let component = try XCTUnwrap(manager.component(matching: file))
        try await manager.importFile(file, as: component)
        XCTAssertEqual(state(manager), .installed(verified: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the original stays")
        XCTAssertTrue(gate.isLocked)
        XCTAssertEqual(gate.sessionCount, 0)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testImportRefusesWrongFiles() async throws {
        let manager = try prepare()
        licenses.accept(one.license)
        let file = folder.appending(path: "m.gguf")
        let component = one.components[0]
        try Data("MZ this is a program".utf8).write(to: file)
        await assertThrows(ModelError.wrongFormat("m.gguf")) { try await manager.importFile(file, as: component, verifyChecksum: false) }
        try (modelData + Data([0])).write(to: file)
        await assertThrows(ModelError.wrongSize("m.gguf")) { try await manager.importFile(file, as: component) }
        var damaged = modelData
        damaged[100] ^= 1
        try damaged.write(to: file)
        await assertThrows(ModelError.checksumMismatch("m.gguf")) { try await manager.importFile(file, as: component) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.models.appending(path: "diffusion_models").path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "a refused original must not be deleted")
        // Without a checksum check it installs, and is shown as unverified.
        try await manager.importFile(file, as: component, verifyChecksum: false)
        XCTAssertEqual(state(manager), .installed(verified: false))
    }

    func testImportNeedsTheLicense() async throws {
        let manager = try prepare()
        let file = folder.appending(path: "m.gguf")
        try modelData.write(to: file)
        await assertThrows(ModelError.licenseNotAccepted("License one")) { try await manager.importFile(file, as: self.one.components[0]) }
    }

    func testRemoveKeepsFilesAnotherModelUses() async throws {
        let manager = try prepare()
        serveFiles()
        licenses.accept(one.license)
        gate.unlock()
        try await manager.download(one)
        try manager.remove(one)
        XCTAssertEqual(state(manager, 0), .notInstalled)
        XCTAssertEqual(state(manager, 1), .installed(verified: true))
    }

    func testProgressMeter() throws {
        var meter = ProgressMeter()
        XCTAssertNil(try XCTUnwrap(meter.update(received: 0, total: 1000, at: 0)).bytesPerSecond)
        XCTAssertNil(meter.update(received: 50, total: 1000, at: 0.1), "too soon to report")
        let progress = try XCTUnwrap(meter.update(received: 200, total: 1000, at: 2))
        XCTAssertEqual(progress.bytesPerSecond, 100)
        XCTAssertEqual(progress.secondsLeft, 8)
        XCTAssertEqual(progress.fraction, 0.2)
    }
}
