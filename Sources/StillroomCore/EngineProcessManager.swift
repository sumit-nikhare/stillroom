import Foundation
import Observation

public enum EngineError: Error, Equatable, LocalizedError {
    case missing(String)
    case noFreePort
    case exited(String)
    case unsafeListener(String)
    case notReady

    public var errorDescription: String? {
        switch self {
        case .missing(let path): "\(path) is missing from the app."
        case .noFreePort: "No free local port was found."
        case .exited(let reason): "The engine stopped: \(reason)"
        case .unsafeListener(let address): "The engine was stopped because it listened on \(address) instead of this Mac only."
        case .notReady: "The engine did not become ready in time."
        }
    }
}

/// Files the engine needs, laid out as in `Contents/Resources`.
public struct EngineFiles: Sendable {
    public let resources: URL
    var executable: URL { resources.appending(path: "bin/sd-server") }
    var profile: URL { resources.appending(path: "sandbox/sd-server.sb") }

    public init(resources: URL) { self.resources = URL(filePath: resources.path(percentEncoded: false).realPath) }
}

/// Starts, watches and stops the `sd-server` child process.
///
/// Every launch gets a new random key and runs inside the Seatbelt profile. The key is
/// only used after the kernel confirms that our own process, and nothing else, is
/// listening on 127.0.0.1.
@MainActor @Observable
public final class EngineProcessManager {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    public static let defaultPort: UInt16 = 8368

    public private(set) var state: State = .stopped
    /// Whether the running engine is sandboxed. Shown in the logs drawer.
    public private(set) var isSandboxed = true

    /// Stops the engine after this much time without work, to give its memory back.
    public var idleTimeout: Duration
    /// Extra engine flags, from `ModelCatalog.engineArguments`. Used at the next start.
    public var arguments: [String]
    /// Developer setting. Turning it off removes the engine's isolation and logs a warning.
    public var sandboxEnabled = true

    public var isRunning: Bool { if case .running = state { true } else { false } }

    @ObservationIgnored private let files: EngineFiles
    @ObservationIgnored private let vault: StorageVault
    @ObservationIgnored private let log: AuditLog
    @ObservationIgnored private let preferredPort: UInt16
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var client: SDServerClient?
    @ObservationIgnored private var starting: Task<SDServerClient, Error>?
    @ObservationIgnored private var idleTimer: Task<Void, Never>?
    @ObservationIgnored private var activeJobs = 0

    private var workFolder: URL { vault.temporary.appending(path: "engine", directoryHint: .isDirectory) }
    private var pidFile: URL { vault.root.appending(path: "engine.pid") }
    var processID: pid_t? { process.flatMap { $0.isRunning ? $0.processIdentifier : nil } }

    public init(files: EngineFiles, vault: StorageVault, log: AuditLog, arguments: [String] = [],
                idleTimeout: Duration = .seconds(300), preferredPort: UInt16 = defaultPort) {
        self.files = files
        self.vault = vault
        self.log = log
        self.arguments = arguments
        self.idleTimeout = idleTimeout
        self.preferredPort = preferredPort
    }

    // MARK: Work

    /// Runs `body` with a ready engine, starting it if needed. The engine is never
    /// unloaded for being idle while `body` is running.
    public func withEngine<T: Sendable>(_ body: (SDServerClient) async throws -> T) async throws -> T {
        activeJobs += 1
        idleTimer?.cancel()
        defer {
            activeJobs -= 1
            restartIdleTimer()
        }
        return try await body(start())
    }

    /// Runs one generation. If the caller cancels, the job is cancelled too; an engine that
    /// is still busy after `grace` is stopped, because one step can take a long time.
    public func generate(_ request: GenerationRequest, grace: Duration = .seconds(8),
                         onUpdate: @escaping @Sendable (EngineJob) async -> Void = { _ in }) async throws -> Data {
        try await withEngine { client in
            // Not cancellable: a job submitted without learning its ID could never be cancelled.
            let id = try await Task { try await client.submit(request) }.value
            do {
                return try await client.result(of: id, onUpdate: onUpdate)
            } catch {
                guard Task.isCancelled else { throw error }
                await self.abandon(id, client: client, grace: grace)
                throw CancellationError()
            }
        }
    }

