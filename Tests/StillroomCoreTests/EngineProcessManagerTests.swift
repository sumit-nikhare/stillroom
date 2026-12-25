import XCTest
@testable import StillroomCore

@MainActor
final class EngineProcessManagerTests: CoreTestCase {
    private lazy var vault = try! StorageVault(root: folder.appending(path: "vault"))

    private func make(_ resources: URL, arguments: [String] = [], idle: Duration = .seconds(300), port: UInt16? = nil) throws -> EngineProcessManager {
        // Not the default port, so the tests can run next to the real app.
        let port = try port ?? XCTUnwrap(ProcessInspector.freeLoopbackPort(preferring: 0))
        let engine = EngineProcessManager(files: EngineFiles(resources: resources), vault: vault, log: log, arguments: arguments, idleTimeout: idle, preferredPort: port)
        // Runs even when a test fails, so no engine is ever left behind.
        addTeardownBlock { await engine.stop() }
        return engine
    }

    /// The compiled `sd-server`, with the flags used on a 16 GB Mac.
    private func realEngine(idle: Duration = .seconds(300), port: UInt16? = nil) throws -> EngineProcessManager {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: bundledResources.appending(path: "bin/sd-server").path),
                          "run scripts/build-engine.sh first")
        return try make(bundledResources, arguments: bundledCatalog().engineArguments(lowMemory: true), idle: idle, port: port)
    }

    /// `FakeEngine.c`, inside the real sandbox profile.
    private func fakeEngine(_ arguments: [String] = []) throws -> EngineProcessManager {
        let resources = folder.appending(path: "resources")
        try FileManager.default.createDirectory(at: resources.appending(path: "bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: bundledResources.appending(path: "sandbox"), to: resources.appending(path: "sandbox"))
        let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "FakeEngine.c")
        let compiler = try Process.run(URL(filePath: "/usr/bin/clang"), arguments: [source.path, "-o", resources.appending(path: "bin/sd-server").path])
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        return try make(resources, arguments: arguments)
    }

    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
    private func logged(_ text: String) -> Bool { log.entries.contains { $0.message.contains(text) } }

    // MARK: Real engine

    func testRealEngineRunsSandboxedOnLoopbackWithAKey() async throws {
        let engine = try realEngine()
        let client = try await engine.start()
        let pid = try XCTUnwrap(engine.processID)
        XCTAssertEqual(ProcessInspector.path(of: pid), bundledResources.appending(path: "bin/sd-server").path.realPath)
        XCTAssertEqual(ProcessInspector.listeners(of: pid), [.init(address: "127.0.0.1", port: client.endpoint.port)])
        XCTAssertEqual(engine.state, .running(port: client.endpoint.port))

        let recipes = try await client.recipes().map(\.id)
        for model in try bundledCatalog().models { XCTAssertTrue(recipes.contains(model.recipe), model.recipe) }
        let stranger = SDServerClient(endpoint: client.endpoint, key: "wrong")
        await assertThrows(EngineAPIError.http(status: 401, message: "Invalid API Key")) { try await stranger.checkHealth() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.temporary.appending(path: "engine/api-key").path), "the key file must be gone")

        let again = try await engine.start()
        XCTAssertEqual(again.endpoint, client.endpoint)
        XCTAssertEqual(engine.processID, pid, "a second start must reuse the engine")

        await engine.stop()
        XCTAssertFalse(isAlive(pid))
        XCTAssertEqual(engine.state, .stopped)
    }

    /// Proves the engine accepts the request format and reads our file IDs. No weights are needed for that.
    func testRealEngineRejectsAJobWhenModelsAreMissing() async throws {
        let engine = try realEngine()
        let model = try bundledCatalog().defaultModel
        let request = GenerationRequest(model: model, prompt: "a chair", size: ImageSize(width: 768, height: 1024), seed: 1)
        do {
            _ = try await engine.generate(request)
            XCTFail("expected an error")
        } catch {
            guard case .http(400, let message)? = error as? EngineAPIError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains(model.components[0].filename) || message.contains("diffusion_model"), message)
        }
        XCTAssertTrue(engine.isRunning, "a refused job must not stop the engine")
    }

    func testUnloadsWhenIdleButNotDuringWork() async throws {
        let engine = try realEngine(idle: .milliseconds(400))
        try await engine.withEngine { _ in
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertTrue(engine.isRunning, "unloaded during work")
        }
        let pid = try XCTUnwrap(engine.processID)
        try await eventually("idle unload") { engine.state == .stopped && !self.isAlive(pid) }
        try await engine.start()
        XCTAssertTrue(engine.isRunning, "starts again after an unload")
    }

    func testUsesAnotherPortWhenBusy() async throws {
        let first = try realEngine()
        let port = try await first.start().endpoint.port
        vault = try StorageVault(root: folder.appending(path: "vault2"))
        let second = try realEngine(port: port)
        let other = try await second.start().endpoint.port
        XCTAssertNotEqual(other, port)
        await first.stop()
    }

    // MARK: Misbehaving engine

    func testCancelStopsAnEngineThatKeepsWorking() async throws {
        let engine = try fakeEngine(["--stubborn"])
        let model = try bundledCatalog().defaultModel
        let request = GenerationRequest(model: model, prompt: "p", size: ImageSize(width: 256, height: 256), seed: 1)
        let job = Task { try await engine.generate(request, grace: .milliseconds(300)) }
        try await eventually("job running") { engine.isRunning }
        try await Task.sleep(for: .milliseconds(200))
        let pid = try XCTUnwrap(engine.processID)
        job.cancel()
        do { _ = try await job.value; XCTFail("expected a cancellation") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(isAlive(pid), "it ignores SIGTERM, so it must have been killed")
        XCTAssertEqual(engine.state, .stopped)
    }

    func testStopNowForAppTermination() async throws {
        let engine = try fakeEngine(["--stubborn"])
        try await engine.start()
        let pid = try XCTUnwrap(engine.processID)
        let begin = Date()
        engine.stopNow()
        XCTAssertFalse(isAlive(pid))
        XCTAssertLessThan(Date().timeIntervalSince(begin), 2)
    }

    func testReportsACrashAndAFailedStart() async throws {
        let engine = try fakeEngine()
        let client = try await engine.start()
        _ = try? await client.job("crash")
        try await eventually("crash noticed") { if case .failed = engine.state { true } else { false } }
        XCTAssertTrue(logged("stopped unexpectedly: signal 6"))
        try await engine.start()
        XCTAssertTrue(engine.isRunning, "starts again after a crash")
        await engine.stop()

        engine.arguments = ["--fail"]
        do { try await engine.start(); XCTFail("expected a failure") } catch { XCTAssertTrue(error is EngineError, "\(error)") }
        guard case .failed = engine.state else { return XCTFail("\(engine.state)") }
    }

    func testStoppingWhileStarting() async throws {
        let engine = try realEngine()
        let start = Task { try await engine.start() }
        try await eventually("process launched") { engine.processID != nil }
        await engine.stop()
        do { _ = try await start.value; XCTFail("expected a cancellation") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(engine.state, .stopped)
    }

    func testPassesNoneOfTheUsersEnvironment() async throws {
        setenv("STILLROOM_TEST_TOKEN", "secret", 1)
        defer { unsetenv("STILLROOM_TEST_TOKEN") }
        try await fakeEngine().start()
        try await eventually("output") { self.logged("env PATH=/usr/bin:/bin") }
        XCTAssertFalse(logged("STILLROOM_TEST_TOKEN"))
        XCTAssertFalse(logged(NSHomeDirectory() + "\n"))
    }

    func testStopsOnlyARealOrphan() async throws {
        let engine = try fakeEngine()
        let binary = folder.appending(path: "resources/bin/sd-server").path
        // The shell exits at once, which leaves the engine without a parent, as after a crash.
        let port = try XCTUnwrap(ProcessInspector.freeLoopbackPort(preferring: 0))
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", "\"$0\" --listen-port \(port) >/dev/null 2>&1 & echo $!", binary]
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let orphan = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        try await eventually("orphaned") { ProcessInspector.parent(of: orphan) == 1 && ProcessInspector.path(of: orphan) == binary.realPath }
        try Data("\(orphan)".utf8).write(to: vault.root.appending(path: "engine.pid"))
        try await engine.start()
        XCTAssertFalse(isAlive(orphan))
        await engine.stop()

        // A process ID that now belongs to something else must be left alone.
        let bystander = try Process.run(URL(filePath: "/bin/sleep"), arguments: ["30"])
        defer { bystander.terminate() }
        try Data("\(bystander.processIdentifier)".utf8).write(to: vault.root.appending(path: "engine.pid"))
        try await engine.start()
        XCTAssertTrue(bystander.isRunning)
    }

    func testTurningTheSandboxOffIsLogged() async throws {
        let engine = try fakeEngine()
        engine.sandboxEnabled = false
        try await engine.start()
        XCTAssertFalse(engine.isSandboxed)
        XCTAssertTrue(log.entries.contains { $0.level == .warning && $0.message.contains("sandbox is turned off") })
    }

    func testMissingEngine() async throws {
        let engine = try make(folder)
        await assertThrows(EngineError.missing("sd-server")) { try await engine.start() }
    }

    // MARK: Listener check

    func testAnyOtherListenerIsUnsafe() {
        let expected = ProcessInspector.Listener(address: "127.0.0.1", port: 8368)
        func check(_ listeners: ProcessInspector.Listener...) -> String? { EngineProcessManager.unsafeListener(in: listeners, expected: expected)?.description }
        XCTAssertNil(check())
        XCTAssertNil(check(expected))
        XCTAssertEqual(check(.init(address: "0.0.0.0", port: 8368)), "0.0.0.0:8368")
        XCTAssertEqual(check(expected, .init(address: "127.0.0.1", port: 9000)), "127.0.0.1:9000")
        XCTAssertEqual(check(expected, .init(address: "::", port: 8368)), ":::8368")
    }
}