    private func abandon(_ id: String, client: SDServerClient, grace: Duration) async {
        // A new task, because requests made from a cancelled one fail at once.
        let finished = await Task {
            try? await client.cancel(id)
            let deadline = ContinuousClock.now + grace
            while ContinuousClock.now < deadline {
                if let job = try? await client.job(id), job.isFinished { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return false
        }.value
        guard !finished else { return }
        log.add(.engine, .info, "The engine was still busy after a cancel, so it was stopped")
        await stop()
    }

    // MARK: Start

    @discardableResult
    public func start() async throws -> SDServerClient {
        if let client, isRunning { return client }
        if let starting { return try await starting.value }
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        do {
            let client = try await task.value
            restartIdleTimer()
            return client
        } catch is CancellationError {
            await stop()
            throw CancellationError()
        } catch {
            await stop()
            state = .failed(error.localizedDescription)
            log.add(.engine, .warning, error.localizedDescription)
            throw error
        }
    }

    private func launch() async throws -> SDServerClient {
        state = .starting
        for file in [files.executable, files.profile] where !FileManager.default.fileExists(atPath: file.path) {
            throw EngineError.missing(file.lastPathComponent)
        }
        stopOrphan()
        guard let port = ProcessInspector.freeLoopbackPort(preferring: preferredPort) else { throw EngineError.noFreePort }
        if port != preferredPort { log.add(.engine, .info, "Port \(preferredPort) is in use, using \(port)") }

        try? FileManager.default.removeItem(at: workFolder)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let keyFile = workFolder.appending(path: "api-key")
        defer { try? FileManager.default.removeItem(at: keyFile) }
        var random = SystemRandomNumberGenerator()
        let key = (0..<4).map { _ in String(format: "%016lx", random.next() as UInt64) }.joined()
        // A file, because command lines are visible to other programs.
        guard FileManager.default.createFile(atPath: keyFile.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }

        let process = makeProcess(port: port, keyFile: keyFile)
        try process.run()
        self.process = process
        try? Data("\(process.processIdentifier)".utf8).write(to: pidFile, options: .atomic)

        let client = SDServerClient(endpoint: try LoopbackEndpoint(port: port), key: key)
        try await waitUntilReady(process, client: client)
        self.client = client
        state = .running(port: port)
        log.add(.engine, .info, "Engine ready on \(LoopbackEndpoint.host):\(port), sandbox \(isSandboxed ? "on" : "OFF")")
        return client
    }

    private func makeProcess(port: UInt16, keyFile: URL) -> Process {
        let engineArguments = [
            "--listen-ip", LoopbackEndpoint.host, "--listen-port", "\(port)",
            "--model-dir", vault.models.path, "--output-dir", workFolder.path, "--dgl-dir", workFolder.path,
            "--no-media-view", "--api-key-file", keyFile.path,
        ] + arguments
        let process = Process()
        isSandboxed = sandboxEnabled
        if sandboxEnabled {
            let parameters = [
                "ENGINE": files.executable.path, "BUNDLE": files.resources.path, "MODELS": vault.models.path,
                "TMP": vault.temporary.path, "HOME": NSHomeDirectory().realPath, "PORT": "\(port)",
            ]
            // sandbox-exec replaces itself with the engine, so the process ID is the engine's.
            process.executableURL = URL(filePath: "/usr/bin/sandbox-exec")
            process.arguments = parameters.flatMap { ["-D", "\($0.key)=\($0.value)"] }
                + ["-f", files.profile.path, files.executable.path] + engineArguments
        } else {
            log.add(.engine, .warning, "The engine sandbox is turned off in Developer Settings")
            process.executableURL = files.executable
            process.arguments = engineArguments
        }
        process.currentDirectoryURL = workFolder
        // Nothing is inherited: the user's environment can hold tokens and proxy settings.
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": workFolder.path, "TMPDIR": workFolder.path]
        process.standardInput = FileHandle.nullDevice

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let lines = LineSplitter { [log] in log.add(.engine, .info, $0) }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { lines.append(data) }
        }
        process.terminationHandler = { [weak self] ended in
            let reason = ended.terminationReason == .uncaughtSignal
                ? "signal \(ended.terminationStatus)\(ended.terminationStatus == SIGKILL ? ", often because memory ran out" : "")"
                : "exit code \(ended.terminationStatus)"
            let id = ended.processIdentifier
            Task { @MainActor in self?.processEnded(id, reason: reason) }
        }
        return process
    }

    /// The engine compiles its GPU shaders at every launch, which takes 5 to 20 seconds on an M2.
    private func waitUntilReady(_ process: Process, client: SDServerClient, timeout: Duration = .seconds(120)) async throws {
        let expected = ProcessInspector.Listener(address: LoopbackEndpoint.host, port: client.endpoint.port)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            // stop() was called while starting.
            guard process === self.process else { throw CancellationError() }
            guard process.isRunning else { throw EngineError.exited("it could not start (exit code \(process.terminationStatus))") }
            let listeners = ProcessInspector.listeners(of: process.processIdentifier) ?? []
            if let wrong = Self.unsafeListener(in: listeners, expected: expected) { throw EngineError.unsafeListener(wrong.description) }
            // The key is sent only once the listener is known to be our own process.
            if listeners == [expected], (try? await client.checkHealth()) != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw EngineError.notReady
    }

    /// The sandbox does not stop the engine from listening on all interfaces (see the
    /// profile), so any listener other than the expected one ends the launch.
    nonisolated static func unsafeListener(in listeners: [ProcessInspector.Listener],
                                           expected: ProcessInspector.Listener) -> ProcessInspector.Listener? {
        listeners.first { $0 != expected }
    }

    // MARK: Stop

    /// Stops the engine and frees its memory. Also behind the "Unload Model / Free RAM" button.
    public func stop() async {
        guard let process = detach() else { return }
        process.terminate()
        let deadline = ContinuousClock.now + .seconds(3)
        while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        finish(process)
    }

    /// For `applicationWillTerminate`, which cannot wait for async work.
    public func stopNow() {
        guard let process = detach() else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        finish(process)
    }

    private func detach() -> Process? {
        idleTimer?.cancel()
        defer { process = nil; client = nil; state = .stopped }
        return process
    }

    private func finish(_ process: Process) {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: pidFile)
        log.add(.engine, .info, "Engine stopped, memory released")
    }

    private func processEnded(_ id: pid_t, reason: String) {
        // Ignore engines that we stopped ourselves or already replaced.
        guard process?.processIdentifier == id, isRunning else { return }
        _ = detach()
        try? FileManager.default.removeItem(at: pidFile)
        state = .failed(EngineError.exited(reason).localizedDescription)
        log.add(.engine, .warning, "The engine stopped unexpectedly: \(reason)")
    }

    /// If the app crashed, its engine may still be holding about 10 GB. Only a process that is
    /// our engine binary and has lost its parent is stopped.
    private func stopOrphan() {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text), pid > 1 else { return }
        defer { try? FileManager.default.removeItem(at: pidFile) }
        guard ProcessInspector.path(of: pid) == files.executable.path, ProcessInspector.parent(of: pid) == 1 else { return }
        kill(pid, SIGKILL)
        log.add(.engine, .info, "Stopped an engine left over from a crash")
    }

    // MARK: Idle

    private func restartIdleTimer() {
        idleTimer?.cancel()
        guard activeJobs == 0, isRunning else { return }
        idleTimer = Task { [weak self, idleTimeout] in
            guard (try? await Task.sleep(for: idleTimeout)) != nil, let self, self.activeJobs == 0, self.isRunning else { return }
            self.log.add(.engine, .info, "Unloading the engine after \(idleTimeout.formatted()) without work")
            // Cleared first: stop() cancels the timer, and this task is the timer.
            self.idleTimer = nil
            await self.stop()
        }
    }
}

/// Turns engine output into log lines.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let emit: @Sendable (String) -> Void

    init(emit: @escaping @Sendable (String) -> Void) { self.emit = emit }

    func append(_ data: Data) {
        let lines = lock.withLock { () -> [Data] in
            buffer.append(data)
            // Progress bars end their lines with a carriage return.
            var parts = buffer.split(omittingEmptySubsequences: false) { $0 == 0x0A || $0 == 0x0D }
            buffer = Data(parts.removeLast())
            return parts.map { Data($0) }
        }
        for line in lines where !line.isEmpty { emit(String(decoding: line, as: UTF8.self)) }
    }
}
